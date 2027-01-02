"""Exercise a complete food/vessel matrix without rendering or keeping samples."""
import argparse
from itertools import product
import json
from pathlib import Path
import tempfile
import time

import numpy as np

from catalog import FAMILIES,GRILL,OPTIONS
from geometry import save_solids
from packing import gate,report
from render import cook,setup
from tabletop import furnish,CONTEXTS
from validate import check_solids,check_slices
from provenance import versions


def scenarios(families):
    for family in families:
        layouts=['grouped','mixed'] if family=='salmon' else ['grouped']
        menus=[','.join(m) for m in product(*GRILL.values())] if family=='grill' else [None]
        if family in OPTIONS: menus=OPTIONS[family]
        yield from product([family],FAMILIES[family],layouts,menus)


def exercise(seed,family,vessel,layout,menu,step,context=None):
    setup(seed,96,1,None)
    with tempfile.TemporaryDirectory() as tmp:
        root=Path(tmp)
        scene,kind,z,lighting=cook(seed,family,vessel,layout,menu)
        adjacent=furnish(scene,seed,kind,family,context) if context else None
        save_solids(scene,root)
        label=dict(scene.labels(),recipe=family,solver=scene.solver,vessel=kind)
        if adjacent: label['context']=adjacent
        (root/'scene.json').write_text(json.dumps(label,allow_nan=False))
        label=json.loads((root/'scene.json').read_text())
        check_solids(root/'solids.npz',label)
        if family=='pizza': check_slices(label)
        if family=='pasta':
            from check_transfer import composition
            from portions import index
            label['portions']=index(label)[0]
            composition(label)
        qa=report(root,step)
        gate(label,qa)
        extra={}
        if scene.secondary:
            other=report(root,step,guest=True)
            gate(label,other,guest=True)
            extra['guest']=dict(recipe=adjacent['props']['guest']['recipe'],parts=other['parts'],
                                relative_volume_error=other['relative_volume_error'])
        return dict(parts=qa['parts'],totals=label['totals'],balance=qa['balance'],**extra,**{
            k:qa[k] for k in ('relative_volume_error','shared_fraction','inside_vessel_fraction',
                              'large_gaps','gap_cc','union_cc')})


def main():
    p=argparse.ArgumentParser()
    p.add_argument('--families',nargs='+',choices=list(FAMILIES),default=list(FAMILIES))
    p.add_argument('--menus',nargs='+',help='Restrict to these named menu choices')
    p.add_argument('--vessels',nargs='+',help='Restrict to these serving vessels')
    p.add_argument('--seed',type=int,default=0)
    p.add_argument('--context',choices=CONTEXTS)
    p.add_argument('--repeat',type=int,default=1)
    p.add_argument('--step',type=float,default=.32)
    args=p.parse_args()
    if args.seed<0 or args.repeat<1 or not .125<=args.step<=.32: p.error('Invalid audit settings')
    cases=[c for c in scenarios(args.families) if
           (args.menus is None or c[3] in args.menus) and
           (args.vessels is None or c[1] in args.vessels)]
    if not cases: p.error('No compatible food and vessel combinations')
    for values,idx in ((args.menus,3),(args.vessels,1)):
        missing=set(values or [])-{c[idx] for c in cases}
        if missing: p.error('No compatible case for '+', '.join(sorted(missing)))
    errors=0
    index=args.seed
    print(json.dumps(dict(generator=versions(),step_mm=args.step)),flush=True)
    for _ in range(args.repeat):
        for case in cases:
            family,vessel,layout,menu=case
            rec=dict(seed=index,recipe=family,vessel=vessel,layout=layout,menu=menu)
            start=time.perf_counter()
            try:
                if args.context: rec['context']=args.context
                with np.errstate(invalid='raise',divide='raise'):
                    rec['audit']=exercise(index,*case,args.step,args.context)
            except Exception as error:
                errors+=1
                rec['failure']=repr(error)
            rec['runtime']=time.perf_counter()-start
            print(json.dumps(rec,allow_nan=False),flush=True)
            index+=1
    if errors: raise SystemExit(f'{errors} failed scenes out of {index-args.seed}')


if __name__=='__main__':
    main()
