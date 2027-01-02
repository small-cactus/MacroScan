"""Reusable world-space triangle accelerator for exact pinhole visibility."""
import ctypes
from functools import lru_cache
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

import numpy as np


@lru_cache(maxsize=1)
def backend():
    def buf(t,n): return np.ctypeslib.ndpointer(t,ndim=n,flags=('C_CONTIGUOUS','ALIGNED'))
    with TemporaryDirectory() as tmp:
        dst=Path(tmp)/'visibility.so'
        subprocess.run([os.environ.get('CXX','c++'),'-O3','-std=c++17','-shared','-fPIC',
                        str(Path(__file__).with_suffix('.cpp')),'-o',str(dst)],check=True)
        lib=ctypes.CDLL(str(dst))
    nt,ptr=ctypes.c_int,ctypes.c_void_p
    lib.visibility_create.argtypes=[buf(np.float32,2),nt,buf(np.int32,2),nt,buf(np.uint16,1)]
    lib.visibility_create.restype=ptr
    lib.visibility_close.argtypes=[ptr]
    lib.visibility_close.restype=None
    lib.visibility_cast.argtypes=[ptr,buf(np.float64,1),nt,buf(np.float64,2),buf(np.float64,1),
                                   buf(np.float64,1),buf(np.uint16,1)]
    lib.visibility_cast.restype=None
    return lib


class Geometry:
    def __init__(self,v,f,keys):
        v=np.ascontiguousarray(v,dtype=np.float32)
        f=np.ascontiguousarray(f,dtype=np.int32)
        keys=np.ascontiguousarray(keys,dtype=np.uint16)
        if (v.ndim!=2 or v.shape[1]!=3 or f.ndim!=2 or f.shape[1]!=3 or not np.isfinite(v).all()
                or keys.shape!=(len(f),) or not len(f) or len(f)>=2**30 or len(v)>=2**30
                or f.min()<0 or f.max()>=len(v) or keys.min()==0 or keys.max()>=32768):
            raise ValueError('Invalid scene surface')
        self.lib=backend()
        self.ptr=self.lib.visibility_create(v,len(v),f,len(f),keys)
        if not self.ptr: raise MemoryError('Cannot build scene visibility tree')

    def __enter__(self):
        return self

    def __exit__(self,*args):
        self.lib.visibility_close(self.ptr)
        self.ptr=None

    def first(self,origin,points,near):
        """Nearest hit, using a segment parameter with a small endpoint margin."""
        origin=np.ascontiguousarray(origin,dtype=float)
        points=np.ascontiguousarray(points,dtype=float)
        near=np.ascontiguousarray(near,dtype=float)
        if (not self.ptr or origin.shape!=(3,) or points.ndim!=2 or points.shape[1]!=3
                or near.shape!=(len(points),) or not np.isfinite(near).all() or len(points)>=2**30
                or not np.isfinite(origin).all() or not np.isfinite(points).all()):
            raise ValueError('Invalid visibility rays')
        depth=np.empty(len(points))
        ids=np.empty(len(points),dtype=np.uint16)
        self.lib.visibility_cast(self.ptr,origin,len(points),points,near,depth,ids)
        return depth,ids


def export_environment(dest):
    """Record evaluated meshes, including bevels and glass, without duplicating food."""
    import bpy
    graph=bpy.context.evaluated_depsgraph_get()
    vertices=[]
    faces=[]
    ids=[]
    offset=0
    for original in bpy.context.scene.objects:
        key=original.pass_index
        if original.type!='MESH' or key<30000 or original.hide_render: continue
        ob=original.evaluated_get(graph)
        mesh=ob.data
        mesh.calc_loop_triangles()
        v=np.empty(3*len(mesh.vertices),dtype=np.float32)
        mesh.vertices.foreach_get('co',v)
        f=np.empty(3*len(mesh.loop_triangles),dtype=np.int32)
        mesh.loop_triangles.foreach_get('vertices',f)
        m=np.asarray(ob.matrix_world,dtype='f')
        vertices.append(v.reshape(-1,3)@m[:3,:3].T+m[:3,3])
        faces.append(f.reshape(-1,3)+offset)
        ids.append(np.full(len(f)//3,key,dtype=np.uint16))
        offset+=len(v)//3
    np.savez_compressed(dest/'environment.npz',vertices_m=np.vstack(vertices),
                        triangles=np.vstack(faces),object_id=np.concatenate(ids))


def reconstruct(folder,label):
    """Assemble all world surfaces, including non-target food and kitchen props."""
    with np.load(folder/'environment.npz') as f:
        v=[f['vertices_m']]
        t=[f['triangles']]
        keys=[f['object_id']]
    offset=len(v[0])
    with np.load(folder/'solids.npz') as f:
        base=f['vertices_m']
        triangles=f['triangles']
        vo,to=f['vertex_offsets'],f['triangle_offsets']
        lookup={name:i for i,name in enumerate(f['names'].tolist())}
        for key,m in zip(f['part_id'],f['local_to_world_m']):
            i=lookup[label['parts'][str(key)]['mesh']]
            xyz=base[vo[i]:vo[i+1]]
            v.append(xyz@m[:3,:3].T+m[:3,3])
            t.append(triangles[to[i]:to[i+1]]+offset)
            keys.append(np.full(to[i+1]-to[i],key,np.uint16))
            offset+=len(xyz)
    return Geometry(np.vstack(v),np.vstack(t),np.concatenate(keys))
