"""Build a self-contained serving trace from validated captures."""
import argparse
import json
from pathlib import Path

from check_transfer import compare,composition,read
from portion_review import frame
from portions import nutrition
from provenance import outside_repo
from review import write


def units(scene):
    groups={}
    for n,parts in composition(scene).items():
        for (kind,i),p in parts.items():
            if kind in ('core','coat'): kind='tube'
            key=f'{kind}/{i}'
            groups.setdefault(key,dict(portion=n,parts=[]))['parts'].append(p)
    return groups


def build(full,after,dest,remaining=None):
    pan=read(full)
    order=[(f,read(f)) for f in after]
    if any(x[0]['vessel']=='skillet' for _,x in order):
        raise ValueError('Provide all servings separately. Use --remaining for the partial pan.')
    order.sort(key=lambda pair:pair[1][0]['solver']['serving'])
    files=[full,*[f for f,_ in order]]
    others=[x for _,x in order]
    result=compare(pan,others)
    if remaining:
        partial=read(remaining)
        if partial[0]['vessel']!='skillet': raise ValueError('Expected a partial skillet')
        gone=partial[0]['solver']['served']
        result['partly_served']=compare(pan,[partial,*[x for x in others if x[0]['solver']['serving']<=gone]])
        files.insert(gone+1,remaining)
        others.insert(gone,partial)
    root=pan[0]
    rows=units(root)
    numbers={k:i+1 for i,k in enumerate(sorted(rows,key=lambda k:(k.split('/')[0]!='tube',int(k.split('/')[1]))))}
    labels=[]
    for k in numbers:
        kind,num=k.split('/')
        ids=rows[k]['parts']
        ingredient=root['ingredients'][str(root['parts'][str(ids[0])]['ingredient'])]
        name=ingredient['name']
        if kind=='pool': name='Loose sauce'
        elif kind=='tube': name=root['solver']['die']['cut'].capitalize()
        nutri=nutrition(root,ids)
        components=[root['ingredients'][str(root['parts'][str(i)]['ingredient'])]['name'] for i in ids]
        labels.append(dict(name=name,unit=rows[k]['portion'],kind=kind,id=int(num),
                           ingredients=components,**nutri))
    cards=[]
    for folder,(scene,_) in zip(files,[pan,*others]):
        info=scene['solver']
        pixels=frame(folder,scene)
        mapping=[0]*(len(scene['parts'])+1)
        for k,r in units(scene).items():
            for j in r['parts']: mapping[j]=numbers[k]
        name='Serving '+str(info['serving']) if info['serving'] else (
            'Left in the pan' if info['served'] else 'Full pan')
        cards.append(dict(**pixels,name=name,totals=scene['totals'],mapping=mapping,
                          served=info['served'],serving=info['serving'],n=len(info['units']),
                          width=scene['camera']['width'],height=scene['camera']['height']))
    data=dict(result=result,seed=str(root['seed']),cards=cards,labels=labels)
    if dest.suffix!='.html' or any(f.resolve() in dest.resolve().parents for f in files):
        raise ValueError('Write an HTML file outside the input bundles')
    dest.parent.mkdir(parents=True,exist_ok=True)
    here=Path(__file__).parent
    template=(here/'transfer_review.html').read_text().replace('/* MATH */',(here/'portion_math.js').read_text())
    write(dest,template,data)
    print(len(labels),'items,',len(cards),'frames. Differences after plating',json.dumps(result['difference']))


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('full',type=Path)
    parser.add_argument('after',nargs='+',type=Path)
    parser.add_argument('--remaining',type=Path)
    parser.add_argument('--out',type=outside_repo,required=True)
    args=parser.parse_args()
    build(args.full,args.after,args.out,args.remaining)
