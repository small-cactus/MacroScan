"""Verify conservation across plated servings and a partially emptied pan."""
import argparse
from hashlib import sha256
import json
from pathlib import Path

import numpy as np

from portions import nutrition
from provenance import verify


def require(test,message):
    if not test: raise ValueError(message)


def composition(scene):
    """Independent portion reconstruction using the assembly instructions."""
    require(scene['recipe']=='pasta','Only tracked batch recipes can be transferred')
    p=scene['solver']
    whole=p['batch_size']
    require(2<=whole<=4 and p['engine']=='extruded_pasta_v1','Unknown cooking process')
    pan=scene['vessel']=='skillet'
    if pan:
        require(p['serving'] is None and 0<=p['served']<whole,'Invalid pan')
        present=set(range(p['served']+1,whole+1))
    else:
        require(scene['vessel'] in ('bowl','plate') and p['served']==0 and 1<=p['serving']<=whole,
                'Invalid single serving')
        present={p['serving']}
    amounts={int(k):x for k,x in p['budget_cc'].items()}
    require(set(amounts)==set(range(1,whole+1)) and all(0<x<150. for x in amounts.values()),'Sauce dose')
    ids={n:{} for n in present}
    accounted=set()
    def take(n,key,part,ingredient):
        require(n in present and key not in ids[n] and part not in accounted,'Unexpected or duplicate piece')
        row=scene['parts'][str(part)]
        require(row['ingredient']==ingredient and scene['ingredients'][str(ingredient)]['target'],
                'Wrong target ingredient')
        require(row['volume_cc']>0.,'No volume')
        ids[n][key]=part
        accounted.add(part)
        return row
    inventory={i['id']:(i['portion'],i['die']) for i in p['inventory']}
    require(len(inventory)==len(p['inventory']) and set(inventory)==set(range(1,len(inventory)+1)) and
            set(n for n,d in inventory.values())==set(amounts) and
            all(0<=d<len(p['profiles']) for n,d in inventory.values()),'Incorrect extrusion inventory')
    expected={i for i,(n,d) in inventory.items() if n in present}
    require({i['id'] for i in p['units']}==expected,'Missing or unexpected pasta')
    profile={}
    for row in p['units']:
        i,n,d=row['id'],row['portion'],row['die']
        require(inventory[i]==(n,d),'Piece belongs in a different serving')
        a=take(n,('core',i),row['core'],p['pasta_id'])
        b=take(n,('coat',i),row['coat'],p['sauce_id'])
        require(a['center_mm']==b['center_mm'] and a['euler_xyz_rad']==b['euler_xyz_rad'],
                'Coating does not move with pasta')
        shapes=(a['mesh'],b['mesh'])
        require(shapes[0]!=shapes[1] and profile.setdefault(d,shapes)==shapes,'Changed die')
    require(len(set(profile.values()))==len(profile),'Indistinguishable dies')
    for row in p['pool']['portions']:
        n=row['portion']
        part=take(n,('pool',n),row['part'],p['sauce_id'])
        require(amounts[n]==row['dose_cc'] and row['meshed_cc']==part['volume_cc'],'Wrong liquid budget')
        np.testing.assert_allclose(part['volume_cc'],amounts[n],rtol=6.e-6,atol=.00003)
    extras=p.get('mix_ins',[])
    stock={r['id']:(r['portion'],r['kind'],r['shape']) for r in extras}
    require(len(stock)==len(extras) and all(n in amounts for n,k,d in stock.values()),'Extras inventory')
    require({r['id'] for r in p.get('extras',[])}=={i for i,(n,k,d) in stock.items() if n in present},
            'Missing extras')
    shapes_used={}
    for r in p.get('extras',[]):
        n,k,i=r['portion'],r['kind'],r['id']
        require(stock[i]==(n,k,r['shape']),'Wrong topping')
        item=take(n,(k,i),r['part'],p['extra_ingredients'][k])
        key=(k,r['shape'])
        require(shapes_used.setdefault(key,item['mesh'])==item['mesh'],'Changed topping shape')
    require(len(set(shapes_used.values()))==len(shapes_used),'Repeated topping mesh identity')
    target={int(k) for k,v in scene['parts'].items() if scene['ingredients'][str(v['ingredient'])]['target']}
    require(accounted==target and len(scene['portions'])==len(ids),'Incomplete servings')
    for group,n in zip(scene['portions'],sorted(ids)):
        entries=ids[n]
        require(('pool',n) in entries and group['name']=='Serving '+str(n)
                and sorted(entries.values())==group['parts'],'Missing or misplaced dose')
        expected={'sauce':{i for (k,j),i in entries.items() if k in ('pool','coat')}}
        shreds={i for (k,j),i in entries.items() if k=='parmesan'}
        if shreds: expected['parmesan']=shreds
        require({k:set(v) for k,v in group['removable'].items()}==expected,'Wrong omission')
    return ids


def shapes(file):
    """Exact mesh digest in local coordinates, invariant under rigid transfer."""
    with np.load(file) as d:
        v,t=d['vertices_m'],d['triangles']
        vo,to=d['vertex_offsets'],d['triangle_offsets']
        result={}
        for i,k in enumerate(d['names']):
            h=sha256()
            for data in (v[vo[i]:vo[i+1]],t[to[i]:to[i+1]]):
                h.update(str((data.shape,data.dtype)).encode())
                h.update(data.tobytes())
            result[k]=h.hexdigest()
        return result


def read(folder):
    verify(folder)
    from validate import validate
    validate(folder)
    label=json.loads((folder/'scene.json').read_text())
    return label,shapes(folder/'solids.npz')


def compare(first,others):
    pan,source=first
    portions=composition(pan)
    require(pan['vessel']=='skillet' and pan['solver']['served']==0,'Start with the full pan')
    expected=pan['solver']
    names=tuple(pan['totals'])
    def row(info):
        return np.array([info[k] for k in names])
    def totals(scene,bodies):
        return row(nutrition(scene,sorted(bodies.values())))
    seen=set()
    bowls=set()
    remainder=0
    sum_after=np.zeros(len(names))
    items=[]
    rigid=0
    for label,meshes in others:
        current=composition(label)
        require(label['seed']==pan['seed'] and label['generator']['source']==pan['generator']['source'],
                'Different seed or generator')
        for field in ('die','profiles','inventory','budget_cc','mix_ins','style','batch_size'):
            require(expected.get(field)==label['solver'].get(field),'Different batch '+field)
        if label['vessel']=='skillet':
            require(not remainder and label['solver']['served']>0,'Unexpected leftover pan')
            remainder=label['solver']['served']
        else: bowls.update(current)
        for n,group in current.items():
            require(n not in seen,'Serving used twice')
            require(group.keys()==portions[n].keys(),'Changed membership')
            seen.add(n)
            for key,part in group.items():
                a=pan['parts'][str(portions[n][key])]
                b=label['parts'][str(part)]
                ing=[x['ingredients'][str(p['ingredient'])] for x,p in ((pan,a),(label,b))]
                for field in ('name','density_g_cc','per_100g','fdc_id'):
                    require(ing[0][field]==ing[1][field],'Changed ingredient')
                if key[0]!='pool':
                    require(source[a['mesh']]==meshes[b['mesh']],'Geometry changed during transfer')
                    rigid+=1
                np.testing.assert_allclose(a['volume_cc'],b['volume_cc'],atol=.00006,rtol=8.e-6)
            ref=totals(pan,portions[n])
            actual=totals(label,group)
            np.testing.assert_allclose(actual,ref,atol=.0001,rtol=8.e-6)
            items.append(dict(portion=n,vessel=label['vessel'],tubes=sum(k=='core' for k,i in group),
                              nutrition=dict(zip(names,actual))))
        sum_after+=row(label['totals'])
    require(bowls and seen==set(portions),'Provide every serving or the pan with the remainder')
    np.testing.assert_allclose(sum_after,row(pan['totals']),rtol=8.e-6,atol=.0001)
    return dict(seed=pan['seed'],die=expected['die']['cut'],sauce=expected['style'],portions=sorted(items,key=lambda i:i['portion']),
                rigid_bodies_checked=rigid,whole=pan['totals'],after=dict(zip(names,sum_after)),
                difference=dict(zip(names,sum_after-row(pan['totals']))))


if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('pan',type=Path)
    p.add_argument('after',nargs='+',type=Path,help='Individual servings and optionally the remaining pan')
    args=p.parse_args()
    print(json.dumps(compare(read(args.pan),map(read,args.after)),indent=2,allow_nan=False))
