"""Millimetre-scale fittings and closed sweeps for incidental objects."""
from math import pi
import numpy as np

from geometry import rings
from shaders import Surface


def sweep(points,radii,n=16):
    """Round or oval sections in parallel transported planes. Closed caps."""
    p=np.asarray(points,float)
    t=np.diff(p,axis=0)
    norm=np.linalg.norm(t,axis=1,keepdims=True)
    if len(t)<1 or np.any(norm<1.e-8): raise ValueError('Invalid centerline')
    t/=norm
    d=np.vstack((t[:1],t[1:]+t[:-1],t[-1:]))
    norm=np.linalg.norm(d,axis=1,keepdims=True)
    if np.any(norm<1.e-8): raise ValueError('Reversed tangent')
    d/=norm
    a=np.eye(3)[abs(d[0]).argmin()]
    a-=a.dot(d[0])*d[0]
    a/=np.linalg.norm(a)
    normals=[a]
    for u,v in zip(d,d[1:]):
        # The minimal rotation from u to v is a pair of reflections.
        a=a-a.dot(v)*(u+v)/(1.+u.dot(v))
        normals.append(a)
    b=np.cross(d,np.asarray(normals))
    r=np.asarray(radii,float)
    if r.ndim==1: r=r[:,None]
    r=np.broadcast_to(r,(len(p),2))
    phi=(np.arange(n)*2.*pi/n)[:,None]
    v=p[:,None]+np.cos(phi)*(r[:,0,None]*normals)[:,None]+np.sin(phi)*(r[:,1,None]*b)[:,None]
    f=[(k+i,k+(i+1)%n,k+(i+1)%n+n,k+i+n) for k in range(0,(len(p)-1)*n,n) for i in range(n)]
    f.extend([tuple(reversed(range(n))),tuple(range((len(p)-1)*n,len(p)*n))])
    return v.reshape((-1,3)),f


def cubic(a,b,c,d,count=27):
    t=np.linspace(0.,1.,count)[:,None]
    return (1-t)**3*a+3.*t*(1-t)**2*b+3.*(1-t)*t**2*c+t**3*d


def finish(r):
    steel=Surface('satin stainless','c1bfbc',.26,metal=.97,coat=.046)
    lines=steel.noise(.551,3,.13,stretch=(28.,22.,1.))
    touches=steel.noise(46.,5,.39)
    steel.set('Roughness',steel.ramp(steel.mix(lines,touches,.4),[(.2,.15),(.6,.275),(.763,.48)]))
    steel.bump(lines,.008,.11)
    shell=Surface('enamel casing',r.choice(['eeeadd','27282c','b2c2bf','883831','f4f4ef','525a50']),.246,coat=.32)
    shell.bump(shell.noise(.84,2),.012,.148)
    rubber=Surface('black rubber','1f2022',.56)
    rubber.bump(rubber.noise(.57,3),.013)
    trim=Surface('molded trim',r.choice(['e5e2de','303034','13151a']),.32,coat=.12)
    trim.set('Roughness',trim.ramp(trim.noise(11.),[(.27,.25),(.712,.42)]))
    return steel.mat,shell.mat,rubber.mat,trim.mat


class Fixture:
    """Construct in a common local frame on a support plane."""
    def __init__(self,s,slot,prefix,height=0.):
        self.height=height
        self.s,self.slot,self.prefix=s,slot,prefix+' '

    def pose(self,rx,ry,rz):
        return rx,ry,self.slot.angle+rz

    def block(self,name,size,xyz,mat,bevel=0,rx=0.,ry=0.,rz=0.):
        return self.s.block(self.prefix+name,size,self.slot.point(*xyz[:2],xyz[2]+self.height),mat,bevel,self.pose(rx,ry,rz))

    def mesh(self,name,geo,mat,xyz=(0.,0.,0.),rx=0.,ry=0.,rz=0.,smooth=True):
        return self.s.mesh(self.prefix+name,geo,mat,self.slot.point(*xyz[:2],xyz[2]+self.height),
                           self.pose(rx,ry,rz),smooth=smooth)

    def lathe(self,name,section,mat,xyz=(0.,0.,0.),n=84,**kw):
        return self.mesh(name,rings(section,n),mat,xyz,**kw)

    def disc(self,name,r,h,mat,xyz,fillet=1.,n=42,**kw):
        a=min(h*.419,r*.39,fillet)
        return self.lathe(name,[(0,0),(r-a,0),(r-.29*a,.29*a),(r,a),
                                (r,h-a),(r-.29*a,h-.29*a),(r-a,h),(0,h)],mat,xyz,n,**kw)

    def tube(self,name,points,radii,mat,n=16):
        return self.mesh(name,sweep(points,radii,n),mat)
