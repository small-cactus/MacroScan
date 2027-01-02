"""Induction and table scenes for a multi-serving pan, in millimetres."""
from math import cos,sin,pi
import numpy as np

from hardware import Fixture,finish,cubic
from geometry import rings
from shaders import Surface
from tabletop import Footprint


INNER=[(0.,12.),(91.,12.),(99.,12.6),(104.,14.),(109.,16.5),(115.,21.),
       (120.,26.5),(126.,35.),(134.,48.),(138.,55.)]


def well(radius):
    return np.interp(radius,*np.asarray(INNER).T)


def trivet(s,r):
    cork=Surface('pressed cork','a86732',.723)
    pulp=cork.noise(3.9,5,.6)
    inclusions=cork.cells(2.5,edges=True)
    cork.set('Base Color',cork.ramp(cork.mix(pulp,inclusions,.54),[
        (.16,'693612'),(.245,'a4632e'),(.416,'cc904e'),(.571,'ecd1a3')]))
    cork.bump(inclusions,.128,.4).bump(pulp,.17)
    s.mesh('cork trivet',rings([(0,0),(117,0),(119,2),(119,5),(117,7),(0,7)],128),cork.mat)


def glass():
    m=Surface('black glass','141517',.16,coat=.34)
    haze=m.noise(65.,3,.25)
    rubbed=m.noise(21.,4,.639,stretch=(.34,1.,1.))
    scratches=m.noise(.58,3,.4,stretch=(25,1,1))
    stains=m.ramp(m.cells(13.),[(.01,.81),(.068,.584),(.13,0.)])
    dull=m.mix(haze,rubbed,.4)
    value=m.ramp(dull,[(.233,.049),(.509,.112),(.731,.257)])
    m.set('Roughness',m.mix(value,(.389,)*4,stains))
    m.set('Coat Roughness',m.ramp(dull,[(.19,.066),(.846,.272)]))
    m.set('Base Color',m.mix('111115','605750',m.math('MULTIPLY',stains,.17)))
    m.bump(stains,.035,.23).bump(scratches,.007,.13)
    return m.mat


def band(s,x,y,r,w,mat):
    # A printed ring above the enamel. No solid disc under the pan.
    profile=[(r-w,7.003),(r,7.003),(r,7.018),(r-w,7.018),(r-w,7.003)]
    s.mesh('zone markings',rings(profile,159),mat,(x,y,0),smooth=False)


def keys(s,x,y,mat,r):
    power=int(r.integers(1,7))
    led=Surface('seven segment','4e0904',.17)
    led.set('Emission Color',(1.,.022,.004,1.)).set('Emission Strength',1.39)
    indicator=led.mat
    for sign in (-1,1):
        s.block('capacitive key',(11.,1.6,.03),(x+27.*sign,y,7.016),mat)
    s.block('capacitive key',(1.6,11.,.03),(x+27.,y,7.016),mat)
    for i,(u,v) in enumerate([(0,9),(5,4.6),(5,-4.6),(0,-9),(-5,-4.6),(-5,4.6),(0,0)]):
        if i not in [[1,2],[0,1,6,4,3],[0,1,6,2,3],[1,6,5,2],
                     [0,5,6,2,3],[0,5,6,4,2,3]][power-1]: continue
        w,h=(1.7,7.3) if u else (8.1,1.7)
        s.block('power digit',(w,h,.03),(x+u+.071*v,y+v,7.017),indicator)
    return power


def burner(s,r):
    sign=s.cookware['side']
    x=-153.*sign
    y=106.
    steel,case,plastic,trim=finish(r)
    plate=glass()
    marking=Surface('silver ink','9a999c',.229,metal=.24).mat
    s.block('hob frame',(650.,581.,4.3),(x,y,2.15),steel,2.1)
    s.block('induction glass',(648.,579.,3.3),(x,y,5.35),plate,1.59)
    inset=r.random()<.621
    for dx,dy,radius in [(0.,0.,115.),(0.,256.,91.),(2*x,0.,88.),(2*x,256.,112.)]:
        band(s,dx,dy,radius,r.uniform(.96,1.61),marking)
        if inset:
            band(s,dx,dy,radius-4.,.56,marking)
        for rotation in (0,pi/2):
            if dx or dy:
                s.block('zone center',(24,1.48,.03),(dx,dy,7.016),marking,rotation=(0.,0.,rotation))
    s.cookware['power']=keys(s,x*.827,-149.,marking,r)
    s.cookware['hob_bounds_mm']=[x,y,650.,581.]
    if r.random()<.58:
        other=Fixture(s,Footprint(2*x,256.,100.,100.,r.uniform(-.311,.311)),'saucepan',7.039)
        outer=steel if r.random()<.63 else case
        other.lathe('pot',[(0.,0),(73.,0),(80,1.1),(87.,7),(91.,15),(94.,101),(96.,102),
                            (97.,104),(95.,106),(92.,104),(88.,17),(82.,10),(74.,7),(0.,7)],outer)
        other.lathe('lid',[(0.,100.),(88.,100.),(92.,105.),(92.,108.),(78.,114.),
                          (57,119),(29,122),(0,123)],steel)
        other.disc('handle',17.3,16.,plastic,(0.,0.,121.))
        other.disc('knob',25.,8.,plastic,(0.,0.,134.),fillet=2.)
        other.block('grip',(152.,25.,15.),(-159.*sign,0.,75.),plastic,6.)
    return x


def surface(s,active):
    r=np.random.default_rng([s.seed,3651])
    side=int(r.choice([-1,1]))
    angle=r.uniform(-.353,.113)
    s.cookware=dict(side=side,angle_rad=angle if side>0 else pi-angle,active=active)
    if active: return burner(s,r)
    trivet(s,r)


def frying_surface(r):
    dark=r.random()<.766
    colors=['161519','28282c','46454b'] if dark else ['62564c','a19078','e7dccc']
    m=Surface('stippled nonstick',colors[1],.43,metal=.172,coat=.174)
    spots=m.cells(r.uniform(1.72,3.82))
    fleck=m.ramp(spots,[(.031,.72),(.094,.542),(.142,.0)])
    dry=m.noise(.981,4,.22)
    oil=m.noise(12.,6,.4)
    wet=m.ramp(oil,[(.403,1.),(.509,.624),(.633,.032)])
    diffuse=m.ramp(dry,[(.221,colors[0]),(.59,colors[1]),(.814,colors[2])])
    m.set('Base Color',m.mix(diffuse,'b8b9b6' if dark else '442615',fleck))
    m.set('Roughness',m.ramp(m.mix(dry,wet,.39),[(.17,.61),(.847,.182)]))
    m.set('Coat Weight',m.math('MULTIPLY',wet,.37))
    m.bump(dry,.041,.27).bump(fleck,.073,.311).bump(oil,.079,.39)
    return m.mat


def pan(s):
    r=s.furnishings
    mat=frying_surface(r)
    steel,paint,black,trim=finish(r)
    profile=[(0.,7.),(94.,7.),(99.,7.4),(106.,10.),(112.,13.6),
             (118.,18.3),(124.,24.5),(130.,33.),(138.,46.),(142.,53.),
             (142.,55.),(141.,56.),(139.,56.),*INNER[::-1]]
    s.support.append(s.mesh('skillet',rings(profile,224),mat))
    s.mesh('rolled edge',rings([(141.96,53.7),(142.3,53.92),(142.34,54.82),(141.6,55.81),
             (140.5,56.34),(139.1,56.21),(138.42,55.52),(139.,55.25),(141.,54.91)],224),steel)
    a=s.cookware['angle_rad']
    h=Fixture(s,Footprint(0.,0.,142.,142.,a),'pan')
    for side in (-1,1):
        y=side*14.3
        # The shank penetrates the wall. The cap sits inside the well.
        h.disc('rivet',5.63,7.7,steel,(123.3,y,36.1),1.67,ry=2.14)
        path=cubic((129.,y,34.),(136.,y,44.),(157.,side*12.,57.),(183.,side*7.,61.))
        h.tube('yoke',path,5.7,steel,21)
    points=cubic((166.,0.,57.),(209.,0.,69.),(249.,0.,71.),(305.,0.,85.),43)
    p=np.linspace(0.,1.,len(points))
    rad=np.interp(p,[0.,.016,.108,.213,.38,.749,.88,.974,1.],[.46,.86,.93,1.,.88,1.,1.12,1.,.39])
    grip=steel if r.random()<.31 else black
    h.tube('grip',points,rad[:,None]*np.array([[18.,11.3]]),grip,27)
    t=np.linspace(-1.6,1.6,46)
    end=np.stack([297.+24.*np.cos(t),11.7*np.sin(t),83.+5.*np.cos(t)],1)
    h.tube('hanging loop',end,3.,steel)
    return INNER[0][1]


def settings(r,config,density):
    if density=='clear': return {}
    sign=config['side']
    # Reserve both the entire hob and the pan handle, including its loop.
    reserved=[Footprint(0.,0.,143.,143.,0.),Footprint(227.*sign,-46.,101.,85.,0.)]
    if config['active']:
        x,y,w,h=config['hob_bounds_mm']
        reserved.append(Footprint(x,y,w/2,h/2,0.))
    slots={}
    if density=='shared':
        slots['guest']=Footprint(sign*r.uniform(324.,401.),r.uniform(195.,243.),136.,136.,0.)
    keys={'flatware':(58.,125.5)} if density=='place' else {}
    if density in ('busy','shared'):
        keys.update(mill=(28.5,28.5),jar=(49.5,49.5),cloth=(55.5,119.5),glass=(43.,43.))
    for key,(w,h) in keys.items():
        for _ in range(103):
            at=Footprint(sign*r.uniform(224.,451.),r.uniform(32.,323.),w,h,r.uniform(-.255,.255))
            if at.extent(np.eye(2))[1]+at.y>391.: continue
            if any(at.overlaps(b,9.) for b in (*reserved,*slots.values())): continue
            slots[key]=at
            break
    return slots
