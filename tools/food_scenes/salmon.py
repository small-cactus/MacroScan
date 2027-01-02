"""Matched portions across plates and bowls. Layout changes pose, never grams."""
from math import pi, tau, sin, cos, sqrt
import numpy as np
from geometry import ellipsoid, rings
from mathutils import Vector, Euler
from mathutils.bvhtree import BVHTree
from shaders import Surface, mottled


def seared():
    skin=Surface('seared salmon','d78146',.35,coat=.16,scatter=1.24)
    n=skin.noise(8,6,.55,stretch=(1,1.5,.65))
    toasted=skin.ramp(n,[(.28,'3b1609'),(.43,'792708'),(.51,'c95410'),(.61,'ed702c'),(.72,'ffbe6e')])
    fine=skin.noise(1.24,detail=4,stretch=(.65,1.24,1))
    chars=skin.ramp(fine,[(.37,.99),(.419,.43),(.47,.01)])
    top=skin.ramp(skin.axis('Z',True),[(.61,.0),(.79,.83),(.88,1.)])
    flesh=skin.ramp(n,[(.32,'e37a4e'),(.48,'f18857'),(.68,'ffbd8f')])
    flesh=skin.mix(flesh,skin.mix(toasted,'381601',chars),top)
    wave=skin.node('TexWave')
    wave.wave_type='BANDS'
    wave.bands_direction='X'
    wave.inputs['Scale'].default_value=52
    wave.inputs['Distortion'].default_value=4.5
    wave.inputs['Detail Scale'].default_value=1.18
    vec=skin.node('VectorMath')
    vec.operation='ADD'
    ramp=skin.node('VectorMath')
    ramp.operation='MULTIPLY'
    ramp.inputs[1].default_value=(0,.53,.37)
    skin.tree.links.new(skin.coord,ramp.inputs[0])
    dot=skin.node('VectorMath')
    dot.operation='DOT_PRODUCT'
    dot.inputs[1].default_value=(1,1,1)
    skin.tree.links.new(ramp.outputs[0],dot.inputs[0])
    skin.tree.links.new(skin.coord,vec.inputs[0])
    skin.tree.links.new(dot.outputs[1],vec.inputs[1])
    skin.tree.links.new(vec.outputs[0],wave.inputs['Vector'])
    fat=skin.ramp(wave.outputs['Fac'],[(.0,.74),(.032,.43),(.09,.0)])
    fat=skin.mix(fat,'080808',skin.mix('555555','f2f2f2',top))
    skin.set('Base Color',skin.mix(flesh,'f9c4a1',fat))
    skin.set('Roughness',skin.ramp(fine,[(.31,.39),(.6,.19)]))
    return skin.bump(n,2.65,.78).bump(fat,.64,.78).bump(fine,.49,.71).mat


def cube(sizes,seed):
    a,b,c=sizes
    rng=np.random.default_rng(seed)
    phase=rng.uniform(-pi,pi,4)
    def distort(x,y,z,t):
        u,v,w=x/a,y/b,z/c
        def round_rect(value,exponent):
            return np.sign(value)*abs(value)**exponent
        xx=round_rect(u,.28)
        yy=round_rect(v,.32)
        zz=round_rect(w,.36)
        bend=.052*sin(6*xx+phase[1])+.027*cos(12*yy+phase[2])
        return (a*(xx+.136*yy+.091*zz+.076*sin(5*yy+phase[0])),
                b*(yy*(1-.11*xx)+.087*sin(8*xx+phase[1])+.056*zz),
                c*(zz+(bend+.041*sin(32*xx+phase[3])+ .014*sin(34*yy))*(.25+.75*max(zz,0))))
    return ellipsoid(sizes,52,distort)


def rice(s,base,kind):
    r=s.rng
    brown=r.random()<.32
    mat=mottled("rice",['bda378','dac496','f8e8c2'] if brown else
        ['dbceb3','f6edda','fffef9'],2.7,.45,.024,.25,scatter=1.52)
    code=169704 if brown else 168878
    # Model the opaque packed core at cooked bulk density. Skin consists of
    # separate solid grains, measured at hydrated kernel density.
    core=s.ingredient("Cooked rice, packed core",code,r.uniform(.64,.72))
    grains=s.ingredient("Individual rice grains",code,1.04)
    radius=r.uniform(74,82)
    height=base+r.uniform(13,19)
    if kind=='bowl':
        # Follow the same inside profile as the ceramic, with sub-mm clearance.
        height=max(27,height)
        radius=80+8*(height-26)/13-.42
        profile=[(0,11.05),(43,11.08),(57,13.1),(69,18.1),(79.7,26.2),(radius,height)]
    else:
        radius+=5
        profile=[(0,base),(radius,base)]
    phase=r.uniform(0,tau)
    def mound(x,y):
        q=sqrt(x*x+y*y)/radius
        ripple=sin(.16*x+phase)*cos(.081*y)+.49*sin(.46*y+.22*x)
        if kind=='plate':
            # An unconfined scoop spreads to an irregular, shallow apron.
            theta=np.arctan2(y,x)
            q*=1.+.043*sin(5*theta+phase)+.027*cos(8*theta+2*phase)+.018*sin(13*theta)
            edge=min(1.,max(0.,(1-q)*3.6))
            return base+.2+edge*(height-base+5.1*(1.-q*q)+q*2.25*ripple)
        return height+4.1*(1-q*q)+q*2.15*ripple
    def wiggle(x,y,z,t):
        return x,y,mound(x,y) if z>=height else z
    profile.extend([(r0,height) for r0 in np.linspace(radius-.3,1,70)])
    s.mesh('rice mass',rings(profile+[(0,mound(0,0))],152,wiggle),mat,food=core)
    # Use a single multi-shell mesh per sector to reduce draw calls.
    variants=[ellipsoid((r.uniform(2.5,3.7),r.uniform(.92,1.31),r.uniform(.95,1.42)),12,
        lambda x,y,z,t:(x,y+.035*x*x,z)) for _ in range(8)]
    v0=np.array([v for v,f in variants])
    count=len(v0[0])
    # Consecutive strata and irregular rows leave a few visible gaps.
    for band in range(2):
        poses=[]
        gap=3.05
        for y in np.arange(-radius+2,radius,gap):
            for x in np.arange(-radius+2,radius,4.28):
                u,v=x+r.uniform(-1.8,1.8),y+r.uniform(-1.6,1.6)
                d=np.hypot(u,v)
                if d>radius-2 or (band and r.random()<.39): continue
                z=mound(u,v)
                if kind=='plate' and z<base+.4 and (band or r.random()<.69): continue
                poses.append((u,v,z+.89+band*1.82+r.uniform(-.36,.41)))
        if not band and kind=='plate':
            for _ in range(65):
                a=r.uniform(-pi,pi)
                d=r.uniform(radius-2,94)
                poses.append((d*cos(a),d*sin(a),base+1.17+max(0,d-85)*.13))
        v=v0[r.integers(0,len(v0),len(poses))]
        t=r.uniform(-pi,pi,len(poses))
        phi=r.normal(0,.236,len(poses))
        for i,(u,y,_) in enumerate(poses):
            du,dv=2*cos(t[i]),2*sin(t[i])
            slope=(mound(u+du,y+dv)-mound(u-du,y-dv))/4
            phi[i]-=.9*np.arctan(slope)
        R=np.array([[np.cos(t)*np.cos(phi),-np.sin(t),np.cos(t)*np.sin(phi)],
                    [np.sin(t)*np.cos(phi), np.cos(t),np.sin(t)*np.sin(phi)],
                    [-np.sin(phi),np.zeros_like(t),np.cos(phi)]]).transpose(2,0,1)
        v=(np.einsum('bij,bvj->bvi',R,v)+np.asarray(poses)[:,None,:]).reshape(-1,3)
        faces=[tuple(k+j*count for k in face) for j in range(len(poses)) for face in variants[0][1]]
        s.mesh('rice grains',(v,faces),mat,food=grains)
    return mound,radius


def salmon(s,base,kind):
    r=s.rng
    floor,rad=rice(s,base,kind)
    fish=seared()
    food=s.ingredient('Roasted salmon',171998,r.uniform(.953,1.04))
    yaw=r.uniform(-.95,.95)
    X=r.uniform(12.,15.)
    Y=r.uniform(10.,12.8)
    count=int(r.integers(7,10))
    # Use an independent layout stream so even rejected candidate placements
    # cannot alter geometry, component counts or the following recipe draws.
    rng=np.random.default_rng(int(r.integers(1<<32)))
    packed=[((i%3-1)*(X*2.01)+rng.uniform(-4.,4.),(i//3-1)*Y*2.18+rng.uniform(-4,4)) for i in range(count)]
    scattered=[]
    while len(scattered)<count:
        C=rng.uniform(-rad*.83,rad*.83,(180,2))
        C=C[np.linalg.norm(C,axis=1)<rad*.81]
        if scattered:
            dist=np.min(np.linalg.norm(C[:,None]-np.array(scattered)[None],axis=-1),axis=1)
            valid=C[dist>2*X+2]
            C=valid if len(valid) else C[np.argsort(-dist)[:1]]
        scattered.append(C[0])
    mixed=s.layout=='mixed'
    blocks=[]
    for i in range(count):
        x,y=(scattered if s.layout=='mixed' else packed)[i]
        x,y=cos(yaw)*x-sin(yaw)*y,sin(yaw)*x+cos(yaw)*y
        tilt=r.normal(0,.21 if mixed else .11,2)
        angle=yaw+r.uniform(-.28,.28)*(9.6 if mixed else 1.82)
        z=r.uniform(7.8,11.9)
        shape=cube((X*r.uniform(.83,1.05),Y*r.uniform(.81,1.),z),int(r.integers(1<<30)))
        origin=(x,y,floor(x,y)+z+(1.1 if mixed else 2.1))
        rotation=(*tilt,angle)
        s.mesh('salmon',shape,fish,origin,rotation,food)
        R=Euler(rotation).to_matrix()
        surface=BVHTree.FromPolygons([R@Vector(v)+Vector(origin) for v in shape[0]],shape[1])
        blocks.append((x,y,surface))
    # Dress each piece locally to preserve garnish quantities across layouts.
    seed=s.ingredient('Sesame',170151,.88)
    black=Surface('black sesame','211b18',.38).mat
    white=Surface('white sesame','ffda99',.44).mat
    for x,y,surface in blocks:
        for j in range(int(r.integers(3,15))):
            a,b=r.uniform((-X*.51,-Y*.55),(X*.51,Y*.55))
            pt,normal,_,_=surface.ray_cast(Vector((x+a,y+b,200)),Vector((0,0,-1)))
            if pt is None: raise ValueError("sesame missed fish")
            rot=normal.to_track_quat("Z","Y")@Euler((0,0,r.uniform(0,pi))).to_quaternion()
            s.mesh('seed',lambda:ellipsoid((1.59,.82,.35),12),black if r.random()<.28 else white,
                tuple(pt+normal*.28),tuple(rot.to_euler()),seed,cache='sesame')
    veg=s.ingredient("Edamame",168411,1.04)
    green=mottled('soy bean',['427312','8db62b','b5d356'],8,.46,.043,.32,scatter=.86)
    # Deposit beans on the supporting surface. A drift toward one side is
    # typical of a spoonful, while the mixed serving spreads throughout.
    centers=[]
    for k in range(int(r.integers(36,63))):
        phi=rng.uniform(-pi,pi,96) if mixed else rng.normal(yaw+.27,.61,96)
        d=rad*np.sqrt(r.uniform(.02 if mixed else .21,.81 if kind=="plate" else .92,96))
        trial=np.stack([d*np.cos(phi),d*np.sin(phi)],axis=1)
        zs=[]
        for x,y in trial:
            z=floor(x,y)+6.1
            for u,v,surface in blocks:
                if abs(x-u)<23 and abs(y-v)<23:
                    hit=surface.ray_cast(Vector((x,y,150)),Vector((0,0,-1)))[0]
                    if hit is not None: z=max(z,hit.z+4.5)
            for u,v,h in centers:
                d2=(u-x)**2+(v-y)**2
                if d2<145: z=max(z,h+8.3*sqrt(1-d2/145))
            zs.append(z)
        # A bean settles relative to the rice under it. Ranking by absolute
        # world height would send every bean to the perimeter of the scoop.
        bed=np.asarray([floor(x,y) for x,y in trial])
        cost=np.asarray(zs)-bed+r.uniform(0,12,96)
        idx=int(cost.argmin())
        x,y=trial[idx]
        centers.append((x,y,zs[idx]))
        j=k%4
        s.mesh('edamame',lambda:ellipsoid((7.5+j*.34,5.2+j*.17,4.1+j*.13),24,
            lambda a,b,c,t:(a,b+.022*a*a,c*(1+.11*sin(t*2)))),
            green,centers[-1],(r.uniform(-.41,.41),r.uniform(-.24,.24),r.uniform(-pi,pi)),
            veg,cache=('edamame',j))
    return floor(0,0)+15
