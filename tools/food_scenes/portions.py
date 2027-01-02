"""Exact counterfactual portions from whole solids, independent of the camera.

Run on a sealed bundle to model a user eating a subset and leaving some
pieces behind. Only parts of the main meal can contribute.
"""
import argparse
import json
from pathlib import Path

import numpy as np


def index(label):
    """Use natural units when a dish is assembled in pieces, ingredient
    groups otherwise. Never estimate fractions from first-hit area.
    """
    parts=label['parts']
    ids={}
    for i,p in parts.items():
        k=p['ingredient']
        if label['ingredients'][str(k)]['target']:
            ids.setdefault(k,[]).append(int(i))
    groups=[]
    def add(name,indices,**removable):
        groups.append(dict(id=len(groups)+1,name=name,parts=sorted(indices),removable=removable))
    if label['recipe']=='pizza':
        for row in label['solver']['slices']:
            add('Slice '+str(row['id']),row['pieces'],crust=[row['rim']])
    elif label['recipe']=='pasta':
        meal=label['solver']
        for dose in sorted(meal['pool']['portions'],key=lambda d:d['portion']):
            n=dose['portion']
            tubes=[p for p in meal['units'] if p['portion']==n]
            sauce=[dose['part']]+[p['coat'] for p in tubes]
            ids=[p['core'] for p in tubes]+sauce
            cheese=[]
            for p in meal.get('extras',[]):
                if p['portion']!=n: continue
                ids.append(p['part'])
                if p['kind']=='parmesan': cheese.append(p['part'])
            omit=dict(sauce=sauce)
            if cheese: omit['parmesan']=cheese
            add('Serving '+str(n),ids,**omit)
    elif label['recipe']=='salad':
        meal=label['solver']
        keys=dict(meal['toppings'],dressing=meal['dressing']['food'])
        add('Salad',[i for group in ids.values() for i in group],**{k:ids[v] for k,v in keys.items()})
    elif label['recipe']=='toast':
        meal=label['solver']
        omissions={'bread':ids[meal['bread']['bread_id']]}
        if meal['egg']:
            omissions['yolk']=ids[meal['egg']['yolk']]
        if meal['avocado']:
            omissions['avocado']=ids[meal['avocado']['ingredient']]
        side=set(meal.get('greens',{}).get('ingredients',{}).values())
        add('Toast',[i for k,group in ids.items() if k not in side for i in group],**omissions)
        if side: add('Salad',[i for k in side for i in ids[k]])
    elif label['recipe']=='burger':
        item=label['solver']['burger_parts']
        bun=label['solver']['bun_parts']
        add('Burger',item,bun=bun)
        side=sorted(set(part for group in ids.values() for part in group)-set(item))
        if side: add('Fries',side)
    else:
        for k in sorted(ids): add(label['ingredients'][str(k)]['name'],ids[k])
    table=np.zeros(32768,'uint16')
    for group in groups:
        table[group['parts']]=group['id']
        group['totals']=nutrition(label,group['parts'])
    return groups,table


def nutrition(label,keys):
    totals={k:0. for k in label['totals']}
    for key in keys:
        row=label['parts'][str(key)]
        food=label['ingredients'][str(row['ingredient'])]
        if not food['target']: raise ValueError('Unrelated food selected')
        grams=row['volume_cc']*food['density_g_cc']
        totals['grams']+=grams
        for k,x in food['per_100g'].items(): totals[k]+=grams*x*.01
    return totals


def consume(label,units=None,leave=(),exclude=()):
    """Input unit and excluded piece IDs are one-based."""
    catalog={item['id']:item for item in label['portions']}
    pick=list(catalog) if units is None else list(units)
    remaining=set(j for item in catalog.values() for j in item['parts'])
    if not set(pick)<=set(catalog) or len(set(pick))!=len(pick):
        raise ValueError('Unknown or duplicate unit')
    options={name for i in pick for name in catalog[i]['removable']}
    if not set(leave)<=options: raise ValueError('Unknown omission for this selection')
    selected=set(j for i in pick for j in catalog[i]['parts'])
    if not set(exclude)<=selected: raise ValueError('Piece outside selected units')
    selected.difference_update(exclude)
    for i in pick:
        for name in leave: selected.difference_update(catalog[i]['removable'].get(name,[]))
    remaining.difference_update(selected)
    return dict(units=pick,leave=sorted(leave),parts=sorted(selected),
                consumed=nutrition(label,sorted(selected)),remaining=nutrition(label,sorted(remaining)))


if __name__=='__main__':
    from provenance import verify
    parser=argparse.ArgumentParser()
    parser.add_argument('folder',type=Path)
    parser.add_argument('--units',nargs='*',type=int,help='One-based IDs. Leave empty for none.')
    parser.add_argument('--leave',nargs='+',default=[],help='Named omissions such as crust')
    parser.add_argument('--exclude',nargs='+',type=int,default=[],help='Individual piece IDs left behind')
    parser.add_argument('--list',action='store_true',help='Print unit IDs, names, totals and supported omissions')
    args=parser.parse_args()
    verify(args.folder)
    data=json.loads((args.folder/'scene.json').read_text())
    if 'portions' not in data: parser.error('Bundle predates portion groups')
    if args.list:
        values=[dict(id=g['id'],name=g['name'],totals=g['totals'],leave=list(g['removable'])) for g in data['portions']]
    else: values=consume(data,args.units,args.leave,args.exclude)
    print(json.dumps(values,indent=2,allow_nan=False))
