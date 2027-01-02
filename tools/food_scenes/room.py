from math import pi, sin, cos

import numpy as np

from geometry import rings, ellipsoid
from shaders import Surface, mottled
from tableware import wood, pottery, stone as slab


def environment(seed):
    # Independent from recipe draws so a new lighting option cannot silently
    # change the serving. Shorter source distances and sizes give harder shadows.
    rng=np.random.default_rng([seed,671])
    mood=str(rng.choice(['pendant','evening','window','sunlit'],p=[.19,.17,.48,.16]))
    back=str(rng.choice(['slab','subway','square']))
    return mood,back,rng


def kitchen(s,seed):
    mood,back,env=environment(seed)
    r=s.rng
    s.furnishings=np.random.default_rng([seed,680])
    timber=wood(r.random()<.5,s.furnishings)
    stone=slab(r.choice([['afb0a8','e4e2dd','fffefa'],['302f2e','474545','706d69']]),s.furnishings)
    top=[timber,stone][r.integers(2)]
    wall=Surface('paint',r.choice(['e4ddd1','c6bba9','adb7b1','dee1e4']),.83).mat
    satin=Surface('brushed steel','adaaab',.24,metal=.96).mat
    white=mottled('stoneware',['aea895','e0ddd4','faf7f0'],6,.55,.018,.2,coat=.24)
    door=Surface("cabinet",r.choice(['1e3435','d3d6cc','bbb2a3','435058']),.43).mat
    s.block("counter",(2400,1050,43),(0,-52,-21.5),top,4)
    s.block("wall",(3500,45,3400),(0,513,430),wall)
    s.block("floor",(5400,4800,50),(0,0,-925),timber)
    s.block("ceiling",(6600,5400,60),(0,0,1800),wall)
    for x in range(-1650,1651,300):
        s.block('cabinet',(297,340,780),(x,315,992),door,2)
        s.block('pull',(94,23,9),(x,131,643),satin,3)
        s.block('drawer',(297,600,830),(x,162,-460),door,3)
    grout=Surface('grout','b8b5ac',.88).mat
    tile=Surface('tile',r.choice(['e8e8e2','ced2ca','697575']),.19,coat=.24).mat
    s.block('backsplash',(3400,16,625),(0,480,307),grout)
    if back=='slab':
        s.block('slab',(3400,10,625),(0,468,307),stone,1)
    else:
        pitch=184 if back=='subway' else 92
        for row in range(7):
            for i in range(-1700,1700,pitch):
                shift=row%2*92 if back=='subway' else 0
                s.block('tile',(pitch-3,10,89),(i+shift,468,46+row*92),tile,1.8)
    for i in range(6):
        s.block("side wall",(30,850,2600),(1530,-1300+i*820,400),wall)
    # Cup, coffee, ceramic handle and flared foot. Lathe profiles share a support plane.
    side=r.choice([-1,1])
    x,y=side*r.uniform(164,235),r.uniform(145,255)
    if env.random()<.35:
        x=side*env.uniform(336,441)
    mug=Surface('mug glaze',r.choice(['53534f','a65b3b','d6d1c7','1f4a4a']),.22,coat=.2).mat
    s.mesh("mug",rings([(0,0),(31,0),(33,1),(35,4),(39,76),(39,94),(38,95),(36,95),
          (35,94),(34,80),(32,15),(29,9),(0,9)]),mug,(x,y,0))
    s.mesh("coffee",rings([(0,10),(31,11),(34,78),(33,77),(0,77)]),
           Surface('roast','281308',.14,coat=.22).mat,(x,y,0))
    # A swept oval ring for the handle.
    verts=[]; faces=[]
    for i in range(64):
        t=i*pi/32
        for j in range(12):
            u=j*pi/6
            verts.append((side*(41+(20+5*cos(u))*cos(t)),6*sin(u),53+(28+5*cos(u))*sin(t)))
            k=i*12+j; h=i*12+(j+1)%12
            faces.append((k,h,(h+12)%768,(k+12)%768))
    s.mesh("handle",(verts,faces),mug,(x,y,0))
    # A second dish and whole fruit are distractors, excluded from the target.
    x,y=-side*r.uniform(210,335),r.uniform(180,290)
    if env.random()<.4: x=-side*env.uniform(407,492)
    s.mesh("side plate",rings([(0,0),(50,0),(87,11),(90,14),(88,16),(58,7),(0,6)]),white,(x,y,0))
    orange=mottled("peel",['bb4d0a','f7820a','ffb73b'],18,1.2,.26,.37,coat=.05)
    for i in range(r.integers(1,3)):
        s.mesh('orange',ellipsoid((35,35,33),40),orange,(x-36+i*73,y,40))
    # Glass and metal props add physically reflected edges even out of frame.
    for i in range(r.integers(2,5)):
        pos=(side*(340+i*85),360,0)
        radius=r.uniform(25,39); height=r.uniform(122,222)
        s.mesh("canister",rings([(0,0),(radius-3,0),(radius,4),(radius,height),(radius-2,height+2),(0,height+2)]),white,pos)
        s.mesh("lid",rings([(0,0),(radius,0),(radius,13),(radius-1,14),(0,14)]),timber,(pos[0],360,height+2))
    # Stitched textile beneath a stainless spoon.
    if r.random()<.78:
        a=r.uniform(-.28,.24)
        x=-side*r.uniform(204,236); y=r.uniform(-68,32)
        cloth=mottled("cotton",r.choice([['334853','536779'],['9e8f7f','efe5cc'],['684334','a56e52']]),19,.61,.32,.83)
        for z in (1,3,5):
            s.block("napkin",(109,246,2.1),(x+z*.55,y,z),cloth,1,(0,0,a))
        s.block("spoon handle",(13,144,3),(x+29*sin(a),y-29*cos(a),9),satin,1.4,(.017,0,a))
        s.mesh("spoon",rings([(0,0),(14,3),(19,7),(20,9),(20,10),(18,8),(14,5),(0,1.5)],
            deform=lambda x,y,z,t:(x,1.42*y,z)),satin,(x-62*sin(a),y+62*cos(a),6),(0,0,a))
    window=int(r.choice([-1,1]))
    power=r.uniform(85,190)
    pos=(window*r.uniform(510,970),r.uniform(-420,415),r.uniform(460,1200))
    area=(r.uniform(420,1050),r.uniform(495,1150))
    fill=r.uniform(1.5,7.)
    tint=(1.,.961,.913)
    if mood=='sunlit':
        area=(100.,132.)
        power*=.68
        fill*=1.85
        tint=(1.,.877,.705)
    elif mood=='pendant':
        pos=(env.uniform(-340,340),env.uniform(-375,65),env.uniform(666,994))
        area=(176.,176.)
        tint=(1.,.805,.624)
        power*=.29
        fill*=.76
    elif mood=='evening':
        pos=(env.uniform(-201,201),110.,532.)
        area=(715.,39.)
        power*=.037
        fill*=.14
        tint=(1.,.73,.48)
    key=dict(xyz=pos,at=(0,0,0),width=area[0],height=area[1],watts=power,rgb=tint)
    bounce=dict(xyz=(-window*470,140,660),at=(0,0,30),width=400,height=510,watts=fill,
                rgb=(.73,.85,1.) if mood!='window' else (1.,.76,.54))
    s.light(**key)
    s.light(**bounce)
    return dict(surface=top.name,backsplash=back,illuminant=mood,key=key,fill=bounce)


def vessel(s, kind, recipe):
    r=s.rng
    glaze=r.choice([['b8b3a9','e2dfd7','f8f6f1'],['171b20','2f3538','47504e'],
                    ['668784','758f90','809998'],['ad7f58','ceaa88','ead5bc']])
    ceramic=pottery(glaze,kind,s.furnishings)
    if kind=='board':
        mat=wood(r.random()<.4,s.furnishings)
        a=float(r.uniform(-.16,.16))
        s.block('end grain cutting board',(334,233,24),(0,0,12),mat,8,(0,0,a))
        for sign in (-1,1):
            for x,y,w,d in [(sign*160,0,10,219),(0,sign*109,314,10)]:
                s.block('board rim',(w,d,14),(x*cos(a)-y*sin(a),x*sin(a)+y*cos(a),27),
                        mat,3,(0,0,a))
        return 24.
    if kind=='plate':
        profile=[(0,4),(65,4),(66,0),(70,0),(71,3),(96,6),(116,10),(134,16),
                 (136,18),(135.5,20),(134,21),(126,19),(109,13),(93,10),(85,9),(0,9)]
        h=9.
    else:
        profile=[(0,5),(46,5),(47,0),(52,0),(54,4),(63,8),(75,14),(84,23),(93,38),
                 (99,54),(102,68),(102,70),(101,71.5),(99,72),(97,71),(96,69),
                 (94,55),(88,39),(80,26),(69,18),(57,13),(43,11),(0,11)]
        s.bowl_scale=s.furnishings.uniform(.78,.94) if recipe=='berries' else 1.
        profile=[(r0*s.bowl_scale,z) for r0,z in profile]
        h=11.
    s.mesh(kind,rings(profile,192),ceramic)
    return h
