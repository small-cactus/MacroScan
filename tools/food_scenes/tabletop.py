"""Place settings and incidental food. All dimensions in millimetres."""
from dataclasses import dataclass
from math import pi,tau,sin,cos
import numpy as np
from geometry import Scene,rings
from shaders import Surface,mottled
from tableware import wood

CONTEXTS=('clear','place','busy','shared')


@dataclass
class Footprint:
    x:float
    y:float
    half_w:float
    half_h:float
    angle:float

    def axes(self):
        c,s=cos(self.angle),sin(self.angle)
        return np.array([[c,s],[-s,c]])

    def extent(self,axes):
        return abs(axes@self.axes().T)@np.array((self.half_w,self.half_h))

    def overlaps(self,b,gap=3.):
        axes=np.vstack((self.axes(),b.axes()))
        delta=abs(axes@np.array([self.x-b.x,self.y-b.y]))
        return np.all(delta < self.extent(axes)+b.extent(axes)+gap)

    def point(self,x,y,z):
        return (self.x+x*cos(self.angle)-y*sin(self.angle),self.y+x*sin(self.angle)+y*cos(self.angle),z)

    @property
    def orientation(self):
        return (0,0,self.angle)


def layout(r,kind,context):
    bounds={'plate':(136,136),'bowl':(102,102),'board':(185,142)}[kind]
    main=Footprint(0.,0.,*bounds,0.)
    objects={'meal':main}
    if context=='clear': return {}
    sign=int(r.choice([-1,1]))
    if context=='shared':
        # The second place setting may sit across the table or obliquely
        # beside the main dish. Bound the round plate by an axis-aligned box.
        far=bounds[1]+136.+r.uniform(5.,19.)
        if far<=292. and r.random()<.76:
            gx=sign*r.uniform(0.,157.)
            gy=far
        else:
            gx=sign*(bounds[0]+136.+r.uniform(8.,16.))
            gy=r.uniform(60.,236.)
        objects['guest']=Footprint(gx,gy,136.,136.,0.)
    def place(name,w,h,where):
        for _ in range(50):
            a=r.uniform(-.21,.21)
            if where=='side':
                x=sign*(bounds[0]+w/2+r.uniform(6,36))
                y=r.uniform(-65.,21.)
            elif where=='near':
                x=-sign*r.uniform(61.,bounds[0]+95.)
                y=r.uniform(bounds[1]+h/2+2,bounds[1]+h/2+77.)
            else:
                x=r.uniform(-365,365)
                y=r.uniform(118,355)
            obj=Footprint(x,y,w*.5,h*.5,a)
            dx,dy=obj.extent(np.eye(2))
            if abs(x)+dx>=445 or abs(y)+dy>=383: continue
            if not any(obj.overlaps(other) for other in objects.values()):
                objects[name]=obj
                break
    if r.random()<.82: place('flatware',116,251,'side')
    if r.random()<.92: place('drink',126,102,'near')
    if context=='busy':
        place('fruit',137,137,'rear')
        for key in r.permutation(['mill','jar','glass','cloth','caddy'])[:r.integers(2,6)]:
            dims={'mill':(57,57),'jar':(99,99),'glass':(86,86),'cloth':(111,239),'caddy':(110,110)}
            place(str(key),*dims[key],'rear')
    elif r.random()<.36: place('fruit',137,137,'rear')
    del objects['meal']
    return objects


def porcelain(r):
    mat=Surface('cup glaze',r.choice(['f4f1df','c89d82','5d6762','282d33','4a7d7c','f6f5f2']),.22,coat=.33)
    n=mat.noise(3.6)
    mat.set('Roughness',mat.ramp(n,[(.25,.136),(.67,.304)]))
    return mat.bump(n,.029).mat


def drink(s,slot,r,tumbler=False):
    if tumbler:
        radius=r.uniform(31.,39.)
        height=r.uniform(98.,148.)
        wall=2.5
        mat=Surface('tumbler','ffffff',.069,transmission=.993)
        mat.set('IOR',1.51).transmit_shadows((.902,.941,.929))
        mat=mat.mat
        content=str(r.choice(['juice','water','milk']))
    else:
        radius=r.uniform(36.,45.)
        height=r.uniform(73.,106.)
        wall=r.uniform(3.,5.)
        mat=porcelain(r)
        content=str(r.choice(['tea','coffee','coffee','coffee','milk']))
    inner=radius-wall
    origin=slot.point(0 if tumbler else -14,0,0)
    profile=[(0,1.7),(radius-11.,1.7),(radius-10.,0),(radius-7.,0),
             (radius-4.,2.),(radius-3.,6.),(radius-2.,12.),
             (radius,height-3.),(radius,height-1.),(radius-.94,height),
             (inner+1.,height),(inner,height-1.5),(inner,height-4.),
             (inner-1.8,14.),(inner-2.8,11.),(inner-6.,8.),(0,8.)]
    s.mesh('tumbler' if tumbler else 'cup',rings(profile,128),mat,origin)
    if not tumbler:
        p,f=[],[]
        # Cross-sections along a flattened oval handle.
        for i in range(57):
            t=pi*(i/56-.5)*1.11
            for k in range(18):
                u=tau*k/18
                x=radius-1.+(27.+5.1*cos(u))*cos(t)
                z=.526*height+(.311*height+5.*cos(u))*sin(t)
                p.append((x,7.1*sin(u),z))
                if i:
                    a=i*18+k
                    b=i*18+(k+1)%18
                    f.append((a-18,b-18,b,a))
        s.mesh('cup handle',(p,f),mat,origin,slot.orientation)
    h=height-r.uniform(9.,23.)
    q=inner-1.8*(height-4.-h)/(height-18.)-.061
    profile=[(0,8.01),(inner-6.2,8.01),(inner-3.,11.1),(inner-1.9,14.1),
             (q,h+1.18),(q-.3,h+.56),(q-1.6,h+.09),(q-4.,h),(0,h)]
    fdc,density,base,transmission={
        'juice':(169098,1.044,'ef9227',.15),
        'coffee':(171890,1.005,'2a1306',.032),
        'tea':(174155,1.,'7d390f',.22),
        'milk':(171265,1.031,'f4f1dc',.01),
        'water':(175103,.998,'f4fcfd',.995),
    }[content]
    liq=Surface(content,base,.126,coat=.19,transmission=transmission)
    liq.set('IOR',1.339)
    if content=='water': liq.transmit_shadows((.956,.976,.992))
    if content=='coffee':
        crema=liq.ramp(liq.noise(6.9,5,1.3),[(.34,'321a0d'),(.55,'835330'),(.76,'c69769')])
        x,y=[liq.math("MULTIPLY",liq.axis(c),1000.) for c in 'XY']
        radial=liq.math("SQRT",liq.math('ADD',liq.math('MULTIPLY',x,x),liq.math('MULTIPLY',y,y)))
        edge=liq.math('DIVIDE',liq.math('MULTIPLY_ADD',liq.noise(11,5,.75),6.,radial),q+3.)
        liq.set("Base Color",liq.mix(base,crema,liq.ramp(edge,[(.81,0.),(.94,.26),(.986,.9)])))
    liq.bump(liq.noise(11.),.029)
    food=s.ingredient(content.capitalize(),fdc,density,target=False)
    s.mesh(content,rings(profile,128),liq.mat,origin,food=food)
    return content


def apple(s,slot,r):
    # A small serving plate. The woody stem is a separate non-food component.
    center=slot.point(0,0,0)
    s.mesh('side plate',rings([(0,2),(38,2),(40,0),(44,0),(46,3),(65,11),(66,13),
           (65,14),(60,12),(49,7),(42,6),(0,6)],96),porcelain(r),center)
    a=r.uniform(32.,42.)
    b=r.uniform(.83,1.08)*a
    def warp(x,y,z,t):
        scale=1.+.041*cos(5*t+.4*z)+.014*sin(2*t+1.4)
        return x*scale,y*scale,z+.05*abs(z/b)**4*cos(5*t)*x
    p=[(0,-.63),(.12,-.72),(.21,-.84),(.33,-.87),(.47,-.85),(.65,-.73),
       (.8,-.53),(.93,-.27),(.99,.08),(1,.23),(.962,.44),(.866,.61),(.76,.765),
       (.64,.85),(.53,.867),(.4,.844),(.24,.74),(.125,.54),(.07,.49),(0,.48)]
    v,f=rings([(a*q,b*h) for q,h in p],96,warp)
    h=6.-min(v0[2] for v0 in v)
    mat=Surface('waxy peel','a93613',.34,coat=.127,scatter=.91)
    band=mat.noise(12.,detail=5,stretch=(1,1,5),warp=.64)
    blotch=mat.noise(61,4,.6)
    tones=r.choice([['541414','901b0c','c74123','edbe60'],['597314','819224','b6bd31','cfd076']])
    paint=mat.ramp(mat.mix(band,blotch,.59),list(zip((.24,.42,.53,.71),tones)))
    dots=mat.ramp(mat.cells(2.5),[(0,.72),(.082,.52),(.121,0.)])
    mat.set('Base Color',mat.mix(paint,'f6ce89',dots))
    mat.bump(mat.noise(2.),.077)
    food=s.ingredient('Apple',171688,.84,target=False)
    s.mesh('apple',(v,f),mat.mat,slot.point(0,0,h),food=food)
    stem=mottled('stem',['3a210e','78502d','927449'],1.3,.51,.15,.63)
    s.mesh('stem',rings([(0,0),(1.8,0),(1.6,4),(1.25,19),(1.73,22),(0,23)],15),
           stem,slot.point(0,0,h+b*.46),(.09,.21,.33))


def napkin(s,slot,r):
    # A hemmed linen with intersecting warp and weft and a slightly curled fold.
    linen=Surface('linen',r.choice(['b0a991','3c4c50','e7dfce','c8c3b8','66423b','ebe5d6']),.84)
    linen.set('Sheen Weight',.21)
    m=linen.math
    x,y=[m('MULTIPLY',linen.axis(c),12300) for c in 'XY']
    fiber=m('MULTIPLY',m('SINE',x),m('SINE',y))
    linen.bump(fiber,.063).bump(linen.noise(.81),.21).bump(linen.noise(42.,stretch=(.4,2.6,1)),1.3)
    phase=r.uniform(-pi,pi)
    crinkle=r.uniform(.34,1.27)
    for k in range(3):
        p,f=[],[]
        for j in range(59):
            for i in range(32):
                x=(i/31.-.5)*103.
                y=(j/58.-.5)*232.
                z=1.+k*1.53+.29*sin(.084*y+phase)
                z+=crinkle*((x/55)**4+(y/121)**4)*(1.36+.93*sin(.25*x+.03*y))
                z+=2.75*(abs(x)/53)**5*(k*.45+.5)*(.8+.67*sin(.146*y+phase))
                p.append((x+.73*sin(.04*y+k)+k*.96,y+.84*sin(.06*x+phase)-k*.53,z))
                if i and j:
                    n=j*32+i
                    f.append((n-33,n-32,n,n-1))
        sheet=s.mesh('folded linen',(p,f),linen.mat,slot.point(0,0,0),slot.orientation)
        mod=sheet.modifiers.new("weave thickness",'SOLIDIFY')
        mod.thickness=.00126
        mod.offset=0.
        mod=sheet.modifiers.new("hem",'BEVEL')
        mod.width=.00045
        mod.segments=3


def utensil(s,slot,r,spoon):
    steel=Surface('flatware',r.choice(['dddfe1','d4d2d0','d0cfcb']),.22,metal=.97)
    steel.set('Roughness',steel.ramp(steel.noise(.84,stretch=(1,18,1)),[(.23,.13),(.8,.3)]))
    steel.bump(steel.noise(.33,stretch=(1,23,1)),.006)
    p,f=[],[]
    for i in range(64):
        q=i/63
        half=4.7+4.2*(1-q)**2+1.12*cos(q*2*pi)
        if q<.045: half*=max(.12,1.-(1.-q/.045)**2)**.5
        z=6.5+7.4*q**2.7+.95*sin(3*q)
        for k in range(16):
            t=k*tau/16.
            p.append((half*cos(t),q*139.-91.,1.46*sin(t)+z))
            if i:
                a=i*16+k
                b=i*16+(k+1)%16
                f.append((a-16,a,b,b-16))
    f.extend([tuple(range(16)),tuple(reversed(range(63*16,64*16)))])
    s.mesh('handle',(p,f),steel.mat,slot.point(0,0,0),slot.orientation)
    if spoon:
        s.mesh('spoon',rings([(0,0),(8,.85),(12,2.6),(16,5.1),(19,8.47),(19.8,10.4),(19.7,10.98),
          (19.1,11.04),(18.2,9.1),(15,5.7),(12,3.82),(8,2.14),(0,1.36)],
          deform=lambda x,y,z,t:(x,1.48*y,z)),steel.mat,slot.point(0,74,5.2),slot.orientation)
    else:
        s.block('fork',(24,17,2.24),slot.point(0,53.,12.95),steel.mat,1.,(-.18,0,slot.angle))
        for x in (-10.1,-3.4,3.4,10.1):
            s.block('tine',(3.18,38,1.98),slot.point(x,78.,12.9),steel.mat,.95,(.053,0,slot.angle))


def extras(s,key,slot,r):
    origin=slot.point(0,0,0)
    timber=wood(r.random()<.5,r)
    if key=='mill':
        s.mesh('pepper mill',rings([(0,0),(24,0),(26,3),(26,6),(24,9),(23,20),(20,45),
                (14,87),(15,106),(21,124),(22,127),(22,130),(20,131),(24,139),(25,147),
                (22,158),(15,166),(8,169),(0,170)],52),timber,origin)
        s.mesh('top screw',rings([(0,0),(6,0),(6,7),(5,8),(0,8)],28),
               Surface('chrome','bdc2bc',.19,metal=.975).mat,slot.point(0,0,169))
    else:
        height=r.uniform(101.,158.)
        mat=porcelain(r)
        s.mesh('canister',rings([(0,0),(39,0),(43,5),(44,16),(44,height-4),(43,height),
               (40,height),(39,height-7),(37,11),(0,8)]),mat,origin)
        if key=='jar':
            s.mesh('lid',rings([(0,0),(43,0),(44,1),(44,11),(43,13),(0,13)]),timber,slot.point(0,0,height))
        else:
            for i in range(7):
                s.mesh('chopstick',rings([(0,0),(1.,0),(4.,223),(4.,225),(0,225)],16),
                       timber,slot.point((i-3)*6.5,(-1)**i*8,8),((r.uniform(-.12,.15)),.022*(i-3),0.))


class Guest(Scene):
    """An independent cook, placed on the same countertop. Keep mesh caches
    separate and use the main scene's ingredient and object ID spaces.
    """
    def __init__(self,parent,slot,seed,table):
        super().__init__(seed)
        self.entries=parent.entries
        self.parent=parent
        self.slot=slot
        self.layout='grouped'
        self.furnishings=np.random.default_rng([table,680])
        self.support=parent.secondary

    def ingredient(self,name,fdc,density,target=False):
        return self.parent.ingredient(name,fdc,density,False)

    def mesh(self,name,geo,material,xyz=(0,0,0),rotation=(0,0,0),food=0,
             smooth=True,cache=None):
        return self.parent.mesh('second '+name,geo,material,self.slot.point(*xyz),
            (*rotation[:2],rotation[2]+self.slot.angle),food,smooth,
            ('guest',cache) if cache is not None else None)


def neighbor(s,slot,seed,main):
    from catalog import OPTIONS
    from room import vessel
    from recipes import RECIPES
    r=np.random.default_rng([seed,356])
    other=int(r.integers(2**62))
    breakfast=main in ('berries','pancakes','toast')
    choices=('pancakes','berries','toast') if breakfast else ('grill','supper','toast')
    family=str(r.choice(choices))
    kind='bowl' if family=='berries' else 'plate'
    guest=Guest(s,slot,other,seed)
    guest.menu=str(r.choice(OPTIONS[family])) if family in OPTIONS else None
    RECIPES[family][0](guest,vessel(guest,kind,family),kind)
    return dict(recipe=family,vessel=kind,seed=other,menu=guest.menu,solver=guest.solver)


def furnish(s,seed,kind,recipe,context=None):
    r=np.random.default_rng([seed,918])
    pick=str(r.choice(CONTEXTS,p=[.114,.439,.352,.095]))
    distribution=context or pick
    slots=layout(r,kind,distribution)
    records={}
    for key,slot in slots.items():
        cfg=dict(vars(slot))
        first=len(s.entries)+1
        if key in ('drink','glass'):
            cfg['content']=drink(s,slot,r,tumbler=(key=='glass' or r.random()<.34))
        elif key=='guest': cfg.update(neighbor(s,slot,seed,recipe))
        elif key=='fruit': apple(s,slot,r)
        elif key in ('cloth','flatware'):
            napkin(s,slot,r)
            if key=='flatware': utensil(s,slot,r,recipe in ('berries','beans'))
        else: extras(s,key,slot,r)
        cfg['ingredients']=list(range(first,len(s.entries)+1))
        records[key]=cfg
    return dict(density=distribution,props=records)
