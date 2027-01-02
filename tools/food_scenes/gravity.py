"""Minimize gravitational potential on a measured contact surface."""
from functools import lru_cache
import ctypes
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
import numpy as np


@lru_cache(maxsize=1)
def kernel():
    with TemporaryDirectory() as tmp:
        so=Path(tmp)/'gravity.so'
        subprocess.run([os.environ.get('CXX','c++'),'-O3','-std=c++17','-shared','-fPIC',
                        str(Path(__file__).with_name('gravity.cpp')),'-o',str(so)],check=True)
        fn=ctypes.CDLL(str(so)).rest_height
        def arr(t,nd):
            return np.ctypeslib.ndpointer(t,ndim=nd,flags=('C_CONTIGUOUS','ALIGNED'))
        integer=ctypes.c_int
        fn.argtypes=[arr(np.float64,2),integer,arr(np.int32,2),integer,arr(np.float64,3),integer,
                     arr(np.float32,2),integer,ctypes.c_double,arr(np.float64,1)]
        fn.restype=integer
        return fn


def solid(geo):
    """Triangulate oriented, convex faces and take a volume centroid."""
    points,polygons=geo
    points=np.ascontiguousarray(points,dtype=float)
    faces=np.array([(f[0],f[i],f[i+1]) for f in polygons for i in range(1,len(f)-1)],np.int32)
    if (points.ndim!=2 or points.shape[1]!=3 or not np.isfinite(points).all() or not len(faces)
            or faces.min()<0 or faces.max()>=len(points)):
        raise ValueError('Invalid settling solid')
    v=points[faces]
    w=np.einsum('ij,ij->i',v[:,0],np.cross(v[:,1],v[:,2]))
    if w.sum()<=0.: raise ValueError('Nonpositive solid volume')
    com=np.average(v.sum(1)*.25,axis=0,weights=w)
    return points,faces,com


def tilts(a,n=8):
    """Spin about horizontal axes spanning the directions of possible tipping."""
    az=np.arange(n)*2.*np.pi/n
    axes=np.column_stack((np.cos(az),np.sin(az),np.zeros(n)))
    skew=np.cross(axes[:,None,:],np.eye(3)).transpose(0,2,1)
    return np.eye(3)+np.sin(a)*skew+(1.-np.cos(a))*skew@skew


def settle(geometry,rotation,xy,surface,step):
    """Tilt first, then allow a limited lateral slip under load. Lower each
    trial vertically and accept only tilts that reduce gravitational energy.
    The lattice is stationary and later pieces do not roll earlier ones.
    """
    v,f,com=geometry
    xy=np.asarray(xy,dtype=float)
    rotation=np.asarray(rotation,dtype=float)
    surface=np.ascontiguousarray(surface,dtype=np.float32)
    if (surface.ndim!=2 or surface.shape[0]!=surface.shape[1] or surface.shape[0]%2!=1
            or not np.isfinite(step) or step<=0 or not np.isfinite(xy).all()
            or xy.shape!=(2,) or rotation.shape!=(3,3) or not np.isfinite(rotation).all()):
        raise ValueError('Invalid support, transform or scale')
    center=xy+(rotation@com)[:2]
    def heights(poses,shift=0.):
        # Poses specify the position of the local origin at zero COM height.
        delta=-(poses@com)
        delta[:,:2]=np.rint((center+shift+delta[:,:2])/step)*step
        m=np.ascontiguousarray(np.concatenate((poses,delta[:,:,None]),axis=2))
        out=np.empty(len(m))
        if kernel()(v,len(v),f,len(f),m,len(m),surface,len(surface),step,out):
            raise ValueError('Contact kernel failed')
        return out,delta
    (h,), (best,)=heights(rotation[None])
    h0=h
    if not np.isfinite(h0): raise ValueError('Body off support')
    for scale in (.175,.058,.019,.006,.002):
        spin=tilts(scale)
        for _ in range(3):
            poses=spin@rotation
            z,delta=heights(poses)
            i=np.argmin(z)
            if z[i]>=h-.002: break
            h,best,rotation=z[i],delta[i],poses[i]
        if scale in (.175,.058):
            # A very uneven landing can produce enough downhill force to
            # overcome static friction. Walk at most one lattice interval
            # per direction and test for the next lower contact anew.
            shift=np.asarray([(x,y) for x in (-1,0,1) for y in (-1,0,1) if x or y])*step
            friction=.33*np.linalg.norm(shift,axis=1)
            poses=np.repeat(rotation[None],len(shift),axis=0)
            for _ in range(10):
                z,delta=heights(poses,shift)
                i=np.argmin(z+friction)
                if z[i]+friction[i]>=h: break
                center+=shift[i]
                best,h=delta[i],z[i]
    best[2]+=h
    return rotation,best,h0-h
