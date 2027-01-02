"""Small, orientation-neutral photo diagnostics at a matched long edge.

Supply permitted local reference photos, selected separately for lighting,
food and angle. No images are saved or uploaded. A statistic matching that of
the reference set is not evidence of perceptual equivalence.
"""
import argparse
import json
from pathlib import Path
import cv2
import numpy as np
from PIL import Image, ImageOps


def measure(rgb,edge=720):
    height,width,c=rgb.shape
    if c!=3 or edge>max(height,width) or edge<192:
        raise ValueError('Need three channels and enough native pixels for the requested comparison')
    ratio=edge/max(width,height)
    rgb=cv2.resize(rgb.astype('f'),(round(width*ratio),round(height*ratio)),interpolation=cv2.INTER_AREA)
    y=rgb@np.array([.213,.715,.072],'f')
    chroma=np.ptp(rgb,axis=2)
    f=dict(mid_y=float(np.percentile(y,50)),shadow_y=float(np.percentile(y,5)),
           bright_y=float(np.percentile(y,95)),near_black_pct=100*float(np.mean(y<=9)),
           near_white_pct=100*float(np.mean(y>=246)),
           clipped_color_pct=100*float(np.mean(rgb.max(axis=2)>=253)),
           chroma_median=float(np.median(chroma)),chroma_p95=float(np.percentile(chroma,95)),
           red_minus_blue=float(np.mean(rgb[...,0]-rgb[...,2])))
    for key,sigma in [('fine',.83),('local',3.2),('coarse',16.)]:
        delta=y-cv2.GaussianBlur(y,(0,0),sigma)
        f[key+'_rms']=float(np.sqrt(np.mean(delta**2)))
        f[key+'_p99']=float(np.percentile(np.abs(delta),99))
    # Compare chromatic and luminance texture on a common spatial scale.
    color=rgb-y[...,None]
    residual=color-cv2.GaussianBlur(color,(0,0),1.)
    f['fine_chroma_rms']=float(np.sqrt(np.mean(residual**2)))
    f['fine_over_coarse']=f['fine_rms']/max(.001,f['coarse_rms'])
    # Variation in quieter areas of the frame. This includes texture and
    # sharpening artifacts as well as sensor noise.
    delta=y-cv2.GaussianBlur(y,(0,0),1.)
    patch=cv2.boxFilter(delta**2,-1,(13,13))
    f['quiet_rms']=float(np.sqrt(np.maximum(0.,np.percentile(patch,12))))
    return f


def image(path,edge):
    with Image.open(path) as im:
        rgb=np.asarray(ImageOps.exif_transpose(im).convert('RGB'))
    return measure(rgb,edge)


def summarize(rows):
    if not rows: raise ValueError('At least one reference and one candidate are required')
    return {key:dict(mean=float(np.mean([r[key] for r in rows])),
                     sd=float(np.std([r[key] for r in rows]))) for key in rows[0]}


def compare(reference,synthetic,edge):
    a,b=[summarize([image(p,edge) for p in paths]) for paths in (reference,synthetic)]
    print('Mean and standard deviation at',edge,'pixels on the long edge')
    print(f"{'metric':<22}{'reference':>20}{'candidate':>20}")
    for key in a:
        print(f"{key:<22}",*(f"{item[key]['mean']:9.3f} ±{item[key]['sd']:8.3f}" for item in (a,b)))
    return dict(edge=edge,reference=dict(n=len(reference),metrics=a),
                candidate=dict(n=len(synthetic),metrics=b))


if __name__=='__main__':
    p=argparse.ArgumentParser()
    p.add_argument('--reference',nargs='+',type=Path,required=True)
    p.add_argument('--candidate',nargs='+',type=Path,required=True)
    p.add_argument('--edge',type=int,default=720)
    p.add_argument('--report',type=Path)
    args=p.parse_args()
    result=compare(args.reference,args.candidate,args.edge)
    if args.report:
        from provenance import outside_repo
        outside_repo(args.report).write_text(json.dumps(result,indent=1,allow_nan=False))
