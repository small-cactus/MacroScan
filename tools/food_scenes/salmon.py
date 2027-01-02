"""Matched portions across plates and bowls. Layout changes pose, never grams."""
from math import pi, tau, sin, cos
import numpy as np
from contact import Bed
import gravity
from geometry import ellipsoid, rings
from mathutils import Vector, Euler
from mathutils.bvhtree import BVHTree
from shaders import Surface, mottled
import rice as rice_shapes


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
    # Map directions to a rounded chunk. Unlike exponentiating individual
    # coordinates, this also samples the centers of the cooked faces.
    a,b,c=sizes
    rng=np.random.default_rng(seed)
    angle=rng.uniform(-pi,pi,9)
    power=rng.uniform(3.1,7.3)
    shear,skew=rng.uniform(-.24,.26,2)
    long=rng.uniform(.25,.57)
    def distort(x,y,z,t):
        scale=(abs(x)**power+abs(y)**power+abs(z)**power)**(-1/power)
        x,y,z=x*scale,y*scale,z*scale
        # Compose smooth shears. Each stage is monotonic along the
        # modified axis, even where a cooked seam indents the surface.
        x=x*(1-.086*sin(4*y+angle[0]))+.132*sin(2.5*y+angle[0])+.029*sin(12*y+angle[3])
        y=y*(1+skew*x)+.061*sin(6*x+angle[1])+.016*sin(16*x+angle[4])
        u=x+long*y+.05*sin(6*y+angle[3])
        flakes=sin(9*u+angle[5])
        crack=max(0.,flakes)**7
        curl=.071*sin(4*x+angle[1])+.057*cos(7*y+angle[2])
        crack*=.066+.102*max(0,sin(5*y+angle[4]))
        defect=.061*sin(14*u+angle[5])-.071*x*x+.027*sin(31*x+angle[3])*cos(37*y)-crack
        z=z+.33*curl+(1.+z)*.5*(.6*curl+defect)
        return a*(x+shear*z),b*(y+.03*z),c*z
    return ellipsoid((1,1,1),92,distort)


def rice(s,base,kind):
    r=s.rng
    brown=r.random()<.32
    grain_rng=np.random.default_rng(int(r.integers(1<<40)))
    medium=grain_rng.random()<.6
    moisture=grain_rng.uniform(.48,1.) if not brown else grain_rng.uniform(.24,.71)
    mat=rice_shapes.starch(brown,moisture)
    code=(168875 if medium else 169704) if brown else (168880 if medium else 168878)
    grains=s.ingredient("Cooked rice",code,1.04)
    radius=r.uniform(71,84)
    phase=r.uniform(0,tau)
    limit=92 if kind=='bowl' else 111
    bed=Bed(limit,step=.4)
    ax,ay=np.meshgrid(bed.coords,bed.coords)
    distance=np.hypot(ax,ay)
    if kind=='bowl':
        bed.z[:]=np.interp(distance,[0,43,57,69,80,88,94],[11,11,13,18,26,39,55])
    else:
        bed.z[:]=np.interp(distance,[0,85,93,109,126],[9,9,10,13,19])
    bed.z[distance>limit-.13]=-np.inf
    # Each kernel has its own pose. A finite set of dimension and orientation
    # variants keeps the sub-mm contact raster and archived geometry small.
    g=grain_rng
    target=g.uniform(107.,192.)
    stock,sequence=rice_shapes.portions(g,medium,moisture,target,1.04)
    variations=rice_shapes.poses(g,stock)
    n=len(sequence)
    elevation=base+(target/6.3 if kind=='bowl' else target/7.1)
    spread=g.uniform(.078,.174)
    s.cooking=dict(rice='medium' if medium else 'long',brown=bool(brown),
                   diffuse_transmission=float(mat['diffuse_transmission_fraction']),
                   moisture_index=moisture,target_cooked_g=target)
    # Nearby kernels in a spoonful often share a direction. Pose choices
    # depend on placement, but kernel identities remain paired across layouts.
    direction=g.uniform(-pi,pi)
    coherence=min(.89,g.uniform(.36,.68)+.19*moisture)
    # Rice that gets tossed over other ingredients in the mixed version
    # otherwise sits in the rice bed. Realize all IDs in the same order.
    # A spoonful forms an asymmetric mound. Here gravity seeks the lowest
    # candidate relative to the preferred envelope. Farther plate regions
    # are open to stray grains. No opaque interior or supporting disk.
    t=np.arctan2(ay,ax)
    d=distance/radius*(1+.07*np.sin(3*t+phase)+.046*np.cos(5*t+phase)+.032*np.cos(9*t-phase))
    support=(.68*np.sin(ax*.19+ay*.13)+1.77*np.sin(ax*.081+phase)*np.cos(ay*.12)
             +2.55*np.cos(.063*ay+phase))
    support-= (d**1.8)*7 if kind=='bowl' else 15*d**2+np.maximum(d-.91,0.)*34
    pending=[]
    def deposit(lo,hi,toss=False):
        center=np.zeros(2)
        frozen=bed.z.copy()
        for i in range(lo,hi):
            if (i-lo)%37==0:
                theta=g.uniform(-pi,pi)
                center=np.array([cos(theta),sin(theta)])*g.uniform(3.,radius*.71)
            theta=g.uniform(-pi,pi)
            where=radius*np.sqrt(g.uniform(.004,.89))*np.array([cos(theta),sin(theta)])
            if i%7<4: where=g.normal(center,11.,2)
            if kind=='plate' and i%23==0:
                where=g.uniform(67.,99.)*np.array([cos(theta),sin(theta)])
            if g.random()<coherence:
                theta=direction+1.16*sin(.045*where[0])+.91*sin(.062*where[1]+phase)+g.normal(0,.39)
                index=int(np.rint(12*(.5+theta/pi)))%12
            else:
                index=int(g.integers(12))
            k=sequence[i]+index*len(stock)
            var,rot=variations[k]
            stamp=bed.stamp(('grain',k),stock[var],rot)
            points=g.normal(where,4.6 if toss else 10.7,(23,2))
            if not toss and i%19!=0: points[5:10]=g.normal(0,35.,(5,2))
            points[-1]=where*np.minimum(.9,(radius-8)/max(1.,np.linalg.norm(where)))
            points=points[np.linalg.norm(points,axis=1)<limit-5.]
            ax,ay=np.rint(points/bed.step).astype(int).T+bed.mid
            loss=.096*np.linalg.norm(points-where,axis=1)-support[ay,ax]
            # Preserve the height of large underlying ingredients, never
            # reward additional height created by newly deposited grains.
            if toss: loss+=g.exponential(1.15,len(points))-.39*(frozen[ay,ax]-support[ay,ax])
            pos=bed.drop(stamp,points,loss,embed=.098,balance=True)
            if pos is None:
                pos=bed.drop(stamp,points,loss,embed=.098)
            pending.append((stock[var],pos,rot,var))
    tail=int(n*spread)
    deposit(0,n-tail)
    def finish(late):
        if (s.layout=='mixed')!=late: return
        deposit(n-tail,n,toss=late)
        for geo,xyz,rot,var in pending:
            s.mesh('grain',geo,mat,xyz,rot,grains,cache=('rice',var))
    return elevation,radius,bed,finish


def scallion(size,j):
    # An oblique knife slices across a hollow, flattened shoot.
    a,b,h=size
    def deform(x,y,z,t):
        d=1.+.123*sin(2*t+j)+.059*sin(3*t-j)+.038*sin(7*t)
        return x*a*d,y*b*d,z*h+.34*x+.24*sin(3*t+j)
    v,f=rings([(.86,-1),(.96,-.983),(1,-.81),(.966,.87),(.92,.98),
               (.84,1),(.69,.94),(.62,.84),(.65,-.93),(.75,-.997)],40,deform)
    n=40
    k=len(v)-n
    f.extend((k+i,k+(i+1)%n,(i+1)%n,i) for i in range(n))
    return v,f


def edamame(j):
    def warp(x,y,z,t):
        a,b,c=x/8.,y/5.,z/4.
        dimple=max(0.,-b)**5*max(0.,1.-a*a*5.)
        return x*(1.+.03*sin(3*t+j)+.057*c),y+.021*x*x+1.14*dimple,z*(.901+.082*cos(6*a+j)*sin(t))
    return ellipsoid((7.1+j*.29,4.88+j*.17,3.96+j*.166),32,warp)


def soybean():
    """Creased cotyledons with a hilum on the indented side."""
    s=Surface('cooked soybean','a6bb36',.34,coat=.067,scatter=1.26)
    m=s.math
    x,y,z=[s.axis(axis,True) for axis in 'XYZ']
    wrinkle=s.noise(1.9,4,.56,stretch=(2.7,.86,.7))
    fleck=s.noise(4.6,3,.18,stretch=(1.6,1,.95))
    random=s.node('ObjectInfo').outputs['Random']
    wash=s.mix(s.mix(fleck,wrinkle,.24),random,.24)
    flesh=s.ramp(wash,[(.16,'557a18'),(.42,'88ae28'),(.52,'a3bf33'),(.67,'b8ca47'),(.88,'d1dc74')])
    # The seed coat wraps around the joint. The pale scar is small and
    # its boundary isn't a flat stripe across every seed.
    zz=m('MULTIPLY_ADD',wrinkle,.119,m('SUBTRACT',z,.555))
    seam=s.ramp(m('ABSOLUTE',zz),[(0.,.57),(.017,.31),(.035,.06),(.069,0.)])
    u=m('MULTIPLY',m('SUBTRACT',x,.502),4.67)
    v=m('MULTIPLY',zz,7.3)
    dist=m('MULTIPLY_ADD',u,u,m('MULTIPLY',v,v))
    scar=m('MULTIPLY',s.ramp(y,[(.06,1.),(.245,.0)]),s.ramp(dist,[(.42,.88),(.83,.69),(.95,.025)]))
    s.set('Base Color',s.mix(s.mix(flesh,'526414',seam),'dfce7d',scar))
    s.set('Subsurface Weight',.42)
    s.set('Roughness',s.ramp(fleck,[(.27,.23),(.46,.286),(.73,.42)]))
    s.set('Coat Roughness',.19)
    s.bump(m('SUBTRACT',1.,seam),.215,.56)
    s.bump(m('SUBTRACT',1.,scar),.27,.57)
    s.bump(wrinkle,.105,.66).bump(s.noise(.36,2),.033,.41)
    return s.mat


def salmon(s,base,kind):
    r=s.rng
    floor,rad,bed,finish=rice(s,base,kind)
    finish(False)
    fish=seared()
    food=s.ingredient('Roasted salmon',171998,r.uniform(.953,1.04))
    yaw=r.uniform(-pi,pi)
    path=np.array([cos(yaw),sin(yaw)])
    X=r.uniform(11.2,14.9)
    Y=r.uniform(9.2,12.8)
    count=int(r.integers(7,12))
    # Geometry, count and materials come from one stream. Pose and rejected
    # candidates come from another, so rearranging never changes the portions.
    rng=np.random.default_rng(int(r.integers(1<<32)))
    mixed=s.layout=='mixed'
    veg=s.ingredient("Edamame",168411,1.04)
    green=soybean()
    seed=s.ingredient('Sesame',170151,.88)
    black=Surface('black sesame','211b18',.38).mat
    white=Surface('white sesame','e6bf7d',.44).mat
    pieces=[]
    for i in range(count):
        shape=cube((X*r.uniform(.72,1.15),Y*r.uniform(.79,1.15),r.uniform(6.3,10.6)),int(r.integers(1<<30)))
        pieces.append(shape)
    initial=bed.z.copy()
    contacts=[]
    def settle(stamp,loc,deviation,limit,pull,embed,patch=True):
        q=rng.normal(loc,deviation,(141,2))
        q[-24:]=rng.uniform(-limit,limit,(24,2))
        q[-1]=0.
        q=q[np.linalg.norm(q,axis=1)<limit]
        i,j=np.rint(q/bed.step).astype(int).T+bed.mid
        # The displacement cost includes the surface slope and local base
        # height so ingredients can settle naturally on a mound of rice.
        penalty=pull*np.linalg.norm(q-loc,axis=1)-initial[j,i]*.49+rng.exponential(1.45,len(q))
        # Penalize perching on earlier toppings. A portion should spread out
        # across the rice before building another layer at the same x,y.
        penalty+=np.maximum(0.,bed.z[j,i]-initial[j,i]-2.)*(.51 if mixed else .92)
        if not patch:
            return bed.drop(stamp,q,penalty,embed=embed)
        landing,euler,contact=gravity.repose(bed,stamp,q,penalty,embed)
        contacts.append(contact)
        return landing,euler

    soy=[]
    def beans(start,end):
        for k in range(start,end):
            j=k%6
            rot=(rng.normal(0,.44),rng.normal(0,.29),rng.uniform(-pi,pi))
            shape=bed.stamp(('soy',k),lambda:edamame(j),rot)
            center=rng.normal(0,rad*.43,2) if mixed else path*rad*.48+rng.normal(0,19.,2)
            p,rot=settle(shape,center,21.,rad-7,.36,.14)
            soy.append((shape.mesh,p,rot,j))

    total=int(r.integers(42,79))
    before=total*2//3 if mixed else 0
    beans(0,before)
    blocks=[]
    for i,shape in enumerate(pieces):
        rot=(*rng.normal(0,.28 if mixed else .158,2),rng.uniform(-pi,pi))
        stamp=bed.stamp(('salmon',i),shape,rot)
        center=rng.normal(0,rad*.49,2) if mixed else rng.normal(-path*rad*.185,17.,2)
        origin,rot=settle(stamp,center,20.,rad-17,.285 if mixed else .426,.49)
        blocks.append((shape,origin,rot))
    beans(before,total)
    finish(True)
    for geo,origin,rot in blocks:
        s.mesh('salmon',geo,fish,origin,rot,food)
    for geo,p,rot,j in soy:
        s.mesh('edamame',geo,green,p,rot,veg,cache=('edamame',j))
    # Place sesame in each fillet's local coordinates before applying its pose.
    for shape,origin,rot in blocks:
        q=Euler(rot).to_quaternion()
        surface=BVHTree.FromPolygons(*shape)
        for j in range(int(r.integers(2,14))):
            point=None
            for _ in range(12):
                a,b=r.uniform((-X*.73,-Y*.74),(X*.73,Y*.74))
                point,normal,_,_=surface.ray_cast(Vector((a,b,50)),Vector((0,0,-1)))
                if point is not None and normal.z>.2: break
            if point is None: continue
            orientation=q@normal.to_track_quat("Z","Y")@Euler((0,0,r.uniform(0,pi))).to_quaternion()
            s.mesh('seed',lambda:ellipsoid((1.59,.82,.35),12),black if r.random()<.32 else white,
                tuple(Vector(origin)+q@(point+normal*.32)),tuple(orientation.to_euler()),seed,cache='sesame')
    if r.random()<.86:
        onion=s.ingredient('Scallion',170005,.91)
        mats=[mottled('scallion',pal,2.2,.31,.024,.3,scatter=.38) for pal in (
            ['1d4c12','427321','619a29'],['558b2d','85b643','aecd6d'],['9fbd5a','cdd899','e3f1b2'])]
        for j in range(int(r.integers(15,37))):
            geo=scallion((r.uniform(2.6,4.55),r.uniform(2.,3.35),r.uniform(.58,1.26)),j)
            rot=(rng.normal(0,.31),rng.normal(0,.4),rng.uniform(-pi,pi))
            stamp=bed.stamp(('scallion',j),geo,rot)
            pos=settle(stamp,rng.normal(0.,24.,2),4.,rad-6,1.91,.086,patch=False)
            s.mesh('scallion',geo,mats[r.choice(3,p=[.6,.3,.1])],pos,rot,onion)
    s.solver=dict(engine='tilt and slip on discrete grains',step_mm=bed.step,rice=s.cooking,contacts=contacts,
        compression_mm=dict(grain=.098,salmon=.49,edamame=.14,scallion=.086))
    return floor+13
