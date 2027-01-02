"""Finite, resumable, storage-bounded generation. No uploads or training side effects."""
import argparse
import json
from pathlib import Path
import shutil
import subprocess
import sys

import numpy as np
from validate import validate
from check_pairs import matched
from catalog import FAMILIES
from device_light import MODES
from provenance import VERSION,check_completed,sha256,outside_repo,versions,verify

HERE=Path(__file__).resolve().parent


def plan(index):
    # All views and layouts of a scene are indivisible. Independent
    # namespaces keep held-out scenes out of the development sampler.
    rng=np.random.default_rng([index,311])
    # Split assignment must never change when families are added.
    block,offset=divmod(index,60)
    if offset<48:
        split,position='train',block*48+offset
    elif offset<54:
        split,position='dev',block*6+offset-48
    else:
        split,position='lockbox_test',block*6+offset-54
    family=list(FAMILIES)[position%len(FAMILIES)]
    seed=int(np.random.SeedSequence([index,798]).generate_state(1,dtype='uint64')[0])
    return dict(scene=index,seed=seed,recipe=family,
        vessel=str(rng.choice(FAMILIES[family])),
        split=split)


def size(path):
    return sum(p.stat().st_size for p in path.rglob('*') if p.is_file())


def run(args):
    out=outside_repo(args.out)
    out.mkdir(exist_ok=True,parents=True)
    spec=dict(version=VERSION,source=versions()['source'],
              packages=versions()['packages'],platform=versions()['platform'],architecture=versions()['architecture'],
              views=args.views,flow=args.flow,sequence_fps=args.sequence_fps,width=args.width,samples=args.samples,
              backend=args.gpu or 'CPU',paired=args.paired,photosites=args.photosites,blend=args.blend,device_light=args.device_light)
    config=out/'settings.json'
    if config.exists():
        if spec!=json.loads(config.read_text()): raise ValueError('Changed configuration. Use a fresh output directory.')
    else:
        if any(out.iterdir()): raise ValueError('Directory is not a suite')
        config.write_text(json.dumps(spec,indent=1))
    used=size(out)
    for i in range(args.start,args.start+args.count):
        meal=plan(i)
        split=meal['split']
        layouts=['grouped','mixed'] if args.paired and meal['recipe']=='salmon' else ['grouped']
        if (out/split).is_symlink(): raise ValueError('Invalid split directory')
        dest=out/split/f'{i:08d}'
        if (dest/'complete.json').exists():
            check_completed(dest,meal,layouts,args.views,spec['source'])
            print(f'Verified scene {i}',flush=True)
            continue
        stage=dest.with_name('.'+dest.name+'.partial')
        if stage.exists() or stage.is_symlink(): raise ValueError(f'Review or move unfinished work first: {stage}')
        per_view=args.width**2*(520 if args.photosites else 390)+(96*1024**2 if args.blend else 0)
        if args.device_light in ('auto','flash'):
            per_view+=args.width**2*(96 if args.photosites else 24)+(96*1024**2 if args.blend else 0)
        if args.flow: per_view+=args.width**2*52+16*1024**2
        reserve=max(256*1024**2,args.views*len(layouts)*per_view)
        if args.limit_gib*1024**3-used<reserve or shutil.disk_usage(out).free<reserve+2*1024**3:
            print(f'Stopping before scene {i} to preserve disk space.',flush=True)
            return
        stage.mkdir(parents=True)
        print(f'Generating {split} scene {i}',flush=True)
        rows=[]
        originals=[]
        for layout in layouts:
            path=stage/layout
            subprocess.run([sys.executable,str(HERE/'render.py'),'--recipe',meal['recipe'],
                '--vessel',meal['vessel'],'--seed',str(meal['seed']),'--layout',layout,
                *(['--flow'] if args.flow else []),'--sequence-fps',str(args.sequence_fps),'--width',str(args.width),'--samples',str(args.samples),'--views',str(args.views),
                '--device-light',args.device_light,'--gpu',args.gpu,'--out',str(path),*(['--photosites'] if args.photosites else []),
                *(['--blend'] if args.blend else [])],check=True,stdout=subprocess.DEVNULL)
            captures=sorted(marker.parent for marker in path.rglob('VALIDATED'))
            if len(captures)!=args.views: raise ValueError('Missing frame')
            for k,folder in enumerate(captures):
                verify(folder)
                checks=validate(folder)
                data=json.loads((folder/'scene.json').read_text())
                if data['generator']['source']!=spec['source']: raise ValueError('Generator changed during run')
                if k: matched(captures[k-1],folder,verbose=False)
                if originals: matched(originals[k],folder,verbose=False)
                rows.append(dict(path=str(folder.relative_to(stage)),layout=layout,view=k,validation=checks,
                                 seal_sha256=sha256(folder/'VALIDATED')))
            if not originals: originals=captures
        (stage/'complete.json').write_text(json.dumps(dict(meal=meal,frames=rows),indent=1))
        used+=size(stage)
        if used>args.limit_gib*1024**3:
            raise ValueError('Actual scene exceeds budget. Inspect staged files before retrying.')
        stage.rename(dest)
        print(f'Validated {len(rows)} frames, {used/1024**2:.1f} MiB total',flush=True)


if __name__=='__main__':
    p=argparse.ArgumentParser()
    p.add_argument('--out',type=Path,required=True)
    p.add_argument('--start',type=int,default=0)
    p.add_argument('--count',type=int,required=True)
    p.add_argument('--width',type=int,default=768)
    p.add_argument('--views',type=int,default=1)
    p.add_argument('--flow',action='store_true')
    p.add_argument('--sequence-fps',type=int,default=0)
    p.add_argument('--samples',type=int,default=24)
    p.add_argument('--limit-gib',type=float,default=4)
    p.add_argument('--paired',action='store_true')
    p.add_argument('--photosites',action='store_true')
    p.add_argument('--blend',action='store_true')
    p.add_argument('--device-light',choices=MODES,default='auto')
    p.add_argument('--gpu',default='')
    args=p.parse_args()
    if args.start<0 or min(args.views,args.count,args.samples,args.limit_gib)<=0 or args.width<96 or args.width%3:
        p.error("Positive counts and a width divisible by three and at least 96 required")
    if args.flow and args.views<2: p.error('--flow requires two or more views')
    if not 0<=args.sequence_fps<=60: p.error('Invalid sequence rate')
    run(args)
