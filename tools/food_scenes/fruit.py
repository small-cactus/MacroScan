"""Fruit surfaces and placement on soft foods."""
from math import pi,tau,sin,cos
import numpy as np
from shaders import Surface
from geometry import rings
from shapes import heights

def blueberry_mat():
    s=Surface("blueberry wax","35385b",.48,scatter=.46)
    frost=s.noise(7.2,5,.73)
    pores=s.noise(.33,2.5)
    macro=s.ramp(frost,[(.28,'13121f'),(.43,'282339'),(.48,'30334d'),(.55,'3e4a60'),(.7,'596c86')])
    rub=s.noise(11.,4,.47,stretch=(1.,.31,1.3))
    macro=s.mix(macro,'191524',s.ramp(rub,[(.35,.78),(.436,.28),(.5,0.)]))
    macro=s.mix(macro,'8393a7',s.ramp(pores,[(.555,0.),(.677,.19),(.74,.3)]))
    ring=s.ramp(s.axis('Z',True),[(.905,0),(.943,.66),(.977,1)])
    s.set('Base Color',s.mix(macro,'191425',ring))
    s.set("Roughness",s.ramp(frost,[(.3,.205),(.69,.487)]))
    return s.bump(pores,.051).bump(frost,.067).mat


def blueberry(a):
    # Depressed stem cavity with a five-pointed, slightly irregular calyx.
    p=[(0,-.88),(.09,-.94),(.26,-.93),(.5,-.81),(.72,-.66),(.9,-.43),
       (.98,-.22),(1,.05),(.95,.31),(.83,.56),(.65,.71),(.45,.814),
       (.34,.838),(.27,.846),(.245,.92),(.225,.922),(.209,.827),(.142,.774),(.07,.743),(0,.76)]
    def deform(x,y,z,t):
        f=1+.02*sin(3*t+z)+.009*cos(8*t-z)
        v=cos(5*t)
        f+=.24*v*max(0,z)**4
        z+=.085*v*max(0,z)**5
        return a*f*x,a*f*y*.97,a*z
    return rings([(a*r,a*z) for r,z in p],n=40,
        deform=lambda x,y,z,t: deform(x/a,y/a,z/a,t))


def bramble(radius,seed):
    # Uneven packing of individual drupelets on a hollow, tapered receptacle.
    rng=np.random.default_rng(741+seed)
    n=128
    a=np.arange(n)*tau/n
    z=np.linspace(-.999,.998,104)
    u,v=np.meshgrid(a,z)
    r=(1-v*v)**.37*(.793+.185*v)
    xyz=np.stack([r*np.cos(u),r*np.sin(u),v*1.015],-1)
    delta=np.full(u.shape,100.)
    for row in range(9):
        height=-np.cos(pi*(row+.5)/9)
        b=(1-height**2)**.37*(.793+.185*height)
        cells=max(3,round(tau*b/.357))
        offset=rng.uniform(-.38,.38)+.5*(row%2)
        for k in range(cells):
            t=(k+offset+rng.normal(0,.074))*tau/cells
            c=np.array([b*cos(t),b*sin(t),height+rng.normal(0,.037)])
            diff=xyz-c
            dist=(diff**2).sum(-1)/rng.uniform(.185,.255)**2
            delta=np.minimum(delta,dist)
    grain=np.sqrt(np.clip(1.-delta*.93,0,1))
    rr=r*(.91+.165*grain+.043*np.sin(3*u+v*5)+.022*np.sin(7*u+v*2))
    zz=v*1.052+.095*grain*v+.025*np.cos(u*4-v*7)+.045*np.sin(2*u+4*v)
    # Invert the stem end smoothly so the material has a real, shadowed cavity.
    zz-=np.maximum(v,0)**15*1.04
    pts=np.stack((rr*np.cos(u),rr*np.sin(u),zz),-1).reshape(-1,3)*radius
    pts=np.vstack(([0,0,-1.133*radius],pts,[0,0,.016*radius]))
    tris=[]
    for k in range(n):
        tris.append((0,1+(k+1)%n,k+1))
        j=1+n*(len(z)-1)
        tris.append((j+k,j+(k+1)%n,len(pts)-1))
    for k in range((len(z)-1)*n):
        i=k+1
        j=i+1 if i%n else i-n+1
        tris.append((i,j,j+n,i+n))
    return pts,tris


def bramble_mat():
    red=Surface("ruby","c82131",.442,scatter=.83,coat=.038)
    red.set('Base Color',red.ramp(red.noise(5.7),[(.19,'590919'),(.45,'990b1c'),(.56,'ce151f'),(.78,'fa4830')]))
    red.set('Sheen Weight',.054).set('Sheen Roughness',.47)
    red.bump(red.noise(.23),.092).bump(red.noise(1.09),.105)
    return red.mat


def fruit_cluster(s,bed,kind,center,limit,count,size_range,material,food,*,follow_surface=False,foundation=None):
    r=s.rng
    reference=(bed.z.copy() if foundation is None else foundation) if follow_surface else None
    initial=reference if follow_surface else getattr(bed,'free',bed.z.copy())
    top=float(np.percentile(initial[np.isfinite(initial)],99.5))
    for _ in range(count):
        radius=int(r.integers(*size_range))
        variety=int(r.integers(6))
        base=(kind,variety,radius)
        geo=lambda:bramble(radius,variety) if kind=='raspberry' else blueberry(radius)
        spin=tuple(r.uniform(-pi,pi,3))
        shape=bed.stamp((base,spin),geo,spin)
        where=r.normal(center,14.,2)
        points=r.normal(where,18.,(96,2))
        points[-32:]=r.uniform(-limit,limit,(32,2))
        points=points[np.linalg.norm(points,axis=1)<limit-radius]
        if not len(points): continue
        penalty=.24*np.linalg.norm(points-where,axis=1)+r.exponential(1.,len(points))
        if follow_surface:
            penalty-=.99*heights(bed,points[:,0],points[:,1],reference)
        # A mathematically balanced but improbable vertical pile is not a
        # physical resting state for a handful of fruit. Limit height and
        # let the heavier berries spread to neighboring surface depressions.
        ceiling=top+(2.19 if foundation is not None else 1.74)*radius
        z=bed.drop(shape,points,penalty,embed=.15,balance=True,ceiling=ceiling)
        if z is None:
            z=bed.drop(shape,points,penalty,embed=.15,patch=True,ceiling=ceiling)
        if z is None and s.entries[food]['count']==0:
            z=bed.drop(shape,points,penalty,embed=.15,patch=True)
        if z is None: continue
        s.mesh(kind,shape.mesh,material,z,spin,food,cache=base)
