"""Vertical deposition of small, irregular food solids onto a nonplanar meal.

Cast both sides of the triangles onto the same sub-mm lattice. A particle can
touch earlier ones and bridge a gap without having to approximate it as a ball.
This is a quasi-static support model. It has no sliding or fluid dynamics.
"""
from dataclasses import dataclass
import numpy as np
import bpy  # Registers the bundled mathutils extension when run outside Blender.
from mathutils import Euler, Vector
from mathutils.bvhtree import BVHTree


@dataclass
class Stamp:
    x: np.ndarray
    y: np.ndarray
    bottom: np.ndarray
    top: np.ndarray
    rotation: tuple
    mesh: tuple


def footprint(geo, rotation, step):
    points,faces=geo
    v=np.asarray(points)@np.asarray(Euler(rotation).to_matrix()).T
    tree=BVHTree.FromPolygons(v,faces)
    x0,y0=np.ceil(v[:,:2].min(axis=0)/step).astype(int)
    x1,y1=np.floor(v[:,:2].max(axis=0)/step).astype(int)
    z0,z1=v[:,2].min()-2,v[:,2].max()+2
    down,up=Vector((0,0,-1)),Vector((0,0,1))
    samples=[]
    for i in range(x0,x1+1):
        x=i*step
        for j in range(y0,y1+1):
            y=j*step
            a=tree.ray_cast(Vector((x,y,z1)),down)[0]
            if a is None: continue
            b=tree.ray_cast(Vector((x,y,z0)),up)[0]
            if b is not None: samples.append((i,j,b.z,a.z))
    if not samples: raise ValueError('Contact raster too coarse for this ingredient')
    i,j,lo,hi=np.transpose(samples)
    return Stamp(i.astype(int),j.astype(int),lo,hi,rotation,geo)


class Bed:
    def __init__(self,radius,step=.4):
        self.step=step
        self.mid=int(np.ceil(radius/step))
        self.z=np.full((self.mid*2+1,self.mid*2+1),-np.inf,dtype='f')
        self.coords=(np.arange(self.mid*2+1)-self.mid)*step
        self._cache={}

    def stamp(self,key,geo,rotation):
        if key not in self._cache:
            self._cache[key]=footprint(geo() if callable(geo) else geo,rotation,self.step)
        return self._cache[key]

    def cast(self,geo,rotation=(0,0,0),xyz=(0,0,0)):
        """Add one stationary support surface. Coordinates in mm."""
        v,f=geo
        transformed=np.asarray(v)@np.asarray(Euler(rotation).to_matrix()).T+np.asarray(xyz)
        tree=BVHTree.FromPolygons(transformed,f)
        down=Vector((0,0,-1))
        ceiling=transformed[:,2].max()+1
        x0,y0=transformed[:,:2].min(axis=0)
        x1,y1=transformed[:,:2].max(axis=0)
        for i in np.flatnonzero((self.coords>=x0)&(self.coords<=x1)):
            x=self.coords[i]
            for j in np.flatnonzero((self.coords>=y0)&(self.coords<=y1)):
                y=self.coords[j]
                # Test directly above this pixel at [row y, column x].
                p=tree.ray_cast(Vector((x,y,ceiling)),down)[0]
                if p is not None: self.z[j,i]=max(p.z,self.z[j,i])

    def support(self,y,x,stamp):
        return self.z[y,x]

    def land(self,y,x,stamp,height):
        self.z[y,x]=np.maximum(self.z[y,x],stamp.top+height)

    def drop(self,stamp,candidates,penalty=None,*,embed=0.,balance=False,stable_center=None,patch=False,ceiling=None,commit=True):
        """Choose a low stable position from candidate x,y offsets."""
        points=np.rint(np.atleast_2d(candidates)/self.step).astype(int)+self.mid
        x=points[:,0:1]+stamp.x
        y=points[:,1:2]+stamp.y
        inside=(x>=0)&(y>=0)&(x<self.z.shape[1])&(y<self.z.shape[0])
        support=self.support(y.clip(0,self.mid*2),x.clip(0,self.mid*2),stamp)
        z=(support-stamp.bottom).max(axis=1)
        valid=inside.all(1)&np.isfinite(support).all(1)
        if ceiling is not None: valid&=z<=ceiling
        if balance:
            # Reject off-centre, single-point contacts that would let a round
            # piece roll away. Require support on both sides along several
            # axes, up to a small tolerance for soft or irregular material.
            touching=support-stamp.bottom>=z[:,None]-.34
            for ax,ay in ((1,0),(0,1),(.707,.707),(.707,-.707)):
                axis=stamp.x*ax+stamp.y*ay
                slack=.115*np.ptp(axis)
                valid&=np.any(touching[:,axis<=slack],axis=1)
                valid&=np.any(touching[:,axis>=-slack],axis=1)
        if not valid.any(): return None
        cost=np.where(valid,z,0.)+(0 if penalty is None else penalty)
        if patch:
            # An almost vertical grazing contact can be the first hit while
            # lowering the part. Favor a patch in the lower third of the
            # solid that can actually take the load, even in a tight pile.
            low=stamp.bottom.min()
            foot=stamp.bottom<low+.33*(stamp.top.max()-low)
            gaps=np.where(valid,z,0.)[:,None]-(support[:,foot]-stamp.bottom[foot])
            gaps[~valid]=0.
            area=(gaps<.47).sum(axis=1)*self.step**2
            cost+=np.maximum(0.,gaps.min(axis=1)-.23)*19.+37.5*np.maximum(0.,.64-area)
        if stable_center is not None:
            # Penalize the minimum tilt needed to contact the bed on each
            # side of the projected center of mass. For irregular shapes a
            # strict cutoff can leave no feasible sampled orientation.
            x0,y0=stable_center
            gap=np.where(valid,z,0.)[:,None]+stamp.bottom-support
            miss=np.zeros(len(points))
            for ax,ay in ((1,0),(0,1),(.707,.707),(-.707,.707)):
                side=(stamp.x*self.step-x0)*ax+(stamp.y*self.step-y0)*ay
                for sign in (1.,-1.):
                    test=sign*side>=-.92
                    if np.any(test):
                        miss=np.maximum(miss,gap[:,test].min(axis=1))
            cost+=2.7*np.maximum(0.,miss-.49)
        k=np.argmin(np.where(valid,cost,np.inf))
        height=z[k]-embed
        if commit: self.land(y[k],x[k],stamp,height)
        return self.coords[points[k,0]],self.coords[points[k,1]],height
