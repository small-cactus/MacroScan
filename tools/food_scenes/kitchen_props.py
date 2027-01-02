"""Procedural counter clutter. These fixtures never contribute to meal mass."""
from math import pi,sin,cos,tau
import numpy as np
from hardware import Fixture,cubic,finish
from geometry import rings,ellipsoid
from shaders import Surface,mottled
from tableware import wood


def kettle(o,r,materials):
    steel,shell,black,trim=materials
    if r.random()<.39: shell=steel
    for turn in np.arange(4)*.5*pi+.78:
        o.disc('foot',9.,3.,black,(67*cos(turn),67*sin(turn),0.))
    o.disc('base',88.,17.,black,(0.,0.,2.8),3.,112)
    o.disc('trim',87.7,4.,steel,(0.,0.,13.1),.42,112)
    o.lathe('body',[(0.,19.6),(77.,19.6),(83.,21.),(87.,25.),(88.,31.),(88.,49.),
        (87.,84.),(84.,118.),(81.,140.),(74.,166.),(66.,186.),(64.,188.),(63.,191.),
        (62.,192.),(60.,192.),(59.,186.),(0.,180.)],shell,n=128)
    o.disc('hinge',12.,21.,trim,(-56.,0.,182.5),2.)
    o.disc('rim',63.82,4.2,steel,(0.,0.,187.),1.9,128)
    o.disc('gasket',59.6,3.7,black,(0.,0.,190.7),1.5,128)
    o.lathe('lid',[(0,194),(57,194),(58,195),(56,198),(44,203),(26,206),(0,207)],trim)
    o.disc('knob base',11.,9.,steel,(0.,0.,206.1),2.)
    o.disc('knob',22.,15.,trim,(0.,0.,214.9),5.)
    # Rounded spout with an exposed dark mouth and a rolled pouring lip.
    station=[(68,132,13,12),(81,149,19,22),(94,164,21,22),(109,181,17,17),
             (122,191,14,12),(127,197,13,10)]
    v,f=[],[]
    for inside in (False,True):
        for x,z,a,b in station[::(-1 if inside else 1)]:
            i=len(v)
            for j in range(48):
                t=tau*j/48.
                v.append((x+(a-1.72*inside)*cos(t),(b-1.72*inside)*sin(t),z+2.7*cos(t)))
                if i:
                    k=i+j
                    l=i+(j+1)%48
                    f.append((k-48,l-48,l,k))
    o.mesh('spout',(v,f),steel)
    o.mesh('mouth',ellipsoid((12.,10.,1.4),32),black,(122.,0.,190.9),ry=-.23)
    handle=np.vstack([cubic((-62,0,166),(-110,0,180),(-128,0,166),(-129,0,140)),
        cubic((-129,0,140),(-133,0,89),(-141,0,53),(-79,0,51))[1:]])
    grip=14.+2.6*np.sin(np.linspace(1.,4.,len(handle)))**2
    o.tube('handle',handle,np.stack([grip*.851,grip],axis=1),trim,24)
    switch=Surface('translucent switch','30668a',.23,transmission=.35).mat
    o.block('switch',(41.,19.,7.),(-103.,0.,28.),switch,3.4,ry=.12)
    # A water-level gauge follows the curvature of the enamel.
    station=np.array([(0.,-87.82,58.),(0.,-86.73,89.),(0.,-84.,118.),(0.,-81.,140.)])
    o.tube('gauge',station,[[10.,2.4]],black)
    for i in range(9):
        z=62.+9.*i
        y=np.interp(z,station[:,2],station[:,1])
        o.block('scale tick',(3 if i%2 else 7,.52,.87),(-2,y-2.22,z),steel,.22)


def toaster(o,r,materials):
    steel,shell,black,trim=materials
    if r.random()<.33: shell=steel
    for x in (-97.,97.):
        for y in (-51.,51.):
            o.disc('foot',11.,7.,black,(x,y,0.),1.6)
    o.block('bottom',(245,145,25),(0,0,16.),black,11)
    o.block('casing',(266.,162.,151.),(0,0,88.),shell,32)
    o.block('chrome belt',(257.,156.,8.),(0,0,27.5),steel,3.6)
    o.block('tray',(213.,121.,7.),(0,0,163.),steel,3.1)
    for sy in (-1.,1.):
        # Raised stamped borders and a shallow recess with guard wires.
        y=26.*sy
        o.block('opening',(171,34.3,1.2),(0.,y,166.5),black,.43)
        for k in (-1,1):
            o.block('slot lip',(173.,1.91,2.18),(0,y+k*17.,167.06),steel,.91)
            o.block('slot end',(1.91,32.6,2.18),(86.*k,y,167.06),steel,.91)
            o.block('rack',(163.,1.3,1.2),(0.,y+k*9.7,167.27),steel,.53)
            for x in range(-69,70,23):
                o.block('wire',(1.1,6.6,1.1),(x,y+k*12.,167.52),steel,.51)
    o.block('lever channel',(3.,8.,78.),(132.6,0.,105.),black,1.4)
    o.block('lever',(25.,5.,5.),(144.,0.,134.),steel,1.3)
    o.block('tab',(24.,34.,13.),(154.,0.,132.),trim,6.)
    o.disc('dial ring',24.,4.,steel,(69.,-80.8,75.),1.4,rx=pi*.5)
    o.disc('dial',20.,17.,trim,(69.,-84.7,75.),2.5,rx=pi*.5)
    a=r.uniform(-1.2,.94)
    for t in np.linspace(-2.26,2.26,13):
        o.block('dial mark',(1.83,1.4,4.2),(69+30.*sin(t),-81.,75+30.*cos(t)),black,.6,ry=t)
    o.block('setting',(1.9,1.2,9.),(69+13.*sin(a),-101.6,75+13.*cos(a)),steel,.5,ry=a)
    for j in range(3):
        x=-95.+j*25.
        o.disc('button bezel',9.2,3.,steel,(x,-80.86,57.),1.,rx=pi*.5)
        o.disc('button',7.2,4.,trim,(x,-83.66,57.),1.,rx=pi*.5)
        o.disc('indicator',1.8,2.,black,(x,-80.9,75.),.68,rx=pi*.5)
    # Tactile heater, defrost and cancel markings on the three keys.
    ink=black if trim.node_tree.nodes['Principled BSDF'].inputs['Base Color'].default_value[0]>.4 else steel
    for j in (-1.,0.,1.):
        t=np.linspace(-3.4,3.4,21)
        o.tube('heater mark',np.column_stack((-95.+2.4*j+.62*np.sin(t*1.13),
               np.full_like(t,-87.65),57.+t)),.39,ink,6)
    for x,angles in ((-70.,(0.,pi/3,2.*pi/3)),(-45.,(pi/4,3.*pi/4))):
        for a in angles:
            o.tube('button mark',[(x+k*sin(a),-87.7,57.+k*cos(a)) for k in (-4.4,4.4)],.44,ink,6)
    o.block('tray lip',(111.,5.,6.),(-37,-78,22.),black,2.3)

def towel(o,r,materials):
    steel,shell,black,trim=materials
    dowel=wood(r.random()<.38,r) if r.random()<.5 else steel
    o.disc('plinth',76.,9.,dowel,(0.,0.,0.),2.5,96)
    o.disc('post',11.,295.,dowel,(0.,0.,8.9),4.)
    o.disc('grip',17.,18.,dowel,(0.,0.,293.),5.2)
    base=str(r.choice(['efece4','f8f8f5','e6ddd1']))
    paper=Surface('absorbent tissue',base,.79,scatter=.284)
    grain=paper.noise(.57,3)
    dots=paper.cells(3.62)
    pattern=paper.ramp(dots,[(.01,.03),(.18,.48),(.35,.91)])
    paper.set('Base Color',paper.mix('c9c7bd',base,paper.mix(grain,pattern,.73)))
    paper.bump(pattern,.315).bump(grain,.063)
    h=279.
    R=r.uniform(39.,65.)
    tube=mottled('cardboard',['805431','b18b60','bf9c75'],2.5,.47,.026,.77)
    o.lathe('cardboard core',[(0,9.),(20.,9.),(20.,h),(18.,h),(18.,9.4),(0,9.4)],tube)
    o.lathe('roll',[(0.,9.),(R-1.,9.),(R,10.),(R,h-.2),(R-.76,h+.62),
                     (21.,h+.34),(20.,h),(20.,9.3),(0.,9.3)],paper.mat,n=128)
    # The last sheet opens along the direction of winding, with a
    # perforated edge and a little warping across its unsupported end.
    v,f=[],[]
    start=r.uniform(-2.2,-.74)
    e=r.uniform(.81,1.7)
    for j,t in enumerate(np.linspace(0.,1.,109)):
        edge=.73*sin(t*157.)+1.43*sin(t*25.)+r.uniform(-.58,.58)
        for i,u in enumerate(np.linspace(0.,1.,36)):
            a=start-(e+edge/R)*u
            z=(9.+(h-9.)*t)+.43*u*sin(a+9.*t)
            radius=R+.073+u**5*(14.+2.45*sin(8.*t+a)+1.41*cos(17.5*t))+.84*u**2*sin(a-9*t)
            v.append((radius*cos(a),radius*sin(a),z))
            if j*i>0:
                k=len(v)-1
                f.append((k-37,k-1,k,k-36))
    sheet=o.mesh('loose sheet',(v,f),paper.mat)
    sheet.modifiers.new('paper','SOLIDIFY').thickness=.000181


def planter(o,r,materials):
    """Non-meal potted plant. Leaves droop with radius from the crown."""
    ceramic=mottled('planter',r.choice([['8b4730','bb704c','d6946d'],
            ['dad4c5','e4dfd4','eceadf'],['292e2e','444f50','4e5f5b']]),23.,.79,.16,.53)
    o.lathe('saucer',[(0.,0.),(53.,0.),(57.,1.),(59.,4.),(62.,14.),(61.,16.),
                     (58.,16.),(55.,8.),(51.,4.),(0.,4.)],ceramic)
    o.lathe('pot',[(0,4.),(44.,4.),(48.,7.),(58.,88.),(61.,89.),(62.,92.),
                  (62.,106.),(61.,109.),(57.,110.),(55.,108.),(53.,80.),(0,70.)],ceramic)
    soil=mottled('potting soil',['130e0c','372419','5d4837'],3.7,.96,.97,.87)
    o.disc('soil',54.,9.,soil,(0.,0.,90.),1.)
    stem=Surface('green stem','73983c',.49,scatter=.3).mat
    green=[]
    for low,high in [('152a05','397023'),('183709','548229'),('455c16','8da847')]:
        leaf=Surface('foliage',low,.39,coat=.065)
        veins=leaf.ramp(leaf.cells(3.2,edges=True),[(.0,.66),(.039,.01)])
        field=leaf.noise(5.3,3,.32)
        leaf.set('Base Color',leaf.mix(leaf.ramp(field,[(.16,low),(.8,high)]),'b6bc54',veins))
        leaf.bump(field,.26).bump(veins,.045)
        leaf.transmit_shadows((.08,.21,.024),translucent=.27)
        green.append(leaf.mat)
    books=[([],[]) for _ in green]
    phase=r.uniform(0.,tau)
    for i in range(int(r.integers(12,20))):
        angle=i*2.39996+phase+r.uniform(-.21,.21)
        height=r.uniform(55.,166.)
        reach=r.uniform(22.,52.)
        axis=np.array([cos(angle),sin(angle),0.])
        up=np.array([0.,0.,1.])
        p=axis*r.uniform(3.,21.)+up*96.
        tip=axis*reach+up*(99.+height)
        path=cubic(p,p+up*.37*height,tip-axis*18.-up*height*.33,tip,count=26)
        o.tube('stem',path,np.linspace(1.263,.57,len(path)),stem,7)
        for j in range(5):
            center=path[5*j+5]
            for sign in (-1.,1.):
                turn=angle+j*pi*.5+sign*1.53+r.uniform(-.36,.36)
                front=np.array([cos(turn),sin(turn),0.])
                right=np.cross(up,front)
                length=r.uniform(24.,48.)*(1.-.28*(j==4))
                width=length*r.uniform(.238,.362)
                curl=r.uniform(.07,.395)
                bend=r.uniform(.28,.89)
                lean=r.uniform(-.43,.43)
                level=int(np.clip(r.normal(.463+.28*j,.816),0.,2.))
                v,f=books[level]
                for ix,t in enumerate(np.linspace(0.,1.,14)):
                    side=width*sin(t*pi)**.814*(1.+.14*cos(t*pi))+.12
                    for iy,q in enumerate(np.linspace(-1.,1.,7)):
                        a=center+front*t*length+right*side*q
                        z=length*(t*bend-t*t*(.73*bend+curl))+side*(lean*q-.312*q*q-.068*abs(q))
                        v.append(a+up*z)
                        if ix*iy:
                            k=len(v)-1
                            f.append((k-8,k-1,k,k-7))
    for mat,geo in zip(green,books):
        if geo[0]: o.mesh('leaves',geo,mat)


def outlet(o,r,materials):
    steel,_,black,_=materials
    color=Surface('socket plate',r.choice(['ebeae4','e2ddd1','e9e4d5','272729']),.334).mat
    o.block('bezel',(70.,6.,114.),(0,-3.,0.),color,2.9)
    o.block('shadow reveal',(36.,3.,73.),(0.,-5.,0.),black,1.49)
    o.block('receptacle',(34.9,4.3,71.7),(0.,-6.,0.),color,1.8)
    for i in (-1.,1.):
        for j in (-1.,1.):
            o.block('slot',(2.,1.1,7.8-.973*j),(j*6.4,-8.,i*18.+3.),black,.5)
        o.disc('ground',2.54,.89,black,(0.,-8.,i*18.-8.),rx=pi*.5)
        o.disc('screw',2.62,.8,steel,(0.,-5.8,i*48.),rx=pi*.5)
        o.block('screw head',(.52,.49,3.9),(0.,-6.53,i*48.),black,.21,ry=r.uniform(-pi,pi))


# Half extents in appliance coordinates. Include the gap behind a plugged
# appliance in the occupied area so a guest plate never meets a cord.
BOUNDS={'kettle':(150.,92.),'toaster':(169.,103.),'planter':(110.,110.),'towel':(86.,86.)}


def arrange(r,back,stove,slots,density):
    from tabletop import Footprint
    if density=='clear' and back<1000: return {}
    busy=density in ('busy','shared')
    count=int(r.integers(2 if busy else 1,5)) if r.random()<.921 else 0
    occupied=[Footprint(stove,back-320.,310.,261.,0.),*slots.values()]
    if abs(stove)<315.:
        occupied[0]=Footprint(stove,106.,325.,290.5,0.)
        occupied.append(Footprint(-np.sign(stove)*227.,-46.,101.,85.,0.))
    occupied.append(Footprint(0.,0.,185.,142.,0.))
    items={}
    for k in r.permutation(list(BOUNDS.keys()))[:count]:
        w,h=BOUNDS[k]
        for j in range(130):
            x=r.uniform(-365.,365.) if j<27 and len(items)<2 else r.uniform(-1120.,1120.)
            if j>66: x=r.uniform(-1184.,1184.)
            angle=r.uniform(-.177,.177)
            box=Footprint(x,0.,w,h,angle)
            dx,dy=box.extent(np.eye(2))
            if abs(x)+dx>1281.: continue
            gap=r.uniform(52.,71.) if k in ('kettle','toaster') else r.uniform(9.,29.)
            box.y=back-24.-gap-dy
            height=dy+.5*gap
            reserve=Footprint(x,back-24.-height,dx,height,0.)
            if any(reserve.overlaps(other,7.) for other in occupied): continue
            occupied.append(reserve)
            items[str(k)]=box
            break
    return items


def power(o,kind,slot,materials):
    black=materials[2]
    o.block('plug',(22.6,24.,22.8),(0.,-20.,-18.),black,5.2)
    o.disc('strain relief',5.3,16.,black,(0.,-28.,-18.),rx=pi*.5)
    for y in [-33.,-36.,-39.]:
        o.disc('strain relief rib',5.8,1.9,black,(0.,y,-18.),rx=pi*.5)
    # The cable exits normal to the socket and falls to the slab. The
    # middle runs behind the rear feet, then turns up into the base.
    low=2.807-o.height
    a=cubic((0.,-41.,-18.),(0.,-56.,-20.),(.24,-38.,low+25.),(-19.,-36.,low))
    px,py,_=slot.point(0.,83. if kind=='kettle' else 71.,0.)
    x,y=px-o.slot.x,py-o.slot.y
    b=cubic(a[-1],(-54.,-33.,low),(x+28.,-11.,low),(x,-27.,low))
    c=cubic(b[-1],(x-13.,-35.,low),(x,-40.,low+9.),(x,y,low+9.))
    o.tube('cord',np.vstack((a,b[1:],c[1:])),2.8,black)


def stage(s,seed,space,slots,density):
    from tabletop import Footprint
    if not space: return {}
    back=space['wall_y_mm']
    decor=arrange(np.random.default_rng([seed,2251]),back,space['hob_x_mm'],slots,density)
    r=np.random.default_rng([seed,51515])
    materials=finish(r)
    records={}
    rear=back-{'plaster':0.,'slab':23.}.get(space['guard'],22.55)
    for name,box in decor.items():
        obj=Fixture(s,box,name)
        {'kettle':kettle,'planter':planter,'toaster':toaster,'towel':towel}[name](obj,r,materials)
        item=dict(vars(box))
        records[name]=item
        if name in ('toaster','kettle'):
            x=box.x+r.uniform(-76.,76.)
            wall=Footprint(x,rear,35.,4.,0.)
            o=Fixture(s,wall,name+' receptacle',r.uniform(147.,212.))
            outlet(o,r,materials)
            power(o,name,box,materials)
            item['power_mm']=[x,rear,o.height]
    return records
