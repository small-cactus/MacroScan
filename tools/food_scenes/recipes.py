"""Assemblies. All recipe solids use outward-wound closed surfaces."""
from math import pi, tau, sin, cos, sqrt
from salmon import salmon
from geometry import ellipsoid, rings
from shaders import Surface, mottled
import numpy as np


def blueberry_mat():
    s=Surface("blueberry wax","35385b",.48,scatter=.46)
    frost=s.noise(7.2,5,.73)
    pores=s.noise(.33,2.5)
    macro=s.ramp(frost,[(.28,'15111d'),(.43,'1f1c35'),(.48,'323750'),(.55,'535f78'),(.7,'83909f')])
    ring=s.ramp(s.axis('Z',True),[(.92,0),(.956,.7),(.98,1)])
    s.set('Base Color',s.mix(macro,'191425',ring))
    s.set("Roughness",s.ramp(frost,[(.3,.19),(.69,.61)]))
    return s.bump(pores,.043).bump(frost,.093).mat


def blueberry(a):
    # Depressed stem cavity with a five-pointed, slightly irregular calyx.
    p=[(0,-.88),(.09,-.94),(.26,-.93),(.5,-.81),(.72,-.66),(.9,-.43),
       (.98,-.22),(1,.05),(.95,.31),(.83,.56),(.65,.71),(.45,.814),
       (.34,.838),(.27,.846),(.245,.92),(.225,.922),(.209,.827),(.142,.774),(.07,.743),(0,.76)]
    def deform(x,y,z,t):
        f=1+.02*sin(3*t+z)+.009*cos(8*t-z)
        if z>.845:
            v=cos(5*t)
            f+=.26*v
            z+=.084*v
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


def raspberry(s, xyz, radius, food, mat, seed):
    rot=tuple(s.rng.uniform(-pi,pi,3))
    s.mesh("raspberry",lambda:bramble(radius,seed),mat,xyz,rot,food,cache=('raspberry',seed,radius))


def breakfast(s, base, kind):
    r=s.rng
    height=r.uniform(24,36)
    cream=mottled("yogurt",['ddd6c6','f3eee1','fffdf4'],29,1.7,.06,.28,scatter=1.1)
    food=s.ingredient("Greek yogurt",170894,1.038)
    edge=69+(height-18)*11/8 if height<26 else 80+(height-26)*8/13
    def wave(x,y,z,t):
        d=sqrt(x*x+y*y)
        if z==height:
            z+=min(1,d/18)*(.7*cos(d*.41+2*t)+.51*sin(d*.27-3*t)+.31*sin(8*t))
        return x,y,z
    profile=[(0,base+.05),(43,11.05),(57,13.05),(69,18.05)]
    if height>26: profile.append((80,26.05))
    profile.extend([(edge,height+.6),(edge-1,height+.55)])
    profile.extend([(float(rad),height) for rad in np.linspace(edge-2,1,95)])
    s.mesh("yogurt",rings(profile+[(0,height)],144,wave),cream,food=food)
    blue=s.ingredient("Blueberries",171711,.985)
    raspberry_id=s.ingredient("Raspberries",167755,.72)
    berry=blueberry_mat()
    red=Surface("ruby","c82131",.38,scatter=1.97)
    red.set('Base Color',red.ramp(red.noise(4.6),[(.24,'71051b'),(.44,'a60927'),(.56,'c42437'),(.75,'ff7559')]))
    red.bump(red.noise(.23),.057)
    # Gravity contact on the viscous surface. A small submerged fraction displaces cream.
    seats=[]
    angle=r.uniform(-pi,pi)
    for typ in (('red','blue') if r.random()<.7 else ('blue','red')):
        center=(34*cos(angle),34*sin(angle))
        angle+=r.uniform(1.35,3.1)
        for _ in range(int(r.integers(5,10) if typ=='red' else r.integers(14,33))):
            a=int(r.integers(10,13) if typ=='red' else r.integers(6,9))
            for attempt in range(80):
                x,y=r.normal(center,12+attempt*.32,2)
                if x*x+y*y > (edge-a-2)**2: continue
                if all((x-u)**2+(y-v)**2>=(a+b-.05)**2 for u,v,b in seats):
                    # A short settling roll until the berry touches an earlier
                    # berry or reaches the lowest point of this local cluster.
                    for step in range(20):
                        xp,yp=x+.12*(center[0]-x),y+.12*(center[1]-y)
                        if any((xp-u)**2+(yp-v)**2<(a+b)**2 for u,v,b in seats): break
                        x,y=xp,yp
                    seats.append((x,y,a))
                    z=wave(x,y,height,np.arctan2(y,x))[2]+a*r.uniform(.42,.78)
                    if typ=='red':
                        raspberry(s,(x,y,z),a,raspberry_id,red.mat,int(r.integers(8)))
                    else:
                        s.mesh('berry',lambda:blueberry(a),berry,(x,y,z),tuple(r.uniform(-pi,pi,3)),blue,cache=('blueberry',a))
                    break
    nuts=s.ingredient("Granola",171646,.66)
    oat=mottled("toasted oats",['743b15','b8793f','e7be83','ffe5b2'],3,.42,.13,.58)
    nut=mottled("honey oat",['502407','955120','dda554'],2,.63,.19,.46)
    light=mottled("rolled oat",['b68246','e2b776','f7dbac'],3,.21,.08,.55)
    piles=[]
    hip=r.uniform(-pi,pi)
    for _ in range(int(r.integers(1450,3100))):
        a=r.uniform(0,tau); d=r.uniform(9,edge-7)
        if r.random()<.92:
            a=r.normal(hip,.71)
            d=r.normal(edge*.73,15.)
            if d<6 or d>edge-6: continue
        x=d*cos(a);y=d*sin(a)
        if any((x-u)**2+(y-v)**2<(b+2)**2 for u,v,b in seats): continue
        z=wave(x,y,height,a)[2]
        j=int(r.integers(16))
        layer=z+1.
        for u,v,w in piles:
            d2=(x-u)**2+(y-v)**2
            if d2<14: layer=max(layer,w+2.6-.065*d2)
        if layer>z+15: continue
        piles.append((x,y,layer))
        thick=.58 if j<6 else 1.5
        material=light if j<6 else nut if j<10 else oat
        s.mesh('granola',lambda:ellipsoid((2.2+j*.2,1.25+j*.09,thick),14,
            lambda x,y,z,t:(x*(1+.18*sin(4*t)),y*(1+.15*cos(3*t)),z+.26*cos(5*t))),material,
            (x,y,layer),(r.normal(0,.45),r.normal(0,.23),r.uniform(-pi,pi)),nuts,cache=('grain',j))
    return height+9


RECIPES={'berries':(breakfast,['bowl']),'salmon':(salmon,['plate','bowl'])}

from assemblies import assembly, RECIPES as CLUSTERS
for recipe in CLUSTERS:
    RECIPES[recipe]=(assembly(recipe),['plate','board'] if recipe in ('snack','caprese') else ['plate'])
