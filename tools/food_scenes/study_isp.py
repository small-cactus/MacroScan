"""Replay a phone processing revision on sealed exposures without altering them."""
import argparse
import json
from pathlib import Path

import numpy as np
import OpenEXR
from PIL import Image

from provenance import outside_repo, verify, versions, sha256
from sensor import channel, phone
from study_images import image, summarize


def replay(root,out,edge):
    verify(root)
    label=json.loads((root/'scene.json').read_text())
    camera=label['camera']
    index=0 if camera.get('sequence') else label['view']
    rng=np.random.default_rng([label['seed'],index,921])
    photons=np.random.default_rng([label['seed'],label['view'],922]) if camera.get('sequence') else None
    field=channel(OpenEXR.File(str(root/'rgb.exr'),separate_channels=True).channels(),'Combined','RGB')
    result,raw,meta=phone(field,camera,rng,photons=photons)
    with np.load(root/'sensor.npz') as data:
        same_raw=bool(np.array_equal(raw,data['bayer12']))
    Image.fromarray(result).save(out,quality=meta['jpeg_quality'],subsampling=0)
    return dict(seed=label['seed'],view=label['view'],input=sha256(root/'VALIDATED'),
        layout=label['layout'],recipe=label['recipe'],same_bayer12=same_raw,
        output=out.name,isp=meta,before=image(root/'photo.jpg',edge),after=image(out,edge))


def main():
    p=argparse.ArgumentParser()
    p.add_argument('--captures',type=Path,nargs='+',required=True)
    p.add_argument('--reference',type=Path,nargs='+',required=True)
    p.add_argument('--out',type=Path,required=True)
    p.add_argument('--edge',type=int,default=720)
    args=p.parse_args()
    folder=outside_repo(args.out)
    if any(root.resolve() in folder.parents for root in args.captures):
        p.error("Replays must stay outside all input captures")
    if len({r.resolve() for r in args.captures})!=len(args.captures):
        p.error("Duplicate input")
    rows=[image(r,args.edge) for r in args.reference]
    folder.mkdir(parents=True)
    generator=versions()
    results=[replay(root,folder/f'{i:03}.jpg',args.edge) for i,root in enumerate(args.captures)]
    data=dict(generator=generator,edge=args.edge,captures=len(results),references=len(rows),
              references_sha256=[sha256(r) for r in args.reference],
              measurements=dict(reference=summarize(rows),
                **{k:summarize([v[k] for v in results]) for k in ('before','after')}),frames=results)
    (folder/'comparison.json').write_text(json.dumps(data,allow_nan=False,indent=1))
    print(f"{len(rows)} references, {len(results)} exposures, "
          f"{sum(v['same_bayer12'] for v in results)} exact raw replays")
    print(f"{'metric':<22}{'reference':>10}{'before':>10}{'after':>10}")
    for key in data['measurements']['reference']:
        print(f"{key:<22}",*(f"{row[key]['mean']:9.3f}" for row in data['measurements'].values()))


if __name__=='__main__':
    main()
