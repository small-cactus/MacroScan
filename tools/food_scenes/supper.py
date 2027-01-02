"""An asymmetric plated main with cooked sides, shaped in local plate coordinates."""
from math import pi,tau,cos,sin
import numpy as np
from shapes import disk,waves,heights,dish_bed,attribute,shader_attr
from vegetables import broccoli
from shaders import Surface
from implicit import Solid,value_noise
import cv2


def place_xy(x,y,center,a):
    return center[0]+x*cos(a)-y*sin(a),center[1]+x*sin(a)+y*cos(a)


def fish_skin():
    s=Surface('roast fillet','e99258',.29,coat=.14,scatter=1.52)
    cooked=shader_attr(s,'sear')
    fat=shader_attr(s,'fat')
    griddle=shader_attr(s,'grill')
    patch=s.noise(24,6,.673,stretch=(1,.66,1))
    fiber=s.noise(3.4,4,.45,stretch=(2.1,.68,.95))
    small=s.noise(.86,3)
    ridges=s.ramp(patch,[(.31,'cc6e43'),(.47,'ee875d'),(.61,'f49765'),(.81,'ffb893')])
    fresh=s.mix(ridges,'f7dbbd',fat)
    heat=s.math('ADD',s.mix(patch,fiber,.26),griddle)
    grill=s.ramp(heat,[(.24,'ffa860'),(.375,'ef7e32'),(.505,'b74e14'),(.596,'7b2b0c'),
                          (.675,'431c0c'),(.8,'241812')])
    grill=s.mix(grill,'eeb56a',s.math('MULTIPLY',fat,.27))
    spice=s.ramp(s.cells(3.44),[(.05,.98),(.109,.88),(.17,0.)])
    pigment=s.mix(fresh,s.mix(grill,'392311',spice),cooked)
    s.set('Base Color',pigment)
    s.set('Roughness',s.ramp(fiber,[(.23,.142),(.48,.211),(.69,.398)]))
    s.bump(patch,1.05).bump(fiber,.69,.82).bump(small,.23,.68).bump(spice,.46)
    return s.mat


def fillet(s,bed,center,angle):
    r=s.rng
    a,b,c=r.uniform(24.,32.),r.uniform(48.,66.),r.uniform(19.6,32.4)
    q,t,u,f=disk(344,102,31)
    x,y=np.cos(t),np.sin(t)
    # A tapered thick end, an uneven belly edge and rounded cut corners.
    exponent=r.uniform(4.6,9.6)
    squircle=(np.abs(x)**exponent+np.abs(y)**exponent)**(-1/exponent)
    seam=waves(r,t,[(2,5,.028),(6,15,.015),(17,32,.008)])
    radius=(q+.088*np.sin(u))*squircle*(1.+seam)
    dy=y*radius
    dx=x*radius
    dx*=1.+r.uniform(-.14,.14)*dy+.055*np.sin(4*dy+.9)
    dx+=.13*np.sin(dy*3.)+.033*np.cos(8*dy+.4)
    x,y=dx*a,dy*b
    px,py=place_xy(x,y,center,angle)
    bottom=heights(bed,px,py)
    dome=1.-.23*dx**2-.16*dy**2+r.uniform(-.26,.26)*dy
    dome+=.033*np.sin(y*.27+.5)+.014*np.cos(x*.81)-.05*q
    top=.5-.5*np.cos(u)
    slice_z=top*c*dome
    # Muscle bundles bend through the side into the seared upper face.
    seam=(y+.25*x+np.sqrt((x+3.)**2+9.)*.41+.34*slice_z+.52*np.sin(.21*y+.3*x))/r.uniform(6.6,9.2)
    d=np.abs((seam+.5)%1.-.5)
    fat=np.exp(-(d/.069)**2)
    split=np.exp(-(d/.052)**2)*(.45+.55*np.sin(.16*x-.2*y)**2)
    crack=split*top*(1.+.92*np.sin(.06*y+.1*x))
    grill_phase=(y+.14*x)/r.uniform(11.,18.)
    grill=np.maximum(0,np.cos(tau*grill_phase))**3*r.choice([0.,.065,.139])
    point=np.stack((x,y,slice_z),1)
    wobble=value_noise(point,3.3,r)*.41
    grill*=np.clip(.49+.34*value_noise(point,8.,r),0,1.19)
    z=bottom+.067+slice_z+top*(wobble+value_noise(point,14.,r)*.93-1.43*crack-4.3*grill)
    skin=np.clip((top-.566+.19*wobble+.112*value_noise(point,7.,r))*2.48,0.,1.)
    geo=(np.column_stack((px,py,z)),f)
    food=s.ingredient('Seared salmon fillet',171998,r.uniform(.951,1.027))
    ob=s.mesh('fillet',geo,fish_skin(),food=food)
    attribute(ob,'sear',skin)
    attribute(ob,'fat',fat)
    attribute(ob,'grill',grill)
    bed.cast(geo)
    return z.max()


def mashed(s,bed,center):
    r=s.rng
    radius=r.uniform(38.,45.)
    h=r.uniform(36.,47.)
    # Spoon-shaped scoop. Unions of soft chunks and a ragged, correlated
    # surface make the breaks independent of the parametric mesh.
    step=1.021
    field=Solid(((-61.,-61.,4.),(61.,61.,79.)),step)
    x,y,z=np.ix_(*field.coords)
    ground=heights(bed,center[0]+x,center[1]+y,
                   cv2.dilate(np.maximum(bed.z,9.),np.ones((5,5),'f')))
    ground=ground[:,:,0]
    yfactor=r.uniform(.91,1.07)
    n=np.hypot(x,y*yfactor)
    q=(z-14.)/(h-4.)
    field.value=radius*(np.sqrt((n/radius)**2+np.abs(q)**2.3)-1.)
    for _ in range(34):
        theta=r.uniform(0.,tau)
        rho=r.uniform(.14,.93)
        px=radius*rho*cos(theta)
        py=radius*rho*sin(theta)/yfactor
        z0=14.+(h-4.)*(1.-rho**2)**(1/2.3)
        rad=r.uniform(3.8,10.)
        pos=[px,py,z0-rad*r.uniform(.13,1.1)]
        field.add(pos,pos,rad,0.,r.uniform(2.,6.))
    close=np.where(np.abs(field.value)<10.)
    points=np.column_stack([c[axis] for c,axis in zip(field.coords,close)])
    rough=1.77*value_noise(points,8.,r)+.71*value_noise(points,3.8,r)
    rough+=.49*value_noise(points,1.6,r)+.26*r.normal(0.,1.,len(points))
    field.value[close]+=np.clip(rough,-5.,5.)
    field.value=np.maximum(ground[:,:,None]+.092-z,field.value)
    verts,tris=field.extract()
    verts[:,:2]+=center
    geo=(verts,tris.tolist())
    rich=r.random()<.72
    mat=Surface('mashed potatoes','eee1bb',.478,scatter=1.91,coat=.042)
    grain=mat.noise(3.72,4,.82)
    tone=mat.ramp(grain,[(.19,'cbab76'),(.436,'e9d29d'),(.556,'f4dfaf'),(.74,'fff3cb')])
    flecks=mat.ramp(mat.cells(5.3),[(.052,.87),(.081,.23),(.09,0.)])
    mat.set("Base Color",mat.mix(tone,'493526',flecks))
    mat.bump(mat.noise(15.,5,.23),1.45,.91).bump(grain,1.26,.85).bump(mat.noise(.572),.34,.851)
    food=s.ingredient('Mashed potatoes with butter' if rich else 'Mashed potatoes',168555 if rich else 170493,
                      r.uniform(.78,.938))
    s.mesh('potato',geo,mat.mat,food=food)
    bed.cast(geo)


def supper(s,base,kind):
    r=s.rng
    bed=dish_bed(kind,base,.5)
    angle=r.uniform(-pi,pi)
    mirror=r.choice([-1.,1.])
    p=place_xy(39.*mirror,-12.,(0,0),angle)
    level=fillet(s,bed,p,angle+r.uniform(-.135,.135))
    center=place_xy(-32.*mirror,-31.,(0,0),angle)
    mashed(s,bed,center)
    florets=place_xy(-20.*mirror,46.,(0,0),angle)
    broccoli(s,bed,florets,angle,int(r.integers(6,11)))
    s.frame_width_mm=241.
    s.solver=dict(engine="plate and support lattice",step_mm=bed.step)
    return float(level)
