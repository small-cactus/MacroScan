"""Offline sensor comparison. See README for data source, splits and limits."""
import argparse
from io import BytesIO
import hashlib
import json
from pathlib import Path
import zipfile

import cv2
import numpy as np

from depth_response import response
from sensor import rays


def recorded(archive, stride):
    with zipfile.ZipFile(archive) as z:
        def read(name):
            return cv2.imdecode(np.frombuffer(z.read(name),np.uint8),cv2.IMREAD_UNCHANGED)
        for name in sorted(n for n in z.namelist() if n.startswith('depth/') and n.endswith('.png'))[::stride]:
            depth=read(name)
            confidence=read(name.replace('depth/','confidence/'))
            if depth.shape!=confidence.shape or depth.shape!=(192,256) or depth.dtype!=np.uint16:
                raise ValueError('Expected registered 256 × 192 mm PNG and confidence')
            yield depth.astype('f'),confidence


def pose_metrics(archive):
    with zipfile.ZipFile(archive) as z:
        a=np.loadtxt(BytesIO(z.read('odometry.csv')),skiprows=1,delimiter=',',usecols=range(13))
    dt=np.diff(a[:,0])
    q=a[:,5:9]
    q/=np.linalg.norm(q,axis=1)[:,None]
    w=2*np.arccos(np.clip(np.abs((q[1:]*q[:-1]).sum(1)),0,1))/dt
    speed=np.linalg.norm(np.diff(a[:,2:5],axis=0),axis=1)/dt
    def stats(v):
        return dict(mean=float(v.mean()),percentiles_10_50_90_99=np.percentile(v,[10,50,90,99]).tolist())
    return dict(frames=len(a),metres_per_s=stats(speed),rad_per_s=stats(w),focal_over_long_edge=stats(a[:,9]/1920))


def simulated(paths, reprocess):
    for path in paths:
        with np.load(path) as d:
            if not reprocess:
                yield d['sensor_mm'],d['confidence']
                continue
            # Re-evaluate only the sensor on the same ideal depth as archived
            # in a v1 bundle. No change to scene, camera, geometry or rays.
            label=json.loads(path.with_name('scene.json').read_text())
            cam=label['camera']
            v=rays(dict(width=192,height=256,K=d['K']))@np.array(cam['cv_camera_to_world_m'])[:3,:3].T
            def reduce(a):
                return cv2.resize(a,(192,256),interpolation=cv2.INTER_AREA)
            with np.load(path.with_name('ground_truth.npz')) as g:
                inc=np.abs((reduce(g['normal_world'])*v).sum(2)/np.linalg.norm(v,axis=-1)).astype('f')
                alb=reduce(g['base_color'].mean(2))
                spec=reduce(np.maximum(g['metallic'],.36*g['coat']))
            rng=np.random.default_rng([label['seed'],label['view'],9701])
            out=response(d['clean_mm'],inc,alb,spec,rng)
            yield out['sensor_mm'],out['confidence']


def summary(frames):
    # Compare like quantization and physical units. Exclude missing depth
    # from both the high-pass statistic and its filter neighborhood.
    totals=[]
    for z,c in frames:
        good=(z>0)&np.isfinite(z)
        mm=np.where(good,np.rint(z),0).astype('f')
        safe=cv2.erode(good.astype('B'),np.ones((9,9),'B'))>0
        hp=np.abs(mm-cv2.GaussianBlur(mm,(9,9),1.1))
        def fraction(mask): return float(mask.mean())
        relief=cv2.dilate(mm,np.ones((5,5),'B'))-cv2.erode(mm,np.ones((5,5),'B'))
        totals.append(dict(missing=fraction(~good),confidence_high=fraction(c==2),
            confidence_low=fraction(c==0),
            confidence_boundary=fraction(cv2.dilate(c,None)!=cv2.erode(c,None)),
            median_hp_mm=float(np.median(hp[safe])),
            p95_hp_mm=float(np.percentile(hp[safe],95)),
            median_smooth_hp_mm=float(np.median(hp[safe&(relief<7)]))))
    if not totals: raise ValueError("No measurements")
    return dict(frames=len(totals),mean={k:float(np.mean([t[k] for t in totals])) for k in totals[0]})


def study(args):
    paths=sorted(f for f in args.gallery.rglob('depth.npz') if f.with_name('VALIDATED').is_file())
    if args.stride<1: raise ValueError('Use a positive stride')
    results=dict(stride=args.stride,stored=summary(simulated(paths,False)),references={})
    if args.reprocess:
        results['reprocessed']=summary(simulated(paths,True))
    for p in args.archives:
        with p.open('rb') as f:
            sha256=hashlib.file_digest(f,'sha256').hexdigest()
        results['references'][p.stem]=dict(sha256=sha256,pose=pose_metrics(p),
                                        depth=summary(recorded(p,args.stride)))
    return results


if __name__=='__main__':
    parser=argparse.ArgumentParser()
    parser.add_argument('gallery',type=Path)
    parser.add_argument('archives',type=Path,nargs='+')
    parser.add_argument('--reprocess',action='store_true')
    parser.add_argument('--stride',type=int,default=70)
    print(json.dumps(study(parser.parse_args()),allow_nan=False,indent=2))
