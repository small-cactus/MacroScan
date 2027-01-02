"""Griddle-cooked breakfasts. Bubble vents, cooked rims, overlapping soft layers."""
from math import pi,tau
import cv2
import numpy as np
from shapes import dish_bed,disk,heights,waves,attribute,shader_attr,bilinear
from shaders import Surface
from liquid import pour
from fruitcuts import slices
from finishings import dust,whip
from fruit import fruit_cluster,blueberry_mat,bramble_mat


def batter_surface(whole):
    s=Surface('griddle','c98035',.51,scatter=1.25)
    brown=shader_attr(s,'griddle')
    skin=shader_attr(s,'flank')
    vent=shader_attr(s,'steam')
    broad=s.noise(16,4,.63)
    grain=s.noise(2.95,4,.61)
    fine=s.noise(.49,2.5)
    golden=s.math('ADD',brown,s.math('MULTIPLY',s.math('SUBTRACT',broad,.5),.43))
    speckles=s.math('MULTIPLY',s.math('SUBTRACT',grain,.5),.304)
    toasted=s.math('ADD',golden,speckles)
    if whole: toasted=s.math('ADD',toasted,.064)
    top=s.ramp(toasted,[(.02,'ffeab1'),(.23,'efc07c'),(.395,'db8c41'),(.505,'bf6827'),
                        (.635,'96421c'),(.73,'69230e'),(.97,'3a1508')])
    side=s.ramp(grain,[(.23,'af5f29'),(.4,'d8944b'),(.52,'edbc79'),(.71,'feeba5')])
    pockets=s.cells(2.14)
    pore=s.ramp(pockets,[(.084,.91),(.19,.31),(.232,0.)])
    crumb=s.mix(side,'7b431f',pore)
    s.set('Base Color',s.mix(s.mix(top,'6d300f',vent),crumb,skin))
    s.set('Roughness',s.ramp(broad,[(.32,.34),(.6,.55),(.72,.71)]))
    s.bump(s.math('SUBTRACT',1.,pore),.49,.81)
    s.bump(grain,.25,.61).bump(fine,.104,.61).bump(broad,.34,.49)
    return s.mat


def field(rng,n,d):
    """Varying heat transfer across a pan, sampled at millimetre scales."""
    side=max(2,int(n/d))
    return cv2.resize(rng.normal(0.,1.,(side,side)).astype('f'),(n,n),interpolation=cv2.INTER_CUBIC)


def vent_field(rng,radius,thickness):
    # Thin batter vents more water and creates rings. Thick surfaces retain
    # soft pockets, with the larger craters appearing at local steam outlets.
    scale=2.75
    n=int(2.8*radius*scale)
    escaped=np.zeros((n,n),'f')
    cavity=escaped.copy()
    count=int(radius**2*.32*10/thickness)
    for x,y,s in zip(rng.integers(0,n,(count,)),rng.integers(0,n,(count,)),rng.lognormal(-.34,.54,count)):
        if s>3.: s=3.
        d=max(1,round(s*scale))
        cv2.circle(escaped,(int(x),int(y)),d,float(rng.uniform(.21,.92)),-1)
        if d>=2 and rng.random()<.38:
            cv2.circle(cavity,(int(x),int(y)),d-1,float(rng.uniform(.13,.94)),-1)
    heat=.031*field(rng,n,21.*scale)+.022*field(rng,n,9.2*scale)+.013*field(rng,n,4.*scale)
    variation=field(rng,n,13.*scale)*.29+field(rng,n,4.1*scale)*.092
    planes=[heat,variation,cv2.GaussianBlur(escaped,(0,0),1.6),cv2.GaussianBlur(cavity,(0,0),1.12)]
    def sample(x,y):
        return [bilinear(a,x*scale+n*.5,y*scale+n*.5) for a in planes]
    return sample


def pancake(s,bed,food,mat,center,radius,thickness,doneness,layer):
    r=s.rng
    radial,t,angle,f=disk(312,92,12)
    edge=np.minimum(thickness*.4,r.uniform(2.5,4.4))
    outline=waves(r,t,[(2,4,.031),(5,8,.021),(9,16,.012),(17,31,.005),(32,83,.002)])
    outer=radius*(1.+outline)
    distance=radial*(outer-edge)+edge*np.sin(angle)
    x=center[0]+distance*np.cos(t)
    y=center[1]+distance*np.sin(t)
    prior=bed.z.copy()
    prior[~np.isfinite(prior)]=0
    if layer:
        # The stack can bend at the edges. Smooth support over the bending
        # length, then enforce non-penetration against the actual lower layer.
        span=round(5./bed.step)
        struct=cv2.getStructuringElement(cv2.MORPH_ELLIPSE,(2*span+1,2*span+1))
        lip=cv2.dilate(prior,struct)
        smooth=cv2.GaussianBlur(lip,(0,0),4.3/bed.step)-1.24
        prior=np.maximum(prior,smooth)
    base=heights(bed,x,y,prior)
    heat,variation,vapor,hole=vent_field(r,radius,thickness)(x-center[0],y-center[1])
    top=.5-.5*np.cos(angle)
    # The edge is thinner than the middle. Each vent depresses the surface.
    dome=thickness*(1.05-.29*radial**3)+variation-.93*hole
    z=base+top*dome+(1.-top)*np.maximum(0.,radial-.91)**2*53
    z+=.1
    depth_to_edge=outer-distance
    ring=np.exp(-((depth_to_edge-edge-1.7)/1.16)**2)
    band=np.exp(-((depth_to_edge-edge-.22)/1.89)**2)
    brown=doneness+heat-.27*vapor+.087*ring+.043*radial**2-.079*band
    flank=np.sin(angle)**1.55
    flank=np.clip(flank+.08*variation,0.,1.)
    geo=(np.column_stack((x,y,z)),f)
    ob=s.mesh('pancake',geo,mat,food=food)
    attribute(ob,'griddle',brown)
    attribute(ob,'flank',flank)
    attribute(ob,'steam',hole*.68)
    bed.cast(geo)


def butter(s,bed,center):
    r=s.rng
    butter=s.ingredient("Salted butter",173410,.911)
    mat=Surface('melted pat','ffe497',.24,coat=.09,scatter=3.2)
    mat.bump(mat.noise(.5),.021).bump(mat.noise(4.4),.16)
    q,t,a,f=disk(104,27,12)
    theta=r.uniform(-pi,pi)
    roundness=r.uniform(4.,9.)
    d=(np.abs(np.cos(t))**roundness+np.abs(np.sin(t))**roundness)**(-1/roundness)
    d*=q+np.sin(a)*.095+.023*q*np.cos(t*5.)
    u=r.uniform(11.,16.)*d*np.cos(t)
    v=r.uniform(10.,15.)*d*np.sin(t)
    x=center[0]+u*np.cos(theta)-v*np.sin(theta)
    y=center[1]+u*np.sin(theta)+v*np.cos(theta)
    bottom=heights(bed,x,y)
    top=bottom.max()+r.uniform(3.1,7.8)-.027*u+.012*v-.41*q*q
    z=bottom+.035+(top-bottom)*(.5-.5*np.cos(a))
    geo=(np.stack([x,y,z],-1),f)
    s.mesh('butter',geo,mat.mat,food=butter)
    bed.cast(geo)


def pancakes(s,base,kind):
    bed=dish_bed(kind,base)
    r=s.rng
    whole=bool(r.random()<.26)
    food=s.ingredient('Whole wheat pancakes' if whole else 'Pancakes',175010 if whole else 175006,r.uniform(.435,.565))
    mat=batter_surface(whole)
    count=int(r.choice((1,2,3,4),p=[.085,.45,.39,.075]))
    radius=r.uniform(60.,80.)*(1.12 if count==1 else 1.)
    thickness=r.uniform(8.6,14.8)
    browning=r.uniform(.363,.47)
    for n in range(count):
        center=r.uniform(-6.8,6.8,2)
        pancake(s,bed,food,mat,center,radius*r.uniform(.93,1.065),
                 thickness*r.uniform(.94,1.06),browning+r.normal(0,.037),n)
    if s.menu in ('classic','berries') and r.random()<.87:
        butter(s,bed,center+r.uniform(-19.,19.,2))
    sauce=pour(s,bed,center,radius) if s.menu!='shortcake' else None
    foundation=bed.z.copy()
    if s.menu=='shortcake':
        whip(s,bed,center)
    if s.menu in ('strawberry','banana','shortcake'):
        kind='banana' if s.menu=='banana' else 'strawberry'
        slices(s,bed,kind,int(r.integers(5,9)),center,radius=radius*.636,foundation=foundation)
    if s.menu in ('berries','shortcake') or (s.menu in ('strawberry','banana') and r.random()<.55):
        blue=s.ingredient("Blueberries",171711,.985)
        focus=r.uniform(-25,25,2)
        count_blue=int(r.integers(7,15 if s.menu=='shortcake' else 23))
        fruit_cluster(s,bed,'blueberry',focus,99.,count_blue,(6,9),blueberry_mat(),blue,
                      follow_surface=True,foundation=foundation)
        if s.menu=='berries' and r.random()<.48:
            red=s.ingredient("Raspberries",167755,.72)
            fruit_cluster(s,bed,'raspberry',r.uniform(-35,36,2),96.,int(r.integers(4,10)),(9,13),bramble_mat(),red,follow_surface=True,foundation=foundation)
    if s.menu=='shortcake': dust(s,bed,center*.3,radius)
    s.solver=dict(engine='flexible stack',menu=s.menu,layers=count,step_mm=bed.step,syrup=sauce)
    s.frame_width_mm=max(radius*2.64,188.)
    return float(np.percentile(bed.z[bed.z>base+6.],81))
