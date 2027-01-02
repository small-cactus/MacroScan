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


def project_window(points,faces,K,height,width):
    """Integrate a single part in a tight pixel window, even outside the
    frame. If the lens plane intersects it, only homogeneous clipping can
    determine the footprint, so use the whole frame.
    """
    if np.max(points[:,2])<=0: return 0,0,np.empty((0,0))
    sx,sy,ex,ey=0,0,width,height
    if np.min(points[:,2])>1.e-6:
        xy=points[:,:2]/points[:,2:3]
        lo=np.floor(xy.min(0)*[K[0,0],K[1,1]]+K[:2,2])
        hi=np.ceil(xy.max(0)*[K[0,0],K[1,1]]+K[:2,2])
        sx,sy=np.clip(lo-1,0,(width,height)).astype(int)
        ex,ey=np.clip(hi+1,0,(width,height)).astype(int)
        if sx>=ex or sy>=ey: return 0,0,np.empty((0,0))
    local=K.astype(float).copy()
    local[0,2]-=sx
    local[1,2]-=sy
    volume=np.zeros((ey-sy,ex-sx),'d')
    project(points,faces,local,volume)
    if not np.isfinite(volume).all() or np.min(volume)<-1.e-6:
        raise ValueError('Negative or nonfinite part volume')
    np.maximum(volume,0.,out=volume)
    return sx,sy,volume


def dense_mass(folder):
    folder=Path(folder)
    label=json.loads((folder/'scene.json').read_text())
    cam=label['camera']
    n=len(label['ingredients'])
    h,w=cam['height'],cam['width']
    if w*h>2**31-1: raise ValueError('Resolution exceeds pixel address space')
    K=np.asarray(cam['K'])
    grams=np.empty((n,h,w),dtype='f')
    outside=np.zeros(n)
    in_frame=np.zeros(n)
    hidden_center=np.zeros(n)
    with np.load(folder/'ground_truth.npz') as gt:
        front=gt['ingredient_id']
        objects=gt['object_id']
    count=len(label['parts'])
    visible=np.bincount(objects.ravel(),minlength=count+1)[1:count+1]
    # Stable packed rows, one for each food mesh instance. No full-size
    # image allocation per grain, scattering seed or herb.
    part_g=np.zeros(count)
    missing=np.zeros(count)
    pixels=[None]*count
    weights=[None]*count
    part_ingredient=np.zeros(count,dtype='uint16')
    with np.load(folder/'solids.npz') as data:
        names=data['names'].tolist()
        points=data['vertices_m'].astype('d')
        faces=data['triangles']
        vo,to=data['vertex_offsets'],data['triangle_offsets']
        meshes={name:(points[vo[i]:vo[i+1]],faces[to[i]:to[i+1]]) for i,name in enumerate(names)}
        transforms=np.linalg.inv(np.asarray(cam['cv_camera_to_world_m']))@data['local_to_world_m']
        by_ingredient=[[] for i in range(n)]
        for pose,i in zip(transforms,data['part_id']):
            rec=label['parts'][str(i)]
            by_ingredient[rec['ingredient']-1].append((int(i)-1,pose,rec))
        for j,instances in enumerate(by_ingredient):
            info=label['ingredients'][str(j+1)]
            field=np.zeros((h,w),dtype='d')
            for index,pose,part in instances:
                if not 0<=index<count or pixels[index] is not None: raise ValueError('Invalid part index')
                v,f=meshes[part['mesh']]
                a,b,local=project_window((v@pose[:3,:3].T+pose[:3,3])*1000.,f,K,h,w)
                local*=info['density_g_cc']*.001
                field[b:b+len(local),a:a+local.shape[1]]+=local
                yy,xx=np.nonzero(local.astype('f'))
                pixels[index]=((yy+b)*w+xx+a).astype('i4')
                weights[index]=local[yy,xx].astype('f')
                part_g[index]=local.sum()
                expected=part['volume_cc']*info['density_g_cc']
                missing[index]=max(0.,expected-part_g[index])
                if part_g[index]>expected+max(1.e-7,1.e-6*expected):
                    raise ValueError('Projected mass exceeds part volume: '+part['mesh'])
                part_ingredient[index]=j+1
            total=info['nutrition']['grams']
            in_frame[j]=field.sum()
            if in_frame[j]>total+max(.00001,total*1e-6):
                raise ValueError('Mass projection exceeded recipe')
            outside[j]=max(0.,total-in_frame[j])
            grams[j]=field
            # An occlusion proxy. The mass is integrated over the whole
            # pixel, while its occluder is identified at the central ray.
            hidden_center[j]=field[(front!=j+1)&(front!=0)].sum()
    offsets=np.cumsum([0]+list(map(len,pixels)),dtype='i8')
    np.savez_compressed(folder/'mass.npz',grams=grams,ingredient_id=np.arange(1,n+1,dtype=np.uint16),
        K=K,in_frame_g=in_frame,outside_g=outside,behind_other_food_center_g=hidden_center,
        part_id=np.arange(1,count+1,dtype=np.uint16),part_ingredient_id=part_ingredient,
        part_in_frame_g=part_g,part_outside_g=missing,part_visible_pixels=visible,
        part_offsets=offsets,part_pixels=np.concatenate(pixels),part_grams=np.concatenate(weights))
    return dict(file='mass.npz',method='signed_pixel_pyramids_v1',unit='g',height=h,width=w,
                parts='row_major_sparse_v1')


if __name__=='__main__':
    import sys
    for folder in sys.argv[1:]:
        print(folder,dense_mass(folder))
