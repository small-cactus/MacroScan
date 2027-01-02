"""Layered soft rolls, hand-formed patties and toppings on a support lattice."""
from math import sin,cos,pi,tau
import numpy as np
import cv2
from geometry import ellipsoid
from layers import drape,drape_implicit
from salad import pose,put,tomato,flesh
from shapes import disk,waves,dish_bed,attribute,shader_attr
from shaders import Surface
from implicit import value_noise


def bread_mat(r):
    m=Surface('griddled sesame roll','cd752a',.338,coat=.091,scatter=1.94)
    crust=shader_attr(m,'brown')
    inner=shader_attr(m,'crumb')
    fissure=shader_attr(m,'crack')
    grain=m.noise(.917,detail=3,warp=.544)
    stretched=m.noise(3.36,4,.523,stretch=(1.,1.,.513))
    broad=m.noise(25.,6,.43)
    pores=m.ramp(m.cells(2.22),[(.063,.67),(.129,.432),(.251,0.)])
    toast=m.math('ADD',crust,m.math('MULTIPLY',m.math('SUBTRACT',broad,.5),.67))
    baked=m.ramp(toast,[(.096,'efd098'),(.286,'e5a752'),(.463,'d98126'),
                            (.626,'b4520e'),(.791,'953700'),(.97,'562412')])
    baked=m.mix(baked,m.ramp(stretched,[(.29,'9c4809'),(.72,'ffc37e')]),.124)
    baked=m.mix(baked,'f9c76f',fissure)
    middle=m.ramp(grain,[(.26,'e3aa66'),(.516,'f6d395'),(.763,'fff5cb')])
    middle=m.mix(middle,'8e420f',pores)
    m.set('Base Color',m.mix(baked,middle,inner))
    grain=m.mix(stretched,grain,.512)
    rough=m.ramp(grain,[(.22,.193),(.521,r.uniform(.266,.382)),(.71,.472)])
    m.set('Roughness',m.math('ADD',rough,m.math('MULTIPLY',.24,inner)))
    m.bump(broad,.797,.381).bump(stretched,.243,.612).bump(grain,.112,.629)
    holes=m.math('MULTIPLY',pores,inner)
    m.bump(m.math('SUBTRACT',1.,m.math('ADD',holes,fissure)),.221,.88)
    return m.mat


def bun(s,bed,center,radius,roll,mat,cap,angle):
    r=s.rng
    q,t,e,f=disk(235,57,24,paired_faces=True)
    g=.5-.5*np.cos(e)
    outline=waves(r,t,[(2,4,.022),(5,11,.012),(14,29,.006),(30,83,.0028)])
    # Larger upper dome, compressed heel, and a bulging edge that turns
    # toward the knife cut. Both pieces follow the same slice diameter.
    belly=(.069 if cap else .084)*np.sin(e)
    rad=(q+belly)*(1.+outline)*radius
    x,y=rad*np.cos(t),rad*np.sin(t)*r.uniform(.918,1.018)
    px,py=pose(x,y,center,angle)
    p=np.column_stack((x,y,g*12.))
    source=value_noise(p,7.8,r)
    fine=value_noise(p,1.71,r)
    large=value_noise(p,22.,r)
    dome=np.sqrt(np.clip(1.-(q*.984)**2,0.,1.))
    # Radial creases near the crown and pale scoring in random arcs.
    wrinkles=np.sin(11.*np.sqrt(np.maximum(.004,1.-q))+.818*source+.343*fine)
    fold=np.clip((q-.66)*2.86,0,1)*(.67+.28*np.sin(11.*t))
    tear=np.exp(-((wrinkles+.93)/.203)**2)*fold
    heat=.399+.053*source+.024*fine+.067*large
    if cap:
        underside=drape(bed,px,py,slope=.191,bend=5.87)
        # Span small gaps without inheriting every wrinkle of the lettuce.
        thickness=r.uniform(24.,34.)*dome**1.06+r.uniform(5.3,8.46)
        thickness+=.81*source+.177*fine+1.147*large+.43*fold*wrinkles-.56*tear
        heat+=.237*dome-.105*q**4-.187*(1.-g)
        cut=np.clip((.176-g)*8.,0.,1.)
    else:
        underside=drape(bed,px,py,slope=.16,bend=4.12)
        thickness=r.uniform(14.32,19.72)-2.73*q**9+.61*large+.326*source+.131*fine
        heat+=.092+(.335-.765*g)+.237*np.exp(-((g-.84)/.088)**2)
        cut=np.clip((g-.825)*7.92,0.,1.)
    z=underside+g*np.maximum(5.,thickness)
    return put(s,bed,'crown' if cap else 'heel',(px,py,z),f,mat,roll,
               crumb=cut,crack=tear*g*(.528 if cap else .171),brown=heat)


def sesame(s,bed,center,radius,count):
    r=s.rng
    kernels=s.ingredient('Toasted sesame seeds',170151,.902)
    mats=[Surface('sesame',c,.383,scatter=.135).mat for c in ('e7b976','ffe3a2','fff1c3','eac385')]
    for i in range(count):
        size=r.uniform(.821,1.158)
        def curve(x,y,z,t): return x,y*(1.-x*.179),z+.069*x*x
        geo=ellipsoid((1.664*size,.837*size,.475*size),12,curve)
        theta=r.uniform(-pi,pi)
        xy=center+radius*r.uniform(.08,.958)**.636*np.array([cos(theta),sin(theta)])
        j,k=np.rint(xy/bed.step).astype(int)+bed.mid
        zx=(bed.z[k,j+4]-bed.z[k,j-4])/(8.*bed.step)
        zy=(bed.z[k+4,j]-bed.z[k-4,j])/(8.*bed.step)
        spin=r.uniform(0.,tau)
        across=zx*cos(spin)+zy*sin(spin)
        along=-zx*sin(spin)+zy*cos(spin)
        rot=np.arctan(along),-np.arctan(across),spin
        stamp=bed.stamp(('sesame',i),geo,rot)
        pos=bed.drop(stamp,r.normal(xy,.688,(3,2)),embed=.111,patch=True)
        if pos is not None:
            s.mesh('sesame',geo,mats[int(r.integers(4))],pos,rot,kernels)


def beef_mat():
    m=Surface('griddled ground beef','733313',.395,coat=.164,scatter=.74)
    mask=shader_attr(m,'maillard')
    grain=m.noise(2.048,5,.89)
    bits=m.noise(.639,4,.472)
    pockets=m.noise(8.21,5,.713)
    cells=m.ramp(m.cells(3.11,edges=True),[(.012,.8),(.217,.08)])
    hot=m.math('ADD',m.mix(m.mix(pockets,grain,.59),bits,.31),mask)
    hot=m.math('ADD',hot,m.math('MULTIPLY',.114,cells))
    browning=m.ramp(hot,[(.11,'c97449'),(.291,'b45e36'),(.437,'7d3d1f'),
                           (.546,'53230f'),(.631,'37170c'),(.712,'1b100b'),(.929,'080703')])
    fat=m.ramp(grain,[(.491,.0),(.632,.083),(.712,.561),(.803,.87)])
    m.set('Base Color',m.mix(browning,'b4763c',fat))
    m.set('Roughness',m.ramp(m.mix(grain,pockets,.42),[(.16,.093),(.49,.314),(.62,.489),(.84,.634)]))
    m.bump(pockets,.862,.731).bump(grain,1.05,.917).bump(bits,.258,.817)
    m.bump(m.math('SUBTRACT',1.,cells),.521,.653)
    return m.mat


def beef(s,bed,center,radius,height,food,mat):
    from implicit import Solid
    r=s.rng
    # Compact ground strands against a flat griddle. The irregular outside
    # combines a ragged cylindrical core with lobes of pressed meat.
    lo=radius+17.
    field=Solid(((-lo,-lo,-5.),(lo,lo,height+8.1)),.938)
    x,y,z=np.ix_(*field.coords)
    a=np.arctan2(y,x)
    deformation=np.clip(waves(r,a,[(2,7,1.68),(8,16,1.114),(17,37,.692)]),-4.6,4.6)
    d=np.hypot(x,y)-radius-deformation
    ceiling=height+.774*np.sin(.083*x+.063*y)
    face=abs((z/ceiling-.5)*2.)*height*.5-height*.5
    edge=r.uniform(1.426,3.841)
    field.value=np.minimum(np.maximum(d,face)+edge,0.)-edge+np.hypot(
        np.maximum(0.,d+edge),np.maximum(0.,face+edge))
    phi=np.linspace(0,tau,138,endpoint=False)
    for th in phi:
        i,j=np.rint((np.array([cos(th),sin(th)])*radius+lo)/field.step).astype(int)
        rr=radius+deformation[i,j,0]
        h=r.uniform(.141,.884)*height
        p=np.array([cos(th),sin(th),0.])
        q=np.array([-p[1],p[0],0.])
        scale=r.uniform(1.29,3.48)
        field.add(p*(rr-2.)+[0.,0.,h],
                  p*(rr+r.uniform(-1.,1.88))+q*r.uniform(-2.75,2.75)+[0.,0.,h+r.uniform(-1.2,1.2)],
                  scale,r.uniform(.825,2.947),.629)
    close=np.where(np.abs(field.value)<4.7)
    cloud=np.column_stack([coord[idx] for coord,idx in zip(field.coords,close)])
    coarse=value_noise(cloud,2.841,r)
    micro=value_noise(cloud,1.091,r)
    field.value[close]+=np.clip(.943*coarse+.568*micro,-2.68,2.68)
    field.value=np.maximum(field.value,-z)
    field.value=np.maximum(field.value,z-height-3.)
    vertices,f=field.extract()
    # Thin tapered scraps can protrude from a crisp edge. Keep all
    # material within the closed ground-beef surface at the measured pose.
    u,v,w=vertices.T
    x=u+center[0]
    y=v+center[1]
    base=drape_implicit(bed,field,vertices,center,slope=.131,bend=4.17,clearance=.056)
    char=.226*np.clip((np.abs(w/height-.5)-.253)*4.76,0.,1.)-.062
    char+=.048*value_noise(vertices,9.71,r)
    return put(s,bed,'patty',(x,y,base+w),f.tolist(),mat,food,maillard=char)


def melted(s,bed,center,radius,angle,food,mat):
    r=s.rng
    q,t,e,f=disk(236,71,8,paired_faces=True)
    top=.5-.5*np.cos(e)
    # Broad near-square slice, sagging most at the corners.
    nx,ny=np.cos(t),np.sin(t)
    side=(abs(nx)**19.+abs(ny)**19.)**(-1/19.)
    ripple=waves(r,t,[(2,5,.016),(7,14,.007),(21,44,.003)])
    r0=side*(q+.016*np.sin(e))*(1.+ripple)
    x,y=r0*nx*radius,r0*ny*radius
    px,py=pose(x,y,center,angle)
    bottom=drape(bed,px,py,slope=1.147,bend=2.468)
    flow=np.clip((r0-1.)*2.93,0.,1.)
    noise=value_noise(np.column_stack((x,y,np.zeros_like(y))),6.21,r)
    thickness=r.uniform(2.18,2.71)*(1.-.29*flow+.072*noise+.113*q**11)
    z=bottom+thickness*top
    return put(s,bed,'melted cheddar',(px,py,z),f,mat,food)


def cheddar():
    m=Surface('sharp cheddar','fca908',.239,scatter=1.281,coat=.09)
    grain=m.noise(9.413,detail=4)
    m.set('Base Color',m.ramp(grain,[(.18,'cc5d00'),(.426,'f28a06'),(.664,'ffad15'),(.834,'ffbf48')]))
    m.set('Roughness',m.ramp(grain,[(.197,.14),(.827,.334)]))
    m.bump(m.noise(19.11,detail=6),.475).bump(m.noise(.969),.067)
    return m.mat


def leaf(s,bed,center,angle,radius):
    r=s.rng
    q,t,e,f=disk(304,59,5,paired_faces=True)
    scallop=waves(r,t,[(2,6,.05),(7,17,.045),(18,38,.021),(39,84,.012)])
    rad=q*(1.+np.clip(scallop,-.173,.159))
    u,v=np.cos(t)*rad,np.sin(t)*rad
    x,y=u*radius*(1.-v*.096),v*radius*.916
    px,py=pose(x,y,center,angle)
    grain=value_noise(np.column_stack((x,y,np.zeros(len(x)))),4.71,r)
    bottom=drape(bed,px,py,slope=.619,bend=2.052)
    # Ribs radiate into the frilled margin. Low-frequency folding
    # alternates with narrow waves where the perimeter is longest.
    vein=np.exp(-((u-.088*v*v)/.061)**2)*np.clip(.69-.63*v,0.,1.)
    fan=6.2*(v-.331*abs(u)-.416*u*u)+.248*np.sin(12.*u)
    veins=np.clip(vein+.462*np.exp(-((fan-np.rint(fan))/.083)**2)*q,0.,1.)
    drape_at_edge=np.clip(q**4,0.,1.)
    fold=np.clip(3.24+4.04*np.sin(10.*t+.81*grain)+2.45*np.sin(22.*t+q)
                 +1.91*np.cos(31*t+q*4.)+1.74*grain,.0,13.36)*drape_at_edge
    top=.5-.5*np.cos(e)
    z=bottom+fold+(.714+1.074*veins)*top+.616*np.maximum(0.,grain)
    m=Surface('leaf lettuce','74ad29',.327,scatter=.656,coat=.047)
    rib=shader_attr(m,'veins')
    edge=shader_attr(m,'edge')
    dark=m.ramp(m.noise(13.4),[(.194,'285004'),(.525,'5e9420'),(.734,'7caf2d')])
    light=m.mix('c5dc6b',dark,edge)
    m.set('Base Color',m.mix(light,'e3e998',rib))
    m.set('IOR',1.38).bump(m.noise(5.5),.918,.882).bump(rib,.381).bump(m.noise(.818),.183)
    food=s.ingredient('Green leaf lettuce',169249,.919)
    return put(s,bed,'leaf lettuce',(px,py,z),f,m.mat,food,veins=veins,edge=q**1.72)


def pickles(s,bed,center,angle,radius):
    r=s.rng
    m=Surface('crinkle-cut pickles','819124',.172,scatter=1.27,coat=.12)
    fibers=m.noise(4.08,stretch=(1.,.4,1.))
    flesh=m.ramp(fibers,[(.271,'77811c'),(.517,'afb333'),(.734,'d1ca58')])
    skin=m.ramp(fibers,[(.194,'283410'),(.564,'435413'),(.76,'757c23')])
    m.set('Base Color',m.mix(flesh,skin,shader_attr(m,'peel')))
    m.bump(fibers,.179).bump(m.noise(.617),.094)
    food=s.ingredient('Dill pickles',168558,1.012)
    n=int(r.integers(2,5))
    for i in range(n):
        th=angle+tau*i/n+r.uniform(-.238,.231)
        pos=center+radius*r.uniform(.573,.759)*np.array([cos(th),sin(th)])
        q,t,e,f=disk(78,21,5,paired_faces=True)
        rad=(q+.018*np.sin(e))*(1.+waves(r,t,[(2,4,.032),(7,16,.017)]))
        x=rad*np.cos(t)*r.uniform(15.2,19.3)
        y=rad*np.sin(t)*r.uniform(12.9,16.2)
        px,py=pose(x,y,pos,r.uniform(-pi,pi))
        base=drape(bed,px,py,slope=.504,bend=1.32)
        wave=.531*(1.+np.cos(x*1.34+.063*y))
        z=base+wave+(.5-.5*np.cos(e))*r.uniform(2.71,4.89)
        put(s,bed,'pickle chip',(px,py,z),f,m.mat,food,peel=np.clip((q-.871)*9.,0.,1.))


def ketchup(s,bed,center,radius):
    from liquid import flow,sheet,deposit
    r=s.rng
    # A squeeze just inside the lower roll. Trace the hand arc, then let
    # the sauce level over the warm bread before the patty lands.
    t=np.linspace(.0,r.uniform(8.,13.),390)
    a=t+r.uniform(0,tau)
    d=radius*(.748+.083*np.cos(5.3*t)-.361*np.clip((t-5.91)*.45,0.,1.))
    xy=np.column_stack((np.cos(a),np.sin(a)))*d[:,None]+center
    sl=np.s_[bed.mid-204:bed.mid+205:2]
    coords=bed.coords[sl]
    step=2.*bed.step
    bottom=bed.z[sl,sl].astype(float)
    bottom[~np.isfinite(bottom)]=180.
    layer=np.zeros_like(bottom)
    i,j=np.rint((xy-coords[0])/step).astype(int).T
    np.add.at(layer,(j,i),np.linspace(.6,1.2,len(i)))
    layer=cv2.GaussianBlur(layer,(0,0),r.uniform(3.32,5.2)/step)
    cc=r.uniform(7.18,14.21)
    # There is no food underneath the overhanging crumb. Constrain
    # spreading to the continuous cut face. Without this boundary, a
    # pour onto a bun can teleport into an orange ring on the plate.
    high=np.max(bottom[bottom<140.])
    crumb=(bottom<140.)&(bottom>high-7.)
    usable=cv2.erode(crumb.astype('uint8'),np.ones((3,3),'uint8'))>0
    layer[~usable]=0.
    if not layer.sum()>0.: raise ValueError('No surface for the sauce')
    layer*=cc*1000./(step*step*layer.sum())
    wet=flow(np.where(usable,bottom,500.),layer,62,mobility=.877,pinning=.041,tension=0.)
    if abs(wet.sum()/layer.sum()-1.)>.00002 or np.any(wet[~usable]):
        raise ValueError('Ketchup left the bun')
    geo=sheet(coords,bottom+.008,wet.astype(float),threshold=.136)
    m=Surface('tomato ketchup','b92204',.184,scatter=.747,coat=.181)
    m.set('Base Color',m.ramp(m.noise(4.1),[(.26,'890903'),(.546,'ae1205'),(.721,'c51d03')]))
    m.bump(m.noise(1.411),.068)
    food=s.ingredient('Ketchup',168556,1.124)
    deposit(s,'ketchup',geo,m.mat,food)
    bed.cast(geo)
    return dict(initial_cc=cc,meshed_cc=s.entries[food]['volume_cc'])


def burger(s,base,kind):
    r=s.rng
    bed=dish_bed(kind,base,.429)
    angle=r.uniform(-.72,.72)
    side=kind=='plate' and r.random()<.57
    radius=r.uniform(44.6,53.1)
    center=np.zeros(2)
    if side:
        center=np.array(pose(r.choice([-1.,1.])*r.uniform(24.,35.),0.,center,angle))
    roll=s.ingredient('Hamburger bun',172796,r.uniform(.16,.204))
    mat=bread_mat(r)
    bun(s,bed,center,radius,roll,mat,False,angle)
    data=dict(engine='layered burger',step_mm=bed.step,menu=s.menu)
    if r.random()<.75: data['ketchup']=ketchup(s,bed,center,radius)
    meat=beef_mat()
    count=2 if s.menu=='double' else 1
    patty=s.ingredient('Pan-broiled ground beef, 80% lean',171798,r.uniform(.926,1.029))
    cheese=s.menu!='classic'
    if cheese:
        cheddar_id=s.ingredient('Cheddar',173414,1.084)
        melt=cheddar()
    for i in range(count):
        at=center+r.uniform(-3.,3.,2)
        height=r.uniform(9.83,13.26) if count>1 else r.uniform(13.18,19.24)
        beef(s,bed,at,radius*r.uniform(.942,1.056),height,patty,meat)
        if cheese:
            melted(s,bed,at+r.normal(0.,1.98,2),radius*r.uniform(.839,.976),
                   angle+r.uniform(-pi,pi),cheddar_id,melt)
    if s.menu=='garden':
        red=s.ingredient('Tomato',170457,.979)
        front=np.array([sin(angle),-cos(angle)])
        tomato(s,bed,center+front*.254*radius,r.uniform(0.,tau),.763*radius,r.uniform(4.371,7.43),red,flesh())
        leaf(s,bed,center,angle,radius*r.uniform(1.074,1.161))
    if r.random()<.715 or s.menu=='classic':
        pickles(s,bed,center,r.uniform(-pi,pi),radius)
    high=bun(s,bed,center+r.uniform(-3.41,3.41,2),radius,roll,mat,True,angle+r.uniform(-.12,.12))
    without_seeds=len(s.entries)
    count=int(r.integers(58,157)) if r.random()<.704 else 0
    if count: sesame(s,bed,center,radius,count)
    data['crown_seeds']=0 if not count else s.entries[len(s.entries)]['count']
    data['patties']=s.entries[patty]['count']
    data['burger_parts']=list(s.parts)
    data['bun_parts']=[i for i,p in s.parts.items() if p['ingredient']==roll or p['ingredient']>without_seeds]
    if side:
        from sides import fries
        position=-center*r.uniform(58.,73.)/np.linalg.norm(center)
        data['fries']=fries(s,bed,position,angle,int(r.integers(21,39)))
        data['settlement']=bed.gravity
    s.solver=data
    s.frame_width_mm=r.uniform(203.,239.) if side else r.uniform(139.,197.)
    return base+(high-base)*.617
