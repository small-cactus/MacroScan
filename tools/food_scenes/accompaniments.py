"""Small uncounted food portions in their own physical place settings."""
from math import pi,cos,sin
import numpy as np
from geometry import rings
from shaders import Surface
from shapes import disk,shader_attr,attribute,waves


def citrus(s,slot,r,lemon=False):
    """A fruit split across the segments. The pith and skin are one
    shell, separate from the juice-bearing interior and its nutrition.
    """
    radius=r.uniform(26.,32.) if lemon else r.uniform(31.,42.)
    h=radius*(r.uniform(1.16,1.36) if lemon else r.uniform(.91,1.12))
    skin=r.uniform(2.46,4.55)
    pulp=radius-skin
    off=r.uniform(-pi,pi)
    d=1.57 if lemon else .87
    squash=r.uniform(.96,1.01)
    def warp(x,y,z,t):
        f=1.+.014*cos(t*4.+.037*z+off)+.009*sin(t*9.+off)
        return f*x,squash*f*y,z
    def arc(a,b):
        return [(0.,-b)]+[(a*sin(t),-b*cos(t)) for t in np.linspace(0.,pi*.5,39)[1:]]
    shell=arc(radius,h)+arc(pulp,h-skin*d)[::-1]
    rind=Surface('Citrus peel','fac217',.381,scatter=1.53,coat=.035)
    pigment=rind.noise(6.4,4,.51)
    oils=rind.cells(1.02)
    pores=rind.ramp(oils,[(.061,.96),(.179,.51),(.23,0.)])
    tones=['c3940c','f0be04','ffda30','ffe585'] if lemon else ['c74703','eb6c02','f9930c','ffb72b']
    orange=rind.ramp(pigment,list(zip((.26,.423,.58,.77),tones)))
    color=rind.mix(orange,'843e04',rind.math('MULTIPLY',pores,.26))
    rim=rind.ramp(rind.axis('Z',True),[(.971,0.),(.992,.95)])
    rind.set('Base Color',rind.mix(color,'ffefc4',rim))
    rind.bump(rind.math('SUBTRACT',1.,pores),.212,.89).bump(pigment,.49,.56)
    rind.bump(rind.noise(.349),.091,.65)
    label='Lemon' if lemon else 'Orange'
    peel=s.ingredient(label+' peel',167749 if lemon else 169103,.651,target=False)
    flesh=s.ingredient(label,167746 if lemon else 169097,.972,target=False)
    origin=slot.point(0,0,6.+h)
    ob=s.mesh('peel',rings(shell,152,warp),rind.mat,origin,slot.orientation,peel)
    ob.data.polygons.foreach_set('use_smooth',np.repeat(
        np.arange(len(shell)-1)!=38,152))
    profile=arc(pulp-.057,h-skin*d-.058)+[(q,0.) for q in np.linspace(pulp-.25,.15,70)]+[(0.,0.)]
    p,f=rings(profile,169,warp)
    points=np.array(p)
    x,y,z=points.T
    t=np.arctan2(y/squash,x)
    u=np.hypot(x,y/squash)/pulp
    # A single offset for each segment junction, tapering to the core.
    n=int(r.integers(9,13))
    grooves=np.sort(r.uniform(-.101,.101,n)+2*pi*np.arange(n)/n)
    center=r.uniform(-.033,.033,2)*pulp
    dist=np.hypot(x-center[0],y-center[1])
    direction=np.arctan2(y-center[1],x-center[0])
    bend=.61*np.sin(u[:,None]*4.3+grooves*7.)+.137*np.sin(24.*u[:,None]+grooves*5.2)
    delta=np.angle(np.exp(1j*(direction[:,None]+off-grooves)))
    nearest=np.abs(delta*dist[:,None]+bend).min(axis=1)
    lining=.864*np.exp(-((nearest+.11*np.sin(u*22.))/.366)**2)
    core=np.clip((.102+.018*np.sin(direction*6)-dist/pulp)*22.,0.,1.)
    membranes=np.maximum.reduce([lining,core,np.clip((u-.933)*16.,0.,1.)])
    mask=(z>-.001)*np.clip(14.*u,0.,1.)*np.clip((.982-u)*20.,0.,1.)
    points[:,2]+=(.262*membranes+.143*np.sin(x*.69+y*1.62)+.115*np.cos(2.5*y))*mask
    fruit=Surface('Orange segments','e9760f',.239,scatter=3.36,coat=.168)
    texture=fruit.noise(1.36,4,.93)
    wet=fruit.noise(6.1,4,.91)
    vesicles=fruit.cells(.94,edges=True)
    fibers=fruit.ramp(vesicles,[(.012,.52),(.122,0.)])
    tint=['d89e00','f3c321','ffe576','fff0b7'] if lemon else ['b33c02','ee6707','fe9214','ffc74d']
    juice=fruit.ramp(fruit.mix(texture,wet,.4),list(zip((.25,.425,.589,.796),tint)))
    fiber=fruit.mix(juice,'ffd49b',fibers)
    opacity=fruit.ramp(texture,[(.29,.329),(.49,.685),(.84,1.)])
    fruit.set('Base Color',fruit.mix(fiber,'fff0bf',fruit.math('MULTIPLY',opacity,shader_attr(fruit,'segment'))))
    fruit.bump(texture,.254,.61).bump(vesicles,.25,.76).bump(wet,.39)
    piece=s.mesh('citrus',(points,f),fruit.mat,origin,slot.orientation,flesh)
    attribute(piece,'segment',membranes)
    return label.lower()


def roll(s,slot,r):
    """A scored whole dinner roll. The surface splits along the cut in the crust."""
    q,t,a,faces=disk(152,48,22)
    size=r.uniform(36.,43.)
    rho=q*.69+.31*np.sin(a)
    spread=waves(r,t,[(2,4,.034),(5,8,.012),(10,19,.006)])
    x=size*rho*(1.+spread)*np.cos(t)
    y=size*r.uniform(.74,.966)*rho*(1.+spread)*np.sin(t)
    cut=y-.18*x-3.2*np.sin(x*.096)
    line=np.exp(-.5*(cut/3.)**2)*np.clip((.85-np.abs(x)/size)*6.,0.,1.)
    ledge=np.exp(-.5*((np.abs(cut)-5.)/2.3)**2)*np.maximum(0.,1.-np.abs(x/size))
    rise=.5-.5*np.cos(a)
    z=.46*q**5+rise*(r.uniform(34.,43.)-11.8*rho**2-6.12*line+3.7*ledge+.91*np.sin(.32*y+.27*x))
    m=Surface('Egg wash','a85711',.399,scatter=.815,coat=.037)
    crust=m.noise(6.54,5,.81)
    flour=m.noise(1.58,2,.57)
    v=m.mix(crust,m.noise(21.),.45)
    amber=m.ramp(v,[(.235,'50260a'),(.433,'90400c'),(.594,'cb681c'),(.761,'e29831')])
    scored=m.ramp(flour,[(.24,'9e5314'),(.42,'e1a048'),(.681,'ffeca6')])
    surface=m.mix(amber,scored,shader_attr(m,'score'))
    m.set('Base Color',m.mix(surface,'ffe3aa',m.ramp(flour,[(.58,0.),(.71,.33),(.82,.84)])))
    m.bump(flour,.394,.61).bump(crust,.961,.78).bump(m.noise(.662,3),.257,.62)
    dough=s.ingredient('Dinner roll',175027,r.uniform(.259,.371),target=False)
    ob=s.mesh('roll',(np.column_stack((x,y,z)),faces),m.mat,slot.point(0,0,6.),
              (0.,0.,r.uniform(-pi,pi)),dough)
    attribute(ob,'score',np.minimum(1.,line*1.47))
    return 'roll'


def dip(s,slot,r,options):
    """A ramekin. The full portion belongs to a nearby diner."""
    name=str(r.choice(options))
    fdc,density,tones,shine,transmission={
        'ketchup':(168556,1.145,('630a06','a41a07','c6260c'),.19,.038),
        'jam':(169641,1.307,('350311','820c21','bf172a'),.18,.237),
        'maple syrup':(169661,1.326,('281106','461f07','6e2c0b'),.083,.318),
        'salsa':(174524,1.024,('632114','b12a10','e95919'),.193,.046),
    }[name]
    steel=r.random()<.574
    m=Surface('Sauce cup',r.choice(('e3e0db','cdc8bc')) if steel else r.choice(('fffdf4','181817')),
              .262 if steel else .17,metal=.99 if steel else 0.)
    m.bump(m.noise(4.3,stretch=(1.,1.,.08)),.031,.52)
    wall=1.35 if steel else 3.41
    profile=[(0,1.4),(20,1.4),(21.7,0.),(23.,0.),(24.2,1.),(24.9,4.),(31.,29.),
        (31.9,29.8),(32.8,30.9),(32.12,31.68),(31.,31.83),(31.-wall,30.78),
        (31.-wall,29.),(24.9-wall,4.),(23.-wall,2.64),(0.,2.64)]
    s.mesh('dipping cup',rings(profile),m.mat,slot.point(0,0,0))
    h=r.uniform(14.,27.)
    radius=24.9-wall+(h-4.)*(6.1/25.)-.124
    profile=[(0,2.681),(22.67-wall,2.681),(24.72-wall,4.03),(radius,h),
             (radius-.12,h+.48),(radius-.51,h+.49),(radius-1.1,h+.15)]
    profile+=[(u,h) for u in np.linspace(radius-1.34,.325,43)]+[(0.,h)]
    v,f=rings(profile,128)
    vertices=np.array(v)
    x,y,z=vertices.T
    u=np.hypot(x,y)
    t=np.arctan2(y,x)
    soft=np.minimum(np.clip((radius-1.4-u)/4.,0.,1.),np.clip(z-h+1.,0.,1.))
    if name!='maple syrup':
        z+=soft*(2.1*np.exp(-u**2/112)+np.minimum(1.,.23*u)*(
            1.43*np.sin(.51*u+t)+.218*np.sin(1.316*x+.75*y)))
    sauce=Surface(name,tones[1],shine,coat=.129,scatter=.98,transmission=transmission)
    n=sauce.noise(3.,5,.89)
    sauce.set('Base Color',sauce.ramp(n,list(zip((.25,.49,.78),tones))))
    if name!='maple syrup':
        sauce.bump(n,.18 if name=='ketchup' else 1.18,.71).bump(sauce.noise(.861),.211)
    fill=s.ingredient(name.capitalize(),fdc,density,target=False)
    s.mesh('condiment',(vertices,f),sauce.mat,slot.point(0,0,0),slot.orientation,fill)
    return name
