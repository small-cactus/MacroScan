"""Assemblies. All recipe solids use outward-wound closed surfaces."""
from math import pi, tau, sin, cos, sqrt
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


def raspberry(s, xyz, radius, food, mat, seed):
    # Drupelets share one edible core. Volume is that of a single continuous,
    # corrugated surface, rather than the sum of overlapping spheres.
    ring_count=9
    phase=seed*.73
    def warp(x,y,z,t):
        h=(z/radius+.98)/2.08
        u=(h-.5)*pi
        bands=h*ring_count
        row=round(bands)
        number=max(4,round(14*cos((row/ring_count-.5)*pi*.9)))
        dx=((t*number/tau+phase+.5*(row%2))+.5)%1-.5
        dy=bands-row
        profile=max(0,1-3.74*(dx*dx+dy*dy))**.55
        radial=.79+.20*profile+.059*sin(3*t+2*u)
        radial*=1+.11*sin(u)
        return x*radial,y*radial,z
    profile=[(0,-radius*.98)]
    for i in range(1,106):
        q=i/106
        profile.append((radius*sin(q*pi)**.49,radius*(q*2.08-.98)))
    profile.append((0,1.10*radius))
    s.mesh("raspberry",lambda:rings(profile,132,warp),mat,xyz,(seed*.34,seed*.24,seed),food,
        cache=('raspberry',seed,radius))


def breakfast(s, base, kind):
    r=s.rng
    height=r.uniform(36,51)
    cream=mottled("yogurt",['ddd6c6','f3eee1','fffdf4'],29,1.7,.06,.28,scatter=1.1)
    food=s.ingredient("Greek yogurt",170894,1.038)
    edge=88+(height-39)*.375 if height>=39 else 80+(height-26)*8/13
    def wave(x,y,z,t):
        d=sqrt(x*x+y*y)
        if z==height:
            z+=min(1,d/18)*(.7*cos(d*.41+2*t)+.51*sin(d*.27-3*t)+.31*sin(8*t))
        return x,y,z
    profile=[(0,base),(43,11),(57,13),(69,18),(80,26)]
    if height>39: profile.append((88,39))
    profile.extend([(edge,height+.6),(edge-1,height+.55)])
    profile.extend([(float(rad),height) for rad in np.linspace(edge-2,1,95)])
    s.mesh("yogurt",rings(profile+[(0,height)],144,wave),cream,food=food)
    blue=s.ingredient("Blueberries",171711,.985)
    raspberry_id=s.ingredient("Raspberries",167755,.72)
    berry=blueberry_mat()
    red=Surface("ruby","c82131",.36,scatter=1.7)
    red.set('Base Color',red.ramp(red.noise(4.6),[(.24,'71051b'),(.44,'b40e29'),(.56,'dc2339'),(.75,'ff674a')]))
    red.bump(red.noise(.23),.057)
    # Gravity contact on the viscous surface. A small submerged fraction displaces cream.
    seats=[]
    angle=r.uniform(-pi,pi)
    for typ in ('red','blue'):
        center=(34*cos(angle),34*sin(angle))
        angle+=r.uniform(1.9,3.7)
        for _ in range(int(r.integers(5,10) if typ=='red' else r.integers(14,33))):
            a=int(r.integers(10,13) if typ=='red' else r.integers(6,9))
            for attempt in range(80):
                x,y=r.normal(center,12+attempt*.32,2)
                if x*x+y*y > (edge-a-2)**2: continue
                if all((x-u)**2+(y-v)**2>=(a+b+.2)**2 for u,v,b in seats):
                    seats.append((x,y,a))
                    z=wave(x,y,height,np.arctan2(y,x))[2]+a*.72
                    if typ=='red':
                        raspberry(s,(x,y,z),a,raspberry_id,red.mat,int(r.integers(8)))
                    else:
                        s.mesh('berry',lambda:blueberry(a),berry,(x,y,z),tuple(r.uniform(-pi,pi,3)),blue,cache=('blueberry',a))
                    break
    nuts=s.ingredient("Granola",171646,.66)
    oat=mottled("toasted oats",['743b15','b8793f','e7be83','ffe5b2'],3,.42,.13,.58)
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
        j=int(r.integers(8))
        layer=z+1.
        for u,v,w in piles:
            d2=(x-u)**2+(y-v)**2
            if d2<14: layer=max(layer,w+2.6-.065*d2)
        if layer>z+15: continue
        piles.append((x,y,layer))
        s.mesh('granola',lambda:ellipsoid((3+j*.27,1.7+j*.11,1+j*.1),14,
            lambda x,y,z,t:(x*(1+.18*sin(4*t)),y*(1+.15*cos(3*t)),z+.26*cos(5*t))),oat,
            (x,y,layer),(r.normal(0,.45),r.normal(0,.23),r.uniform(-pi,pi)),nuts,cache=('grain',j))
    return height+12


RECIPES={'berries':(breakfast,['bowl'])}
