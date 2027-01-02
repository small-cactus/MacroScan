"""Integrate food inside each pixel's pyramid, including hidden ingredients."""
import ctypes
from functools import lru_cache
import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

import numpy as np


@lru_cache(maxsize=1)
def kernel():
    # A single C ABI entry, compiled from the adjacent source in a private
    # directory. The library can be unlinked once loaded on macOS and Linux.
    with TemporaryDirectory() as tmp:
        dst=Path(tmp)/'project.so'
        subprocess.run([os.environ.get('CXX','c++'),'-O3','-std=c++17','-shared','-fPIC',
            str(Path(__file__).with_name('volume_pixels.cpp')),'-o',str(dst)],check=True)
        fn=ctypes.CDLL(str(dst)).project_mm3
        floats=np.ctypeslib.ndpointer(np.float64,ndim=2,flags=('C_CONTIGUOUS','ALIGNED'))
        facets=np.ctypeslib.ndpointer(np.int32,ndim=2,flags=('C_CONTIGUOUS','ALIGNED'))
        fn.argtypes=[floats,facets,ctypes.c_int,floats,ctypes.c_int,ctypes.c_int,*[ctypes.c_double]*4]
        fn.restype=None
        return fn


def project(points_mm,faces,K,out):
    v=np.ascontiguousarray(points_mm,dtype=np.float64)
    f=np.ascontiguousarray(faces,dtype=np.int32)
    if v.size==0 or f.size==0 or out.size>2**31-1:
        raise ValueError("Empty mesh or output too large")
    if v.ndim!=2 or v.shape[1]!=3 or f.ndim!=2 or f.shape[1]!=3:
        raise ValueError("Expected vertex and triangle triples")
    if not out.flags.writeable or f.min()<0 or f.max()>=len(v) or not np.isfinite(v).all():
        raise ValueError("Invalid projection data")
    fx,fy,cx,cy=K[0][0],K[1][1],K[0][2],K[1][2]
    if fx<=0 or fy<=0 or not np.isfinite([fx,fy,cx,cy]).all() or not np.array_equal(K,[[fx,0,cx],[0,fy,cy],[0,0,1]]):
        raise ValueError('Invalid pinhole')
    kernel()(v,f,len(f),out,out.shape[1],out.shape[0],fx,fy,cx,cy)


def dense_mass(folder):
    folder=Path(folder)
    label=json.loads((folder/'scene.json').read_text())
    cam=label['camera']
    n=len(label['ingredients'])
    h,w=cam['height'],cam['width']
    K=np.asarray(cam['K'])
    grams=np.empty((n,h,w),dtype='f')
    outside=np.zeros(n)
    in_frame=np.zeros(n)
    hidden_center=np.zeros(n)
    with np.load(folder/'ground_truth.npz') as gt:
        front=gt['ingredient_id']
    with np.load(folder/'solids.npz') as data:
        names=data['names'].tolist()
        points=data['vertices_m'].astype('d')
        faces=data['triangles']
        vo,to=data['vertex_offsets'],data['triangle_offsets']
        meshes={name:(points[vo[i]:vo[i+1]],faces[to[i]:to[i+1]]) for i,name in enumerate(names)}
        transforms=np.linalg.inv(np.asarray(cam['cv_camera_to_world_m']))@data['local_to_world_m']
        by_ingredient=[[] for i in range(n)]
        for pose,i in zip(transforms,data['part_id']):
            info=label['parts'][str(i)]
            by_ingredient[info['ingredient']-1].append((pose,info['mesh']))
        for j,instances in enumerate(by_ingredient):
            info=label['ingredients'][str(j+1)]
            field=np.zeros((h,w),dtype='d')
            for pose,name in instances:
                v,f=meshes[name]
                project((v@pose[:3,:3].T+pose[:3,3])*1000,f,K,field)
            if not np.isfinite(field).all() or field.min() < -1e-6:
                raise ValueError('Negative or invalid projected volume in '+info['name'])
            np.maximum(field,0.,out=field)
            field*=info['density_g_cc']*.001
            total=info['nutrition']['grams']
            in_frame[j]=field.sum()
            if in_frame[j]>total+max(.00001,total*1e-6):
                raise ValueError('Mass projection exceeded recipe')
            outside[j]=max(0.,total-in_frame[j])
            grams[j]=field
            # An occlusion proxy. The mass is integrated over
            # the pixel, while its occluder is identified at the central ray.
            hidden_center[j]=field[(front!=j+1)&(front!=0)].sum()
    np.savez_compressed(folder/'mass.npz',grams=grams,ingredient_id=np.arange(1,n+1,dtype=np.uint16),
        K=K,in_frame_g=in_frame,outside_g=outside,behind_other_food_center_g=hidden_center)
    return dict(file='mass.npz',method='signed_pixel_pyramids_v1',unit='g',height=h,width=w)


if __name__=='__main__':
    import sys
    for folder in sys.argv[1:]:
        print(folder,dense_mass(folder))
