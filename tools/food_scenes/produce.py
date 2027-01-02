"""Solid vegetable cuts for salads, sandwiches, rice bowls and garnishes.

All shapes are closed in local millimetres. Field values live on the same
vertices as the volume and the evaluated material passes. The pitted olive
and onion have an actual open center.
"""
from math import pi,tau
import numpy as np

from geometry import ellipsoid
from gravity import solid
from implicit import value_noise
from shaders import Surface
from shapes import disk,shader_attr,waves
from salad import flesh

PRODUCE={
    'tomato':('Cherry tomatoes',170457,.956),
    'radish':('Radishes',169276,.959),
    'cucumber':('Cucumber with peel',168409,.986),
    'onion':('Red onion',170000,.974),
    'olive':('Black olives',169094,1.026),
    'feta':('Feta',173420,1.073),
    'crouton':('Seasoned croutons',172752,.238),
}


def cut_face(r,rad,t,count):
    """Flesh, gel sacs and pale kernels in a transverse cut."""
    fork=t+waves(r,t,[(1,2,.074),(3,6,.021)])+.17*rad
    angle=tau/count
    d=(fork+angle*.5)%angle-angle*.5
    span=rad*np.sin(d)
    length=rad*np.cos(d)
    inner=r.uniform(.097,.153)
    outer=r.uniform(.635,.786)
    half=(outer-inner)/2
    w=r.uniform(.172,.257)
    width=w*np.clip((length+.08)*2.41,0.,1.)**.619
    core=np.exp(-(rad/(inner*1.16))**2)
    sac=((length-half-inner)/half)**2+(span/np.maximum(.005,width))**2
    cavity=np.clip(3.63*(1.09-sac),0.,1.)
    seeds=np.zeros_like(rad)
    for k in range(count):
        zone=abs((fork-angle*k+pi)%tau-pi)<angle*.5
        for side in (-1,1):
            for station in np.linspace(.272,.565,3):
                a,b=station+r.uniform(-.046,.031),side*r.uniform(.031,.132)
                slope=r.uniform(-.44,.18)*side
                off=span-b-slope*(length-a)
                u=((length-a)/r.uniform(.07,.131))**2+(off/r.uniform(.032,.061))**2
                seeds=np.maximum(seeds,np.exp(-u)*zone)
    return cavity,np.clip(1.8*seeds*cavity,0.,1.),core


def section(r,kind):
    tomato=kind=='tomato'
    radish=kind=='radish'
    q,t,a,faces=disk(68,23 if not radish else 11,6,paired_faces=True)
    phase=r.uniform(-pi,pi)
    surface=waves(r,t,[(2,3,.026),(4,9,.013),(10,18,.004)])
    radius=r.uniform(*{'tomato':(9.8,15.),'radish':(10.,17.),'cucumber':(13.6,19.5)}[kind])
    height=radius*r.uniform(.85,1.24) if tomato else r.uniform(*((1.85,3.53) if radish else (3.6,7.27)))
    top=.5-.5*np.cos(a)
    # A hemispherical half or two knife faces joined through a
    # convex fillet. Wavy radial scaling preserves their order.
    half=np.where(a==0.,np.sin(1.41*q)/np.sin(1.41),q) if tomato else q
    rad=(half+.018*np.sin(a))*(1.+surface)
    x=radius*rad*np.cos(t)
    y=radius*rad*np.sin(t)*r.uniform(.937,1.081)
    if tomato:
        z=np.where(a==0.,-height*np.cos(1.41*q),-.16*height*(1.-top))
    else:
        z=height*(top-.5)
    z+=r.uniform(-.099,.119)*x+r.uniform(-.069,.071)*y
    p=np.column_stack([x,y,z])
    fibers=value_noise(p,2.37,r)
    if radish:
        gel=kernel=heart=np.zeros_like(q)
    else:
        gel,kernel,heart=cut_face(r,q,t,int(r.choice([2,2,3])) if tomato else 3)
    if tomato:
        gel*=top
        kernel*=top
        heart*=top
        wall=np.maximum(1.-top,np.clip((q-.965)*18.,0.,1.))
        p[:,2]+=top*(.256*kernel-.461*gel+.072*fibers)*np.clip(7.*(1.-q),0.,1.)
    else:
        wall=np.clip((q-.946)*18.,0.,1.)
        margin=np.clip(q*9.-7.6,0.,1.)
        wall=np.maximum(wall,np.sin(a)**.67)
        wall=np.maximum(wall,.32*margin*abs(np.cos(t*7.+phase)))
        p[:,2]+=(2.*top-1.)*(.083*kernel-.118*gel+.044*fibers)*(1.-margin)
    return (p,faces),dict(pericarp=wall,locule=gel,pip=kernel,heart=heart)


def root_material(kind):
    red=kind=='radish'
    s=Surface(kind,'eff2d7',.289,scatter=1.38,coat=.13)
    rind=shader_attr(s,'pericarp')
    strands=s.noise(1.124,3,.216,stretch=(1.,1.,3.61))
    speck=s.noise(.32,3)
    stripes=s.noise(4.15,3,.31,stretch=(1.,1.,9.64))
    skin=s.ramp(stripes,[(.19,'741031'),(.5,'cc0a37'),(.79,'f24f77')] if red else
                         [(.161,'091709'),(.491,'25451b'),(.88,'819b34')])
    fruit=s.ramp(strands,[(.23,'efd5d8'),(.68,'fffef4')] if red else [(.23,'bad56e'),(.68,'eff5cf')])
    if not red:
        region=shader_attr(s,'locule')
        seed=shader_attr(s,'pip')
        pulp=s.ramp(strands,[(.16,'818e38'),(.652,'bbce67'),(.843,'daeb9e')])
        fruit=s.mix(s.mix(fruit,pulp,region),'f4edb5',seed)
        s.bump(seed,.231,.53)
        s.set('Roughness',s.ramp(region,[(0.,.31),(.92,.136)]))
    s.set('Base Color',s.mix(fruit,skin,rind)).set('Coat IOR',1.333)
    s.bump(strands,.042).bump(speck,.034)
    return s.transmit_shadows((.551,.503,.383) if red else (.329,.512,.21),translucent=.22).mat


def ribbon(r):
    """One torn curved layer of a red onion, including both cut ends."""
    n,m=46,18
    u,t=np.meshgrid(np.linspace(-.5,.5,n),np.arange(m)*tau/m,indexing='ij')
    radius=r.uniform(15.,30.)
    angle=u*r.uniform(1.3,4.194)
    root=r.uniform(.73,1.67)
    thick=r.uniform(.774,1.779)
    phase=r.uniform(0,tau)
    z=thick*np.sign(np.sin(t))*np.abs(np.sin(t))**.395*(1.+.264*u)
    radial=radius-root*np.sign(np.cos(t))*np.abs(np.cos(t))**.67+.102*z
    x=radial*np.sin(angle)
    y=radius-radial*np.cos(angle)
    z+=1.346*np.sin(angle*1.417+phase)+.19*np.sin(5.31*angle)
    v=np.stack([x,y,z],2).reshape(-1,3)
    v-=v.mean(0)
    faces=[]
    for i in range(n-1):
        j=i*m
        for k in range(m):
            a,b=j+k,j+(k+1)%m
            faces.extend([(a,b,b+m),(a,b+m,a+m)])
    # The end caps lie in their own radial planes.
    faces.extend([tuple(range(m-1,-1,-1)),tuple(range(m*(n-1),n*m))])
    return (v,faces),dict(purple=np.clip(-2.*np.cos(t)+.49*np.sin(5.23*angle+phase),0.,1.).ravel())


def onion_material():
    s=Surface('red onion','ebd6ec',.203,scatter=1.697,coat=.151)
    strands=s.noise(1.5,3,.29,stretch=(4.,.57,1.18))
    purple=s.ramp(strands,[(.17,'5b1533'),(.559,'a02255'),(.83,'e889ab')])
    pale=s.ramp(strands,[(.18,'c98ab6'),(.561,'f3d6e8'),(.7,'fffaf2')])
    s.set('Base Color',s.mix(pale,purple,shader_attr(s,'purple')))
    s.bump(strands,.116,.434)
    return s.transmit_shadows((.571,.289,.452),translucent=.292).mat


def olive(r):
    """A brined, pitted drupe. Join the two open ends through the bore."""
    m,n=32,36
    a=r.uniform(7.2,9.7)
    h=r.uniform(8.7,12.8)
    hole=a*r.uniform(.327,.451)
    k=np.linspace(-1.21,1.18,m)
    radius=a*np.cos(k)
    bore=np.minimum(radius[[0,-1]],hole)
    z=h*np.sin(k)
    radius=np.r_[radius,bore[1]*.86,hole*.674,hole*.718,bore[0]*.83]
    z=np.r_[z,z[-1]-.12,h*.59,-h*.57,z[0]+.11]
    t=np.arange(n)[None,:]*tau/n
    radius=radius[:,None]*(1.+waves(r,t,[(2,5,.031),(6,18,.009)]))
    v=np.stack([radius*np.cos(t),radius*np.sin(t),np.broadcast_to(z[:,None],radius.shape)],2)
    v=v.reshape(-1,3)
    i=np.arange(len(v))
    j=np.where(i%n==n-1,i+1-n,i+1)
    u,w=(i+n)%len(i),(j+n)%len(i)
    return (v,np.vstack((np.stack([i,j,w],1),np.stack([i,w,u],1)))),{}


def cube(r,kind):
    """Knife-cut curd or toasted bread with spalled corners."""
    p,faces=ellipsoid((1.,1.,1.),34)
    p=np.asarray(p)
    crouton=kind=='crouton'
    size=r.uniform(5.43,9.11) if crouton else r.uniform(3.72,7.08)
    power=r.uniform(.183,.427)
    v=np.sign(p)*np.power(np.abs(p),power)
    v*=size*r.uniform(.71,1.22,3)
    bump=.096*value_noise(v,4.31,r)+.054*value_noise(v,1.37,r)
    v*=np.clip(1.+bump,.68,1.27)[:,None]
    # Surface remnant from a browned crust or a torn face.
    face=int(r.integers(3))
    z=r.choice([-1,1])*v[:,face]
    edge=np.clip((z/size-.45)*2.+r.uniform(-1.,.15),0.,1.)
    return (v,faces),dict(edge=edge)


def morsel_material(kind):
    olive=kind=='olive'
    cheese=kind=='feta'
    s=Surface(kind,'a26216',.19 if olive else .499,scatter=1.4 if cheese else .29,coat=.44 if olive else .044)
    field=s.noise(4.1,4,.42)
    flakes=s.noise(.92,3,.24)
    pores=s.cells(.61 if cheese else 1.68)
    eyes=s.ramp(pores,[(.159,1.),(.231,.61),(.296,0.)])
    if olive:
        color=s.ramp(field,[(.226,'0c0908'),(.549,'241712'),(.85,'4e3427')])
        s.bump(flakes,.118).bump(field,.294)
    else:
        crust=shader_attr(s,'edge')
        if cheese:
            color=s.ramp(field,[(.23,'d1b382'),(.442,'f4ebd8'),(.72,'fffbfa')])
            color=s.mix(color,'c9ad91',s.math('MULTIPLY',eyes,.242))
        else:
            burnt=s.ramp(field,[(.243,'57220b'),(.48,'9c410f'),(.821,'d18429')])
            center=s.ramp(s.mix(field,flakes,.39),[(.226,'a65920'),(.494,'e3a857'),(.731,'f4d590')])
            color=s.mix(center,burnt,crust)
            herb=s.ramp(flakes,[(.156,.718),(.288,0.)])
            color=s.mix(color,'40300b',herb)
            color=s.mix(color,'631f02',s.math('MULTIPLY',eyes,.682))
        s.bump(field,.31).bump(flakes,.207,.682).bump(s.math('SUBTRACT',1.,eyes),.381,.71)
    s.set('Base Color',color)
    return s.mat


def make(r,kind):
    if kind not in PRODUCE: raise ValueError('Unknown garnish')
    if kind in ('feta','crouton'): geo,values=cube(r,kind)
    elif kind=='olive': geo,values=olive(r)
    elif kind=='onion': geo,values=ribbon(r)
    else: geo,values=section(r,kind)
    return solid(geo),values


def material(kind):
    if kind not in PRODUCE: raise ValueError('Unknown garnish')
    if kind=='tomato': return flesh()
    if kind=='onion': return onion_material()
    if kind in ('cucumber','radish'): return root_material(kind)
    return morsel_material(kind)
