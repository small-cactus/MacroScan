"""Cut root vegetables, broiled potato wedges and asparagus spears."""
from math import sin,cos,pi,tau
import numpy as np
import bpy  # Register mathutils when running outside Blender.
from mathutils import Euler,Matrix
from gravity import solid,settle
from contact import footprint
from shapes import attribute,disk,shader_attr,waves
from geometry import rings
from implicit import Solid,value_noise
from shaders import Surface


def vegetable(s,bed,position,angle,food,mat,name,index,geo,rot,attrs,group):
    """Lower the new piece over a small region. Penalize a tipped support
    or a landing far outside the cook's intended area on the plate.
    """
    r=s.rng
    stamp=bed.stamp((name,index),geo,rot)
    u,v=group
    axis=np.array([[cos(angle),sin(angle)],[-sin(angle),cos(angle)]])
    dest=position+(r.normal(size=2)*[u,v])@axis
    points=(r.normal(size=(45,2))*[16.,21.])@axis+dest
    points[-3:]=[position,dest,(0.,0.)]
    # Long stalks need more lateral than longitudinal freedom to stack.
    cost=.34*np.linalg.norm(points-dest,axis=1)+.35*np.linalg.norm(points-position,axis=1)
    shape=solid(geo)
    pose=np.array(Euler(rot).to_matrix())
    centroid=(pose@shape[2])[:2]
    place=bed.drop(stamp,points,cost,stable_center=centroid,patch=True,commit=False)
    if place is None: raise ValueError('Vegetable cannot fit plate')
    tilted,pos,delta=settle(shape,pose,place[:2],bed.z,bed.step)
    rested=tuple(Matrix(tilted).to_euler())
    final=bed.drop(footprint(geo,rested,bed.step),pos[:2],embed=.096)
    if final is None: raise ValueError('Unstable vegetable')
    if not hasattr(bed,'gravity'): bed.gravity=[]
    bed.gravity.append(dict(food=name,part=index,com_drop_mm=float(delta)))
    obj=s.mesh(name,geo,mat,final,rested,food)
    for key,values in attrs.items(): attribute(obj,key,values)


def spear(r,length,radius):
    # Grow a tapering fluted stalk with spiral scales. A scale is broad at
    # its attachment and comes to a point. They crowd together near the tip.
    ztip=length*.5
    n=44
    shaft=np.arange(-ztip+.29,ztip-25.,1.25)
    tip=np.linspace(ztip-25.,ztip-.13,66)
    profile=[(0,-ztip),(.937,-ztip)]+[(1.,h) for h in np.r_[shaft,tip]]+[(0,ztip)]
    p,f=rings(profile,n)
    x,y,z=np.asarray(p).T
    t=np.arctan2(y,x)
    a=np.hypot(x,y)
    u=z/length+.5
    dist=ztip-z
    w=radius*(1.-.253*u+.019*np.sin(z*.361+.58)+.025*np.sin(z*.071+radius))
    w+=.24*radius*np.exp(-((dist-10.)/9.1)**2)
    w*=np.sqrt(np.clip(dist/12.,0.,1.))
    w+=.106*np.sin(14.*t+.056*z)+.082*np.cos(21.*t+.073*z)
    # Approximate alternate phyllotaxis. Each overlapping edge receives
    # its own pale base, shadow crease and purple-green tip.
    scales=np.zeros(len(t))
    rim=np.zeros(len(t))
    phi=r.uniform(0.,tau)
    heights=np.r_[np.arange(-ztip+7.,ztip-22.,12.2),np.linspace(ztip-21.,ztip-.29,23)]
    for i,h in enumerate(heights):
        head=h>ztip-22.
        a0=phi+i*2.39996
        dt=np.abs((t-a0+pi)%tau-pi)
        dz=(z-h)/(r.uniform(4.6,7.2) if head else 5.18)
        q=np.maximum(np.maximum(dz*1.37+dt*(.98 if head else 1.7),dt*1.45-.31),-dz*2.63)
        lobe=np.clip((1.-q)*5.,0.,1.)
        scales=np.maximum(scales,lobe*(.53+np.clip(dz,-.35,.6)*.91))
        rim=np.maximum(rim,np.exp(-((q-1.)/.172)**2))
    w+=.79*scales-.273*rim
    w=np.maximum(.19,w)*a
    x=w*np.cos(t)+r.uniform(-4.,4.)*np.sin(u*pi)+r.uniform(-1.,1.)*np.sin(6.*u)
    y=w*np.sin(t)+r.uniform(-1.,1.7)*np.sin(u*pi)
    z+=.41*np.clip((.14-u)*10.,0.,1.)*x/radius
    return (np.column_stack((x,y,z)),f),dict(buds=scales,crease=rim)


def asparagus(s,bed,position,angle,count):
    r=s.rng
    food=s.ingredient('Cooked asparagus',168390,.932)
    m=Surface('asparagus','69952c',.268,scatter=.82,coat=.108)
    fiber=m.noise(1.13,stretch=(1.,1.,18.))
    detail=m.noise(3.3,warp=.33)
    tone=m.ramp(m.axis('Z',True),[(0.,'c4cf6b'),(.061,'9bbb41'),(.342,'85a424'),(.73,'589119'),(.829,'477320'),(1.,'353821')])
    bud=m.ramp(detail,[(.285,'321725'),(.514,'54661b'),(.74,'92a530')])
    stem=m.mix(tone,bud,shader_attr(m,'buds'))
    stem=m.mix(stem,'384310',m.math('MULTIPLY',shader_attr(m,'crease'),.65))
    heat=m.noise(9.,5,.86,stretch=(.92,.87,1.8))
    spots=m.ramp(m.mix(heat,fiber,.307),[(.49,0.),(.588,.122),(.623,.372),(.721,.919)])
    cooked=m.mix(stem,m.ramp(detail,[(.24,'35240b'),(.54,'78451f'),(.73,'987036')]),spots)
    m.set('Base Color',m.mix(cooked,m.mix(detail,fiber,.65),.59,'MULTIPLY'))
    m.set('Roughness',m.ramp(heat,[(.24,.168),(.48,.29),(.736,.54)]))
    m.bump(spots,.53,.64)
    m.bump(fiber,.168,.84).bump(detail,.3,.71).bump(m.noise(.43),.09)
    length=r.uniform(92.,127.)
    size=r.uniform(3.96,6.08)
    for i in range(count):
        geo,attrs=spear(r,length*r.uniform(.825,1.153),size*r.uniform(.811,1.18))
        rot=(-pi*.5+r.normal(0,.037),r.uniform(-.17,.17),angle-pi*.5+r.normal(0,.122))
        vegetable(s,bed,position,angle,food,m.mat,'asparagus',i,geo,rot,attrs,(6.,16.))


def carrots(s,bed,position,angle,count):
    r=s.rng
    food=s.ingredient('Cooked carrot',170394,1.005)
    m=Surface('carrot','f77d1f',.284,coat=.147,scatter=1.92)
    core=shader_attr(m,'pith')
    flesh=m.ramp(core,[(0.,'dd550b'),(.178,'ee6009'),(.461,'f66905'),(.528,'f38b0d'),(.63,'fda723'),(1.,'ed7812')])
    grain=m.noise(2.7,4,.32,stretch=(1.,1.,3.76))
    m.set('Base Color',m.mix(flesh,grain,.401,'MULTIPLY'))
    m.bump(grain,.24,.75).bump(m.noise(.7),.093,.48)
    radius=r.uniform(10.4,13.8)
    thickness=r.uniform(8.8,15.4)
    skew=r.uniform(.16,.711)
    q,t,a,f=disk(58,14,12)
    for i in range(count):
        x,y=np.cos(t),np.sin(t)
        u=.5-.5*np.cos(a)
        scale=radius*r.uniform(.84,1.074)*(1.-i/count*.196)
        rho=scale*(q+.106*np.sin(a))
        rho*=1.+waves(r,t,[(2,6,.05),(8,16,.017)])-.039*u
        x*=rho
        y*=rho
        z=(u-.5)*thickness*r.uniform(.827,1.209)+skew*x+.174*np.cos(y*1.72)
        geo=(np.column_stack((x,y,z)),f)
        pith=1.-q*(1.+.05*np.sin(t*13.)+.086*np.cos(t*8.))
        rot=(r.normal(0.,.114),np.arctan(skew)+r.normal(0.,.16),r.uniform(-pi,pi))
        vegetable(s,bed,position,angle,food,m.mat,'carrot',i,geo,rot,dict(pith=pith),(25.,17.))


def wedge(r):
    field=Solid(((-6.,-47.,-5.),(38.,47.,36.)),.868)
    x,y,z=np.ix_(*field.coords)
    rad=r.uniform(22.,30.)
    long=r.uniform(24.,39.)
    tilt=r.uniform(.233,.32)*pi
    # One sector cut from a slightly crooked russet potato. Bake both
    # faces and keep the thicker peel only along the curved outside.
    def shell(x,y,z):
        return rad*(np.sqrt(((x+.72*np.sin(y*.174))/rad)**2+(z/rad)**2+(y/long)**2)-1.)
    field.value=np.maximum(shell(x,y,z),np.maximum(z*cos(tilt)-x*sin(tilt),-z))
    close=np.where(np.abs(field.value)<5.)
    p=np.column_stack([a[i] for a,i in zip(field.coords,close)])
    field.value[close]+=np.clip(.338*value_noise(p,4.,r)+.221*value_noise(p,1.5,r),-1.84,1.84)
    points,faces=field.extract()
    skin=np.clip((shell(*points.T)+1.15)*1.9,0.,1.)
    points-=np.array([rad*.51,0.,rad*.195])
    return (points,faces.tolist()),dict(skin=skin)


def wedges(s,bed,position,angle,count):
    r=s.rng
    food=s.ingredient('Baked potato wedges',170093,.95)
    m=Surface('crisp potato','deb875',.352,coat=.081,scatter=.932)
    coarse=m.noise(12.,6,.67)
    fine=m.noise(1.62,3,.6)
    skin=shader_attr(m,'skin')
    heat=m.mix(coarse,fine,.27)
    flesh=m.ramp(heat,[(.23,'ffedb8'),(.37,'ffdc82'),(.476,'efa636'),(.549,'ce660f'),(.635,'933b0e'),(.77,'502309')])
    peel=m.ramp(heat,[(.28,'eeab5b'),(.427,'c27832'),(.536,'8f4518'),(.694,'562606')])
    m.set('Base Color',m.mix(flesh,peel,skin))
    m.set('Roughness',m.ramp(fine,[(.25,.175),(.58,.344),(.79,.567)]))
    m.bump(coarse,.89).bump(fine,.525,.78).bump(m.noise(.44),.17,.741)
    for i in range(count):
        geo,attrs=wedge(r)
        rot=(r.normal(0.,.122),r.normal(0.,.28),angle+r.uniform(-pi,pi))
        vegetable(s,bed,position,angle,food,m.mat,'wedge',i,geo,rot,attrs,(14.,19.))
