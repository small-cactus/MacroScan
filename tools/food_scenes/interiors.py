"""Full scale domestic rooms, distant counters and physical light sources."""
import numpy as np
import bpy

from geometry import rings
from shaders import Surface,mottled
from tableware import wood,stone

SETTINGS=('counter','island','table','nook')
LIGHTS=('window','sunlit','pendant','evening')


def plaster(r):
    paint=Surface('plaster',r.choice(['d7cbbb','c0bbb3','d4dedc','f5f3ea','a6b4a4','838d89']),.88)
    return paint.bump(paint.noise(2.3,3),.24).mat


def granite(r):
    warm=r.random()<.5
    s=Surface('granite','e1d8c9',.29,coat=.12)
    grain=s.noise(r.uniform(3.,8.),5,.68)
    fine=s.noise(1.9,2,.46)
    pigment=s.ramp(s.mix(grain,fine,.21),
        [(.29,'201b17'),(.413,'453d34'),(.44,'a59183'),(.525,'cec4ae'),(.606,'e7e3d7'),(.69,'968a78')] if warm else
        [(.29,'292727'),(.395,'606162'),(.423,'acaa9f'),(.49,'d5cfc4'),(.61,'e7e7e2'),(.7,'b6adaa')])
    s.set('Base Color',pigment)
    s.set('Roughness',s.ramp(grain,[(.32,.32),(.6,.2)]))
    return s.bump(fine,.016).mat


def shaker(s,r,back,finish,slab,metal):
    """Kitchen run. back is the front face of the rear wall."""
    if back>1000:
        s.block('rear counter',(3400,630,45),(0,back-315,-22.5),slab,3)
    door=r.choice([0,1])
    for x in range(-1800,1801,450):
        s.block('wall unit',(447,320,865),(x,back-162,1008),finish,1.6)
        for i in (-1,1):
            s.block('cabinet door',(222,21,861),(x+112.5*i,back-333,1008),finish,1.5)
            if door:
                for j in (-1,1):
                    s.block('face trim',(33,8,857),(x+i*112.5+j*93,back-346,1008),finish,1.5)
                    s.block('face trim',(156,8,36),(x+i*112.5,back-346,1008+j*410),finish,1.5)
            s.block('pull',(7,11,143),(x+i*29,back-374,697),metal,3)
            for j in (0,1):
                s.block('post',(6,26,6),(x+i*29,back-359,638+j*118),metal,1.5)
        s.block('plinth',(452,535,81),(x,back-272,-859),finish)
        s.block('base unit',(448,590,787),(x,back-295,-433),finish,1)
        for z,h in [(-120,142),(-339,290),(-659,339)]:
            s.block('drawer',(445,19,h),(x,back-600,z),finish,2)
            s.block('pull',(127,32,10),(x,back-625,z+22),metal,3.)
    grout=Surface('grout',r.choice(['dddaca','ccc6bb','696d6a']),.89).mat
    style=str(r.choice(['plaster','slab','square','running bond']))
    if style=='plaster': return style
    s.block('splash guard',(3570,21.3,604),(0,back-10.65,300),grout)
    s.block('back seal',(3280.,5.,5.),(0.,back-22.,1.9),grout,2.2)
    if style=='slab':
        s.block('background slab',(3570,10,587),(0,back-18,293),slab,1.)
    else:
        tile=Surface('tile',r.choice(['e8e8e2','ced2ca','76918b','c4b599','46545b']),.17,coat=.31)
        tile.bump(tile.noise(39.,3),.47)
        pitch=197 if style=='running bond' else 98
        for row in range(6):
            for x in range(-1840,1800,pitch):
                shift=(row%2)*98.5 if pitch==197 else 0.
                s.block('tile',(pitch-2,9,96),(x+shift,back-18,49+row*98),
                        tile.mat,1.5,(r.normal(0,.002),0,r.normal(0,.003)))
    return style


def stovetop(s,back,metal,r):
    range_x=r.choice([-1,1])*r.uniform(785,925)
    stove=Surface('stove glass','202126',.14,coat=.32).mat
    s.block('hob',(610,490,9),(range_x,back-320,4.5),stove,4)
    for x in (-143,143):
        for y in (-121,121):
            center=(range_x+x,back-320+y,9.)
            radius=r.uniform(67.,104.)
            s.mesh('burner',rings([(0,0),(radius,0),(radius,.38),(radius-1.9,.38),(radius-2,.01),(0,.01)],65),metal,center)
    if r.random()<.63:
        x,y=range_x-143,back-439
        s.mesh('saucepan',rings([(0,0),(75,0),(85,2),(91,13),(94,98),(96,99),
            (96,101),(92,101),(90,98),(88,17),(81,7),(0,7)]),metal,(x,y,9.4))
        s.block('pan handle',(28,180,18),(x,y+175,81),stove,7)
    return range_x


def chair(s,x,y,timber):
    s.block('seat',(410,400,34),(x,y,-296),timber,16)
    for side in (-1,1):
        s.block('upright',(32,36,934),(x+side*181,y+180,-266),timber,6,(-.088,0,0))
        s.block('leg',(33,33,418),(x+side*181,y-166,-512),timber,4)
    for z in (121,48,-25):
        s.block('slat',(363,23,57),(x,y+206+z*.09,z),timber,6,(-.088,0,0))


def booth(s,r,mat):
    fabric=mottled('upholstery',r.choice([['773a1e','813920','a45b3e'],['22352f','304536','385643'],
                  ['4b3e2e','837058','9a886c']]),68.,1.6,.33,.63)
    s.block('bench',(2970,486,225),(0,675,-370),fabric,37)
    for x in range(-1600,1600,201):
        s.block('seat back',(200,109,768),(x,876,89),fabric,23,(-.131,0,0))
    s.block('bench ledge',(3400,127,71),(0,940,496),mat,10)


def window(s,r,side,finish,off):
    """Four-pane opening with movable daylight source behind the sash."""
    x=side*1360.
    bottom=r.uniform(42,228.)
    width=r.uniform(860,1640)
    top=r.uniform(1370,1610)
    y=off
    for center,height in (((bottom-980)*.5,980+bottom),((1870+top)*.5,1870-top)):
        s.block('wall below sill',(104,5100,height),(x,0,center),finish,3.)
    for sign in (-1,1):
        s.block('window reveal',(104,2160,top-bottom),(x,y+sign*(width*.5+1080),.5*(bottom+top)),finish,2.)
    frame=Surface('window frame',r.choice(['272a2b','e0d9ca','eae9df']),.42).mat
    pane=r.choice([0.,.29,-.19])
    for position in (-.5,pane,.5):
        s.block('mullion',(47,36,top-bottom),(x,y+position*width,(bottom+top)*.5),frame,2)
    for z in (bottom,(bottom+top)*.46,top):
        s.block('sash',(51,width,35),(x,y,z),frame,2)
    s.block('sill',(201,width+104,37),(x-side*44,y,bottom),frame,5)
    return x,y,width,bottom,top


def lighting(s,r,mood,setting,back,opening):
    x,y,w,b,t=opening
    side=np.sign(x)
    scene=bpy.context.scene
    night=mood in ('evening','pendant')
    scene.world.node_tree.nodes['Background'].inputs[1].default_value=.026 if night else .18
    emissive=Surface('sky beyond panes','d9e7eb',.88)
    emissive.set('Emission Color',(.69,.83,1.,1.)).set('Emission Strength',.06 if night else 4.1)
    s.block('outside light',(16,w*1.6,2100),(x*1.35,y,740),emissive.mat)
    at=(0,0,27)
    sky=dict(xyz=(x*1.058,y,r.uniform(707,1056)),at=at,width=w*.93,height=(t-b)*.92,
             watts=r.uniform(205.,411.)*(.023 if night else 1.),rgb=(.814,.904,1.))
    s.light(**sky)
    fixtures=[sky]
    if mood=='sunlit':
        aim=(x*1.047,y+r.uniform(-.23,.21)*w,r.uniform(b+190.,t-160.))
        sunlight=dict(xyz=aim,at=at,width=r.uniform(13.,41.),height=26.,
                      watts=r.uniform(248.,690.),rgb=(1.,.823,.61))
        s.light(**sunlight)
        fixtures.append(sunlight)
    if night or r.random()<.37:
        disc=r.uniform(120.,316.)
        pos=(r.uniform(-462.,443.),r.uniform(-376,150),r.uniform(740.,1300.))
        watts=r.uniform(23.,83.)*(.23 if mood=='evening' else 1.)
        pendant=dict(xyz=pos,at=at,width=disc,height=disc,watts=watts,rgb=(1.,.712,.449))
        lamp=s.light(**pendant)
        lamp.data.shape='DISK'
        fixtures.append(dict(**pendant,shape='disk'))
    if setting=='counter':
        strip=dict(xyz=(r.uniform(-381.,381.),back-216,539),at=at,width=945,height=18.,
                   watts=r.uniform(1.4,7.4) if night else .86,rgb=(1.,.808,.632))
        s.light(**strip)
        fixtures.append(strip)
    if mood=='evening' and setting!='counter':
        bounce=dict(xyz=(-side*490.,373.,531.),at=at,width=395.,height=260.,
                    watts=r.uniform(3.,9.),rgb=(1.,.62,.32))
        s.light(**bounce)
        fixtures.append(bounce)
    return dict(illuminant=mood,fixtures=fixtures)


def room(s,seed,setting=None,light=None,*,hob=False):
    architecture=np.random.default_rng([seed,666])
    lamps=np.random.default_rng([seed,671])
    r=architecture
    default_setting=str(r.choice(SETTINGS,p=[.36,.29,.235,.115]))
    default_light=str(lamps.choice(LIGHTS,p=[.45,.16,.19,.2]))
    setting=setting or ('counter' if hob else default_setting)
    mood=light or default_light
    timber=wood(r.random()<.48,r)
    slab=stone(r.choice([['afb0a8','e4e2dd','fffefa'],['302f2e','474545','706d69']]),r)
    metal=Surface('brushed steel','a9a6a4',.25,metal=.94).mat
    wall=plaster(r)
    case=Surface('enamel',r.choice(['d2cfb9','dddeda','556252','223338','1d2227']),.38).mat
    top=timber if setting in ('table','nook') else [timber,slab,granite(r)][r.choice(3,p=[.2,.59,.21])]
    near=setting=='counter'
    back=453 if near else 2190
    s.block('rear wall',(3400,50,2960),(0,back+25,450),wall)
    s.block('opposite wall',(3400,44,2960),(0,-2300,450),wall)
    s.block('floor',(4800,5200,50),(0,0,-925 if near or setting=='island' else -775),timber)
    s.block('ceiling',(4800,5100,60),(0,0,1770),wall)
    side=int(lamps.choice([-1,1]))
    s.block('solid wall',(36,5050,2920),(-side*1390,0,442),wall)
    opening=window(s,lamps,side,wall,lamps.uniform(-360,147))
    if hob:
        from cookware import surface
        active=surface(s,near)
    s.rear=None
    if setting=='nook':
        booth(s,r,timber)
        guard='booth'
    else:
        guard=shaker(s,r,back,case,slab,metal)
        stove=active if hob and near else stovetop(s,back,metal,r)
        s.rear=dict(wall_y_mm=back,hob_x_mm=stove,guard=guard)
    if near:
        # Keep the rear run behind the meal and leave space for its rim.
        width,depth,center=2630,840,back-420
    else:
        if setting=='island':
            width,depth,center=2240,1020,-47
            s.block('island base',(2070,896,881),(0,center,-476),case,7)
        else:
            width,depth,center=1840,944,-28
            for i in (-1,1):
                for j in (-1,1):
                    s.block('table leg',(68,68,710),(i*837,j*355+center,-394),timber,4)
            if setting=='table':
                for j in (-1,1): chair(s,j*r.uniform(271,450),584,timber)
    s.block("counter",(width,depth,39),(0,center,-19.5),top,4)
    s.furnishings=np.random.default_rng([seed,680])
    return dict(setting=setting,rear=s.rear,surface=top.name,backsplash=guard,window=opening,
                **(dict(cookware=s.cookware) if hob else {}),**lighting(s,lamps,mood,setting,back,opening))
