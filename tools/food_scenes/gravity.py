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
                     arr(np.float32,2),integer,ctypes.c_double,arr(np.float64,1),ctypes.c_void_p]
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


def raster(geometry,rotation,step):
    """Get exact upper and lower envelopes at grid centers. This is for
    the contact solver only. It never replaces a hollow solid in exports.
    """
    from contact import Stamp
    v,f,_=geometry
    rotation=np.asarray(rotation,float)
    if (rotation.shape!=(3,3) or not np.isfinite(rotation).all() or
            step<=0 or not np.isfinite(step)):
        raise ValueError('Invalid contact transform')
    radius=np.max(abs(v@rotation[:2].T))
    mid=int(np.ceil(radius/step))+1
    if mid>1536:
        raise ValueError('Contact footprint too large')
    n=2*mid+1
    base=np.zeros((n,n),'f')
    # Seen from above, the top is the lowest surface after reflecting z
    # and reversing triangle winding. Do not fill empty columns.
    bounds=np.full((2,n,n),-np.inf)
    basis=np.zeros((1,3,4))
    basis[0,:,:3]=rotation
    result=np.zeros(1)
    for index,faces in enumerate((f,np.ascontiguousarray(f[:,::-1]))):
        if index: basis[0,2]*=-1
        ok=kernel()(v,len(v),faces,len(faces),basis,1,base,n,step,result,bounds[index].ctypes.data)
        if ok or not np.isfinite(result[0]):
            raise ValueError('No measurable contact on this grid')
    j,i=np.where(np.all(np.isfinite(bounds),axis=0))
    if not len(i): raise ValueError('No solid column on this grid')
    return Stamp(i-mid,j-mid,-bounds[0,j,i],bounds[1,j,i],rotation,(v,f))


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
        if kernel()(v,len(v),f,len(f),m,len(m),surface,len(surface),step,out,None):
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

def repose(bed,initial,points,loss,embed,tries=10):
    """Seat a piece at a local minimum with support around its load center.
    Compare other landing sites if the first resting place would let it tip.
    """
    from contact import footprint
    from mathutils import Matrix,Euler
    body=solid(initial.mesh)
    pose=np.asarray(Euler(initial.rotation).to_matrix())
    center=(pose@body[2])[:2]
    phi=np.arange(32)*np.pi/16
    axes=np.array([np.cos(phi),np.sin(phi)])
    points,loss=np.asarray(points),np.asarray(loss)
    choices=[]
    for _ in range(tries):
        start=bed.drop(initial,points,loss,patch=True,stable_center=center,commit=False)
        if start is None: break
        rotation,pos,drop=settle(body,pose,start[:2],bed.z,bed.step)
        euler=tuple(Matrix(rotation).to_euler())
        final=footprint(initial.mesh,euler,bed.step)
        raw=bed.drop(final,pos[:2],commit=False)
        far=np.linalg.norm(points-start[:2],axis=1)>6.
        points,loss=points[far],loss[far]
        if raw is not None:
            x,y=np.rint(pos[:2]/bed.step).astype(int)+bed.mid
            diff=raw[2]+final.bottom-bed.z[final.y+y,final.x+x]
            supported=diff<=.28+embed*.75
            offsets=np.column_stack((final.x[supported],final.y[supported]))*bed.step
            com=rotation@body[2]
            margin=float((((offsets-com[:2])@axes).max(axis=0)).min())
            area=len(offsets)*bed.step**2
            score=raw[2]+com[2]+max(0.,.3-margin)*11.+max(0.,.72-area)*4.
            choices.append((score,final,euler,pos,dict(drop_mm=drop,
                slip_mm=float(np.linalg.norm(pos[:2]-start[:2])),support_mm2=area,margin_mm=margin)))
            if margin>=.30 and area>=.72: break
        if not len(points): break
    if not choices: raise ValueError('No landing on the support surface')
    # Prefer a stable contact to a lower perch, even when the drop
    # was large enough to compensate a penalty in the weighted objective.
    _,final,euler,pos,record=min(choices,key=lambda row:
        (max(0.,.04-row[-1]['margin_mm']),row[0]))
    record['trials']=len(choices)
    location=bed.drop(final,pos[:2],embed=embed)
    return location,euler,record


def place(bed,body,rotation,points,penalty,*,patch=True):
    """Select a stable landing with independent checks on load margin and contact area.

    Compact pieces may tumble. Long pieces roll about their local X axis.
    This call commits the selected top envelope to the common bed.
    """
    from mathutils import Euler,Matrix
    initial=raster(body,rotation,bed.step)
    phi=np.arange(32)*np.pi/16
    directions=np.array([np.cos(phi),np.sin(phi)])
    center=(rotation@body[2])[:2]
    possible=[]
    for attempt in range(15 if patch else 21):
        if len(points)==0: break
        if patch and attempt and attempt%3==0:
            # Crumbles can turn onto a different facet before coming to
            # rest. Moving sideways alone won't fix a pointed bottom.
            rotation=np.asarray(Euler((1.147,-.391,.774)).to_matrix())@rotation
            initial=raster(body,rotation,bed.step)
            center=(rotation@body[2])[:2]
        elif not patch and attempt in (9,15):
            # Let a precarious tube roll about its own long axis. Try
            # a different set of contacts before accepting an overhang.
            rotation=rotation@np.asarray(Euler((1.18,.059,-.194)).to_matrix())
            initial=raster(body,rotation,bed.step)
            center=(rotation@body[2])[:2]
        site=bed.drop(initial,points,penalty,stable_center=center,patch=patch,commit=False)
        if site is None: break
        other=np.linalg.norm(points-site[:2],axis=1)>5.
        points,penalty=points[other],penalty[other]
        basis,at,drop=settle(body,rotation,site[:2],bed.z,bed.step)
        euler=tuple(Matrix(basis).to_euler())
        basis=np.asarray(Euler(euler).to_matrix())
        placed=raster(body,basis,bed.step)
        pos=bed.drop(placed,[at[:2]],commit=False)
        if pos is None: continue
        i,j=np.rint(at[:2]/bed.step).astype(int)+bed.mid
        h=pos[2]+placed.bottom-bed.z[j+placed.y,i+placed.x]
        foot=h<.392
        d=np.stack((placed.x[foot],placed.y[foot]),1)*bed.step-(basis@body[2])[:2]
        # Don't rely on an isolated point at a flute or at the grazing
        # edge of another piece. Such a hit can vanish under resampling.
        projections=d@directions
        margin=float(projections.max(axis=0).min())
        support=min(len(d),3)
        robust=float(np.partition(projections,-support,axis=0)[-support].min())
        area=foot.sum()*bed.step**2
        possible.append((robust,margin,area,placed,euler,pos,drop))
        if robust>=.16 and margin>=.51 and area>=1.54: break
    if not possible: raise ValueError('No landing on this dish')
    robust,margin,area,placed,euler,pos,drop=max(possible,key=lambda x:
        (min(0.,x[1]),min(.15,x[0]),min(.52,x[1]),x[2]))
    pos=bed.drop(placed,[pos[:2]],embed=.028)
    return pos,euler,dict(drop_mm=drop,bearing_mm=margin,redundant_mm=robust,
                          contact_mm2=area,trials=len(possible))
