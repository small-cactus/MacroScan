"""Place settings and incidental food. All dimensions in millimetres."""
from dataclasses import dataclass
from math import pi,tau,sin,cos
import numpy as np
from geometry import Scene,rings
from shaders import Surface,mottled
from tableware import wood
from accompaniments import citrus,dip,roll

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
        place('side',137,137,'rear')
        for key in r.permutation(['mill','jar','glass','cloth','caddy','sauce'])[:r.integers(2,6)]:
            dims={'mill':(57,57),'jar':(99,99),'glass':(86,86),'cloth':(111,239),'caddy':(110,110),'sauce':(67,67)}
            place(str(key),*dims[key],'rear')
    elif context!='shared' and r.random()<.36: place('side',137,137,'rear')
    del objects['meal']
    return objects


def porcelain(r):
    mat=Surface('cup glaze',r.choice(['f4f1df','c89d82','5d6762','282d33','4a7d7c','f6f5f2']),.22,coat=.33)
    n=mat.noise(3.6)
    mat.set('Roughness',mat.ramp(n,[(.25,.136),(.67,.304)]))
    return mat.bump(n,.029).mat


def drink(s,slot,r,tumbler=False):
    """Construct the glass and a separately closed drink with a meniscus.
    Liquid volume follows the actual taper and free surface height.
    """
    if tumbler:
        radius=r.uniform(31.,39.)
        height=r.uniform(82.,154.)
        wall=r.uniform(1.71,2.81)
        shell=Surface('tumbler','ffffff',.042,transmission=.999)
        shell.set('IOR',1.512).transmit_shadows((.918,.954,.947))
        shell.bump(shell.noise(5.,stretch=(1.,1.,9.)),.027,.41)
        mat=shell.mat
        content=str(r.choice(['juice','water','water','milk','cola']))
    else:
        radius=r.uniform(36.,44.)
        height=r.uniform(65.,107.)
        wall=r.uniform(3.,5.)
        mat=porcelain(r)
        content=str(r.choice(['tea','coffee','coffee','coffee','milk']))
    inner=radius-wall
    direction=int(r.choice([-1,1]))
    origin=slot.point(0 if tumbler else -14*direction,0,0)
    taper=r.uniform(.32,radius*.209)
    foot=inner-taper
    lip=height-4.
    def inside(z): return foot+taper*(z-14.)/(lip-14.)
    style=int(r.choice([0,8,16,27,32,46],p=[.468,.079,.118,.142,.117,.076]))
    ribs=r.uniform(.55,1.68)
    a=radius-taper
    base=7.6 if tumbler else 6.
    section=[(0,1.7),(a-6.9,1.7),(a-5.9,0.),(a-3.4,0.),(a-1.,2.),
             (a-.41,5.),(a-.12,8.9)]
    profile=section+[(inside(z)+wall,z) for z in np.linspace(14.,lip,19)]
    n=176 if style else 128
    shape=len(profile)
    profile+=[(radius,height-2.),(radius-.11,height-1.04),(radius-.59,height-.36),
              ((radius+inner)*.5,height),(inner+.41,height-.23),(inner,height-.96),
              (inner,lip),(foot,14.),(foot-.47,base+2.),(foot-1.82,base+.38),
              (foot-3.2,base),(0.,base)]
    v,f=rings(profile,n)
    if style:
        # Molded external ribs. Interior stays smooth for measured fill and
        # the lip tapers out before it reaches the drinking surface.
        p=np.asarray(v)
        i=np.arange(1+(len(section)-1)*n,1+(shape-1)*n)
        x,y,z=p[i].T
        u=np.arctan2(y,x)
        fade=np.clip((z-14.)/13.,0.,1.)*np.clip((lip-z)/18.,0.,1.)
        height_mm=ribs*fade*(.5+.5*np.cos(u*style))
        p[i,:2]*=(1.+height_mm/np.hypot(x,y))[:,None]
        v=p
    s.mesh('tumbler' if tumbler else 'cup',(v,f),mat,origin)
    if not tumbler:
        p,f=[],[]
        grip=r.uniform(20.,26.1)
        for i in range(61):
            t=pi*(i/60-.5)*1.046
            for k in range(20):
                u=tau*k/20
                z=.526*height+(.305*height+4.54*cos(u))*sin(t)
                x=inside(z)+wall-.91+(grip+4.3*cos(u))*cos(t)
                p.append((x,6.95*sin(u),z))
                if i:
                    a=i*20+k
                    b=i*20+(k+1)%20
                    f.append((a-20,b-20,b,a))
        s.mesh('cup handle',(p,f),mat,origin,(0.,0.,slot.angle+(pi if direction<0 else 0.)))
    h=height-r.triangular(7.,12.,.51*height)
    q=inside(h)-.079
    profile=[(0,base+.021),(foot-3.26,base+.021),(foot-1.93,base+.416),
             (foot-.597,base+2.03),(foot-.097,14.),(q,h+1.18),
             (q-.3,h+.56),(q-1.6,h+.09),(q-4.,h),(0,h)]
    fdc,density,base,transmission={
        'juice':(169098,1.044,'eb880f',.241),
        'coffee':(171890,1.005,'201207',.072),
        'tea':(174155,1.,'73320d',.416),
        'milk':(171265,1.031,'f1ecd5',.01),
        'water':(175103,.998,'f6feff',1.),
        'cola':(174852,1.044,'351c0e',.658),
    }[content]
    liq=Surface(content,base,.074,coat=.061,transmission=transmission,
                scatter=1.54 if content in ('juice','milk') else 0.)
    liq.set('IOR',1.339)
    if content=='water': liq.transmit_shadows((.956,.976,.992))
    if content in ('coffee','cola'):
        crema=liq.ramp(liq.noise(6.9,5,1.3),[(.34,'321a0d'),(.55,'835330'),(.76,'c69769')])
        x,y=[liq.math("MULTIPLY",liq.axis(c),1000.) for c in 'XY']
        radial=liq.math("SQRT",liq.math('ADD',liq.math('MULTIPLY',x,x),liq.math('MULTIPLY',y,y)))
        edge=liq.math('DIVIDE',liq.math('MULTIPLY_ADD',liq.noise(11,5,.75),6.,radial),q+3.)
        foam=liq.ramp(edge,[(.81,0.),(.94,.26),(.986,.9)])
        bubble=liq.ramp(liq.cells(1.86),[(.04,.0),(.289,.56),(.354,.91),(.524,.67)])
        grains=liq.math('MULTIPLY',bubble,foam)
        liq.set('Base Color',liq.mix(base,crema,grains))
        liq.bump(grains,.221)
    liq.bump(liq.noise(11.),.029)
    food=s.ingredient(content.capitalize(),fdc,density,target=False)
    s.mesh(content,rings(profile,n),liq.mat,origin,food=food)
    return content


def accompaniment(s,slot,r,breakfast):
    choices=('apple','orange','roll','condiment') if breakfast else ('lemon','orange','roll','roll','condiment')
    kind=str(r.choice(choices))
    if kind=='condiment':
        return dip(s,slot,r,['jam','maple syrup'] if breakfast else ['salsa','ketchup'])
    center=slot.point(0,0,0)
    s.mesh('side plate',rings([(0,2),(38,2),(40,0),(44,0),(46,3),(65,11),(66,13),
           (65,14),(60,12),(49,7),(42,6),(0,6)],96),porcelain(r),center)
    if kind in ('lemon','orange'): return citrus(s,slot,r,kind=='lemon')
    if kind=='roll': return roll(s,slot,r)
    # The woody apple stem is a separate non-food component.
    a=r.uniform(32.,42.)
    b=r.uniform(.83,1.08)*a
    def warp(x,y,z,t):
        scale=1.+.019*cos(5*t+.014*z)+.021*sin(2*t+1.4)
        return x*scale,y*scale,z+.069*abs(z/b)**5*cos(5*t)*np.hypot(x,y)
    p=[(0,-.63),(.12,-.72),(.21,-.84),(.33,-.87),(.47,-.85),(.65,-.73),
       (.8,-.53),(.93,-.27),(.99,.08),(1,.23),(.962,.44),(.866,.61),(.76,.765),
       (.64,.85),(.53,.867),(.4,.844),(.24,.74),(.125,.54),(.07,.49),(0,.48)]
    for _ in range(2):
        p=[p[0]]+[tuple(v) for start,end in zip(p,p[1:]) for v in (
            np.add(np.multiply(start,.75),np.multiply(end,.25)),
            np.add(np.multiply(start,.25),np.multiply(end,.75)))]+[p[-1]]
    v,f=rings([(a*q,b*h) for q,h in p],116,warp)
    h=6.-min(v0[2] for v0 in v)
    mat=Surface('waxy peel','a93613',.34,coat=.127,scatter=.91)
    band=mat.noise(12.,detail=5,stretch=(1,1,5),warp=.64)
    blotch=mat.noise(61,4,.6)
    tones=r.choice([['631616','9c0e0a','bf1b13','eba737'],['667719','91a419','adc32c','c8d136']])
    paint=mat.ramp(mat.mix(band,blotch,.59),list(zip((.24,.42,.53,.71),tones)))
    dots=mat.ramp(mat.cells(2.5),[(0,.72),(.082,.52),(.121,0.)])
    mat.set('Base Color',mat.mix(paint,'f6ce89',dots))
    mat.bump(mat.noise(2.),.043).bump(mat.noise(.62),.024).bump(mat.noise(11.2),.342)
    food=s.ingredient('Apple',171688,.84,target=False)
    s.mesh('apple',(v,f),mat.mat,slot.point(0,0,h),food=food)
    stem=mottled('stem',['3a210e','78502d','927449'],1.3,.51,.15,.63)
    s.mesh('stem',rings([(0,0),(1.8,0),(1.6,4),(1.25,19),(1.73,22),(0,23)],15),
           stem,slot.point(0,0,h+b*.46),(.09,.21,.33))
    return kind


def napkin(s,slot,r):
    """One continuous folded textile, including the bends joining the layers."""
    from shapes import attribute,shader_attr
    ground=str(r.choice(['dcd1b9','37454a','f4eee3','c7bfad','794737','eae4d8','f3f1e8']))
    linen=Surface('linen',ground,.822)
    linen.set('Sheen Weight',.36)
    m=linen.math
    u,v=[shader_attr(linen,name) for name in ('warp','weft')]
    fiber=m('MULTIPLY',m('SINE',m('MULTIPLY',u,14.31)),m('SINE',m('MULTIPLY',v,13.1)))
    seam=m('SUBTRACT',116.,m('ABSOLUTE',v))
    end=m('MINIMUM',u,m('SUBTRACT',308.,u))
    hem=m('MINIMUM',seam,end)
    stitch=linen.ramp(hem,[(.009,.38),(.014,.82),(.016,.49),(.023,.68)])
    # All stops are in physical distances normalized to a 20 mm repeat.
    inside=m('MULTIPLY',seam,.05)
    stripe=linen.ramp(inside,[(0.,.67),(.066,.85),(.104,.02),(.223,.08),
            (.241,.87),(.323,.95),(.34,.02),(.4,.02),(.452,.73),(.48,.06),(.92,0.)])
    accent=str(r.choice(['385469','8e3e31','335447','ab8660']))
    if ground in ('37454a','794737'): accent='edd9b7'
    dyed=linen.mix(ground,accent,m('MULTIPLY',stripe,r.choice([.17,.61,.93])))
    pick=linen.noise(2.66,3,.146,stretch=(.25,3,1))
    cloth=linen.mix(dyed,pick,.24,'MULTIPLY')
    if r.random()<.356:
        # A checked tea towel with yarns dyed before weaving.
        bands=[]
        for d in (u,v):
            repeat=m('FRACT',m('MULTIPLY',d,.043))
            bands.append(linen.ramp(repeat,[(.01,.04),(.195,.055),(.217,.39),(.367,.43),(.395,.08),(.88,.03)]))
        cloth=linen.mix(cloth,accent,m('ADD',*bands))
    linen.set('Base Color',cloth)
    linen.bump(fiber,.079).bump(linen.noise(.83),.21).bump(pick,.15).bump(stitch,.22)
    linen.bump(linen.noise(34.,stretch=(.42,2.1,1)),1.15)
    phase=r.uniform(-pi,pi)
    crinkle=r.uniform(.95,2.89)
    # A stack of three spans. An oval bend at each edge keeps the
    # solidified weave from leaving an open gap along a fold.
    section=[]
    length=0.
    for k in range(3):
        sign=(-1.)**k
        for x in np.linspace(-50.,50.,84):
            section.append((sign*x,.926+k*1.591,length+x+50.))
        length+=100.
        if k<2:
            for a in np.linspace(0.,pi,11)[1:-1]:
                section.append((sign*(50.+.891*sin(a)),.926+k*1.591+.7955*(1.-cos(a)),length+.841*a))
            length+=.841*pi
    n=len(section)
    p,f=[],[]
    for j in range(128):
        y=(j/127.-.5)*232.
        for i,(x,layer,u) in enumerate(section):
            foot=(x/51.)**4
            soft=(y/116.)**6
            ease=1.-.7*np.exp(-(x/19.)**2)
            wave=.38+.184*sin(y*.31+x*.125)+.199*sin(.096*y+phase+.33*x)
            wrinkles=crinkle*(foot+.53*soft)*wave
            creases=.91+1.42*sin(.117*y+phase+.085*x)**4+.94*sin(.064*y-.3*x)**4
            lift=creases*(.9*foot+.59*soft)*ease
            bend=.985*max(0.,(abs(x)-25.)/25.)**1.76*layer
            z=layer+.216*sin(.155*y+phase)+wrinkles+lift+bend*(.57+.52*sin(.082*y+phase))
            dx=1.119*sin(.033*y+phase)+.174*sin(.23*y+phase)
            dy=1.399*sin(.079*x+phase)+.273*sin(.266*x+phase)
            p.append((x+dx,y+dy,z))
            if i and j:
                a=j*n+i
                f.append((a-1-n,a-n,a,a-1))
    sheet=s.mesh('folded linen',(p,f),linen.mat,slot.point(0,0,0),slot.orientation)
    attribute(sheet,'warp',np.tile([row[2] for row in section],128))
    attribute(sheet,'weft',np.repeat(np.linspace(-116.,116.,128),n))
    mod=sheet.modifiers.new("weave thickness",'SOLIDIFY')
    mod.thickness=.00129
    mod.offset=0.
    mod=sheet.modifiers.new("hem",'BEVEL')
    mod.width=.00037
    mod.segments=3
    mod.limit_method='ANGLE'
    mod.angle_limit=.97


def utensil(s,slot,r,spoon):
    steel=Surface('flatware',r.choice(['dddfe1','d4d2d0','d0cfcb']),.22,metal=.985)
    steel.set('Roughness',steel.ramp(steel.noise(.74,stretch=(1,33,1)),[(.23,.124),(.8,.286)]))
    steel.bump(steel.noise(.279,stretch=(1,23,1)),.014)
    turn=r.uniform(-.103,.117)
    x0,y0,z0=slot.point(r.uniform(-8,8),r.uniform(-8,6),0)
    pose=Footprint(x0,y0,36.,106.,slot.angle+turn)
    def body(name,profiles):
        # Continuous rounded edge from the tip of the handle. The section
        # gives the centerline and both radii at each station along its arc.
        v,f=[],[]
        for i,(x,y,z,w,h) in enumerate(profiles):
            for k in range(20):
                t=k*tau/20.
                v.append((x+w*cos(t),y,z+h*sin(t)))
                if i:
                    a=i*20+k
                    b=i*20+(k+1)%20
                    f.append((a-20,a,b,b-20))
        f.extend([tuple(range(20)),tuple(reversed(range(len(v)-20,len(v))))])
        s.mesh(name,(v,f),steel.mat,pose.point(0,0,0),pose.orientation)
    factor=r.uniform(.746,1.17)
    profile=[]
    for q in np.linspace(0.,1.,96):
        half=(4.97+4.23*(1-q)**2+1.12*cos(q*2*pi))*factor
        if q<.065: half*=max(.021,1.-(1.-q/.065)**2)**.5
        z=6.489+7.864*q**2.7+.57*sin(3*q)
        profile.append((0.,q*137.-93.,z,half,1.48))
    if spoon:
        body('spoon handle',profile)
        s.mesh('spoon',rings([(0,0),(8,.85),(12,2.6),(16,5.1),(19,8.47),(19.8,10.4),(19.7,10.98),
          (19.1,11.04),(18.2,9.1),(15,5.7),(12,3.82),(8,2.14),(0,1.36)],
          deform=lambda x,y,z,t:(x,1.48*y,z)),steel.mat,pose.point(0,72,5.1),pose.orientation)
    else:
        for q in np.linspace(.04,1.,26):
            shoulder=(.5-.5*cos(q*pi))
            width=(1.-shoulder)*profile[95][3]+shoulder*11.84
            z=14.43+.836*sin(q*pi)-4.31*q*q
            profile.append((0.,44.+q*17.,z,width,1.47-.567*q))
        body('fork',profile)
        for x in (-9.37,-3.136,3.136,9.37):
            tines=[]
            for q in np.linspace(0.,1.,37):
                lift=10.96-3.75*sin(q*pi*.93)+5.61*q*q
                radius=.81+1.21*(1.-q)**.87+.514*max(0.,1.-6*q)
                tines.append((x*(1.-.117*q*q),60.+q*38.,lift,radius,.99-.43*q))
            body('tine',tines)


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

    def mixture(self,name,inputs,density,*,water_loss=0.,target=False):
        return self.parent.mixture(name,inputs,density,water_loss=water_loss,target=False)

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
    if kind=='skillet':
        from cookware import settings
        slots=settings(r,s.cookware,distribution)
    else:
        slots=layout(r,kind,distribution)
    breakfast=recipe in ('berries','toast','pancakes')
    records={}
    for key,slot in slots.items():
        cfg=dict(vars(slot))
        first=len(s.entries)+1
        if key in ('drink','glass'):
            cfg['content']=drink(s,slot,r,tumbler=(key=='glass' or r.random()<.34))
        elif key=='guest': cfg.update(neighbor(s,slot,seed,recipe))
        elif key=='side': cfg['content']=accompaniment(s,slot,r,breakfast)
        elif key=='sauce':
            cfg['content']=dip(s,slot,r,['jam','maple syrup'] if breakfast else ['salsa','ketchup'])
        elif key in ('cloth','flatware'):
            napkin(s,slot,r)
            if key=='flatware': utensil(s,slot,r,recipe in ('berries','beans'))
        else: extras(s,key,slot,r)
        cfg['ingredients']=list(range(first,len(s.entries)+1))
        records[key]=cfg
    from kitchen_props import stage
    rear=stage(s,seed,getattr(s,'rear',None),slots,distribution)
    return dict(density=distribution,props=records,fixtures=rear)
