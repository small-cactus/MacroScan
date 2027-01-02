"""Implicit solid unions and watertight isosurfaces, in millimetres.

A shared six-tetrahedron split keeps the triangulation on voxel faces the
same from both sides. Edge crossings are welded by integer grid endpoints.
No runtime mesher or renderer-specific boolean operation is needed.
"""
from itertools import permutations
import numpy as np


def cases():
    template=np.array([[0,0,0],[1,0,0],[1,1,0],[1,1,1]],float)
    lut=np.full((16,2,3,2),-1,dtype=np.int32)
    for case in range(1,15):
        inside=[i for i in range(4) if case>>i & 1]
        outside=[i for i in range(4) if i not in inside]
        if len(inside)==2:
            a,b=inside
            c,d=outside
            faces=[[(a,c),(a,d),(b,d)],[(b,d),(b,c),(a,c)]]
        else:
            faces=[[(i,j) for i in inside for j in outside]]
        direction=template[outside].mean(0)-template[inside].mean(0)
        for j,face in enumerate(faces):
            a,b,c=template[face].mean(1)
            if np.cross(b-a,c-a)@direction<0: face.reverse()
            lut[case,j]=face
    return lut


LOOKUP=cases()


def triangulate(field,origin,step):
    """Negative samples are solid. Axes correspond to X, Y, Z in that order."""
    if field.ndim!=3 or not np.isfinite(field).all() or step<=0:
        raise ValueError('Invalid scalar field')
    flags=(field<0)
    if any(np.take(flags,[0,-1],axis=i).any() for i in range(3)):
        raise ValueError("Implicit surface exceeds field")
    sx,sy,sz=field.shape
    active=np.zeros((sx-1,sy-1,sz-1),dtype=bool)
    first=flags[:-1,:-1,:-1]
    for i in range(1,8):
        x,y,z=i&1,(i>>1)&1,(i>>2)&1
        active|=first!=flags[x:x+sx-1,y:y+sy-1,z:z+sz-1]
    if not active.any(): raise ValueError("Empty implicit solid")
    starts=np.ravel_multi_index(np.nonzero(active),field.shape)
    values=field.ravel()
    dims=[sy*sz,sz,1]
    pairs=[]
    for a,b,c in permutations(range(3)):
        indices=starts[:,None]+np.cumsum([0,dims[a],dims[b],dims[c]])
        code=(values[indices]<0)@np.array([1,2,4,8])
        reverse=(a-b)*(b-c)*(a-c)>0
        for j in range(2):
            used=LOOKUP[code,j,0,0]>=0
            ii=indices[used]
            edges=LOOKUP[code[used],j]
            ends=ii[np.arange(len(ii))[:,None,None],edges]
            if reverse: ends=ends[:,::-1]
            # Edge runs from interior to exterior in all cases.
            pairs.append(ends[:,:,0]*field.size+ends[:,:,1])
    packed,indices=np.unique(np.vstack(pairs),return_inverse=True)
    faces=indices.reshape(-1,3).astype(np.int32)
    i,j=np.divmod(packed,field.size)
    p,q=[np.stack(np.unravel_index(idx,field.shape),1) for idx in (i,j)]
    t=np.clip(values[i]/(values[i]-values[j]),.004,.996)
    points=(p+(q-p)*t[:,None])*step+np.asarray(origin)
    return points,faces


class Solid:
    def __init__(self,bounds,spacing):
        self.lo=np.array(bounds[0],dtype=float)
        self.step=spacing
        self.coords=[np.arange(a,b+spacing,spacing,dtype='f') for a,b in zip(*bounds)]
        self.value=np.full([len(c) for c in self.coords],50.,'f')

    def add(self,a,b,r0,r1,blend=0.):
        """Local smooth union of two balls joined by a tapered branch."""
        a,b=np.asarray(a),np.asarray(b)
        reach=max(r0,r1)+blend+2*self.step
        lo=np.maximum(0,np.floor((np.minimum(a,b)-reach-self.lo)/self.step).astype(int))
        hi=np.ceil((np.maximum(a,b)+reach-self.lo)/self.step).astype(int)+1
        sl=tuple(slice(i,j) for i,j in zip(lo,hi))
        x,y,z=np.ix_(*(v[key] for v,key in zip(self.coords,sl)))
        d=b-a
        vx,vy,vz=x-a[0],y-a[1],z-a[2]
        if d@d:
            q=np.clip((d[0]*vx+d[1]*vy+d[2]*vz)/(d@d),0.,1.)
            here=np.sqrt((vx-q*d[0])**2+(vy-q*d[1])**2+(vz-q*d[2])**2)-r0-q*(r1-r0)
        else:
            here=np.sqrt(vx*vx+vy*vy+vz*vz)-r0
        other=self.value[sl]
        out=np.minimum(here,other)
        if blend>0:
            h=np.maximum(blend-np.abs(here-other),0.)/blend
            out-=h*h*blend*.25
        self.value[sl]=out

    def extract(self):
        return triangulate(self.value,self.lo,self.step)


def value_noise(points,scale,rng):
    """Stationary smooth value noise at arbitrary xyz samples."""
    q=points/scale
    q=q-q.min(axis=0)+rng.uniform(0.,1.,3)
    i=np.floor(q).astype(np.int32)
    w=q-i
    w=w*w*(3.-2*w)
    field=rng.standard_normal(i.max(0)+2,dtype=np.float32)
    x,y,z=i.T
    u,v,t=w.T
    a=(field[x,y,z]*(1.-u)+field[x+1,y,z]*u)*(1.-v)+(field[x,y+1,z]*(1.-u)+field[x+1,y+1,z]*u)*v
    b=(field[x,y,z+1]*(1.-u)+field[x+1,y,z+1]*u)*(1.-v)+(field[x,y+1,z+1]*(1.-u)+field[x+1,y+1,z+1]*u)*v
    return a*(1.-t)+b*t
