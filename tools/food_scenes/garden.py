"""Individually dressed greens, cut produce and roast chicken on a shared bed."""
from math import pi,tau
import bpy
from mathutils import Euler
import numpy as np
import produce
from gravity import solid,place
from greens import toss,sheet_faces
from implicit import value_noise
from layers import drape
from salad import pose,put
from salad_coat import Tossed
from shaders import Surface
from shapes import dish_bed,attribute,shader_attr

CHICKEN=('Chicken breast',171477,1.039)
CHEESE=('Parmesan shavings',170848,1.08)


def breast_material():
    m=Surface('Charred chicken strips','dfbd92',.324,coat=.153,scatter=1.21)
    edge=shader_attr(m,'rind')
    contact=shader_attr(m,'toast')
    torn=shader_attr(m,'seam')
    # Cuts run across the breast but shear along the fibers. Break the
    # char into patches of varying pressure rather than painted stripes.
    tendons=m.noise(5.95,4,.394,stretch=(2.37,1.1,.55))
    fibers=m.noise(1.39,3,.513,stretch=(3.1,1.03,.39))
    grain=m.noise(2.32,4,.688,stretch=(1.3,1.08,.8))
    crust=m.noise(9.17,5,.544)
    slit=m.ramp(m.mix(tendons,fibers,.18),[(.26,.874),(.321,.44),(.375,0.)])
    seam=m.math('MAXIMUM',slit,torn)
    color=m.ramp(m.mix(fibers,tendons,.525),[(.225,'ae7444'),(.403,'dfba95'),(.517,'f3d9bd'),(.687,'fff6e5')])
    flesh=m.mix(color,'ba7a47',seam)
    season=m.ramp(grain,[(.23,.61),(.437,.28),(.52,0.)])
    rind=m.ramp(m.math('ADD',edge,season),[(.481,.0),(.772,.39),(.893,1.)])
    heat=m.math('ADD',m.mix(crust,grain,.412),contact)
    skin=m.ramp(heat,[(.208,'ffe2a9'),(.329,'f4bc68'),(.423,'c98239'),(.511,'b75b21'),(.64,'87320f'),
                      (.756,'431d0d'),(.899,'190d0a')])
    pepper=m.ramp(m.cells(2.573),[(.061,1.),(.126,.714),(.17,0.)])
    pepper=m.math('MULTIPLY',pepper,m.math('MAXIMUM',rind,m.math('MULTIPLY',season,.655)))
    m.set('Base Color',m.mix(m.mix(flesh,skin,rind),'191104',pepper))
    grade=m.mix(grain,crust,.65)
    m.set('Roughness',m.ramp(m.mix(grade,fibers,.31),[(.276,.102),(.477,.249),(.699,.515)]))
    m.set('Coat Weight',m.ramp(grade,[(.25,.29),(.515,.182),(.74,.067)]))
    m.bump(tendons,.733,.624).bump(m.math('SUBTRACT',1.,seam),.523,.737).bump(grain,.479,.789).bump(fibers,.234,.632)
    return m.bump(pepper,.315,.73).mat


def poultry_batch(r):
    """Irregular carved strips. Both cut faces share a longitudinal grid.

    Each section has increasing height and a positive width at each
    height. Matching triangles across the two faces preserve those
    properties through a bend or the rippled edge of a knife stroke.
    """
    width=r.uniform(27.,37.)
    length=r.uniform(96.,125.)
    thick=r.uniform(13.3,21.8)
    count=int(r.integers(9,14))
    skew=r.uniform(-.32,.34)
    bevel=r.uniform(-.35,.478)
    slope=r.uniform(-.641,.785)
    bars=r.uniform(11.,19.)
    pressure=r.uniform(.039,.511)
    edges=np.linspace(-.5,.5,count+1)
    edges[1:-1]+=r.uniform(-.248,.236,count-1)/count
    n,m=81,24
    u,v=np.meshgrid(-np.cos(np.linspace(0.,pi,n)),np.linspace(-1.,1.,m),indexing='ij')
    faces=sheet_faces(n,m)
    for lo,hi in zip(edges,edges[1:]):
        axis=.5*(lo+hi)
        taper=(1.-(axis*1.872)**2)**.237*(1.-.527*axis)
        phi=r.uniform(0.,tau)
        x=u*width*taper+2.97*np.cos(6.*axis)
        # The surface eases into a narrow, browned end on each side.
        envelope=(.006+1.-u**2)**.511*(1.-.398*u)
        rough=np.column_stack([x[:,0],np.zeros((n,2))])
        def cut(scale): return value_noise(rough,scale,r)[:,None]
        dent=.089*cut(7.21)+.061*cut(2.82)+.046*cut(.984)
        high=.5*thick*taper*envelope*np.clip(1.+dent,.66,1.41)
        warp=1.5*np.cos(x*.124+phi)+.727*np.sin(.191*x-.096*length*axis)
        warp+=.514*cut(3.345)+.241*cut(1.327)
        z=warp+v*high
        shear=np.column_stack([x.ravel()*.54,np.zeros(u.size),z.ravel()])
        grooves=value_noise(shear,2.4,r).reshape(x.shape)
        splits=value_noise(shear,1.,r).reshape(x.shape)
        shift=x*skew+z*bevel+.413*grooves+.179*splits+.5*np.cos(.192*x+phi)
        # Round off only the edges of each knife face, keeping a
        # pronounced straight side in contrast to the natural top.
        span=.5*(hi-lo)*length*(1.-.417*abs(v)**8)*(.979-.393*abs(u)**11)
        span*=np.clip(1.+.058*splits-.091*grooves,.69,1.33)
        # X and Z go along the grid, so its top faces negative Y.
        pos=np.column_stack([np.tile(x.ravel(),2),np.r_[(shift+span).ravel(),(shift-span).ravel()],
                             np.tile(z.ravel(),2)])
        x,y,z=pos.T
        y=y+axis*length
        grain=value_noise(pos*[.55,1.,1.07],2.31,r)
        ripple=.085*grain+.081*value_noise(pos,7.21,r)
        phase=(x*slope+y+.831*np.cos(.172*x))/bars
        grill=pressure*np.maximum(0.,np.cos(tau*phase))**2.37
        margin=np.minimum((1.-abs(v))*high,(1.-abs(u))*width*taper)
        rind=np.clip(1.-np.tile(margin.ravel(),2)*.466+.157*grain,0.,1.)
        seam=np.tile(np.clip((.828*grooves-.572*splits-.563)*.541,0.,1.).ravel(),2)
        heat=grill+.069*np.cos(.23*x+.081*y)+ripple-.071
        yield solid((pos,faces)),dict(rind=rind,toast=heat,seam=seam)


def shaving_material():
    m=Surface('aged Parmesan','efe2b3',.387,scatter=.72,coat=.071)
    salt=m.noise(1.22,3,.32)
    grain=m.noise(5.47,2,.19)
    base=m.ramp(m.mix(grain,salt,.421),[(.181,'cda66b'),(.532,'efddae'),(.767,'fff6dd')])
    m.set('Base Color',base)
    return m.bump(salt,.126,.484).transmit_shadows((.558,.422,.231),translucent=.127).mat


def shave(s,bed,r,food,mat,reach):
    """A vegetable peeler leaves short, curled, irregular strips."""
    u,v=np.meshgrid(np.linspace(-.5,.5,25),np.linspace(-1.,1.,9),indexing='ij')
    width=r.uniform(.697,2.541)
    length=r.uniform(7.5,21.)
    x=u*length
    y=width*v*(1.+.36*u+.084*r.normal(size=u.shape))
    y=np.maximum.accumulate(y+.2*v,axis=1)+.34*v
    theta=r.uniform(0.,tau)
    d=min(bed.coords[-1]-22.,reach)*np.sqrt(r.random())
    azimuth=r.uniform(0.,tau)
    x,y=pose(x,y,(d*np.cos(azimuth),d*np.sin(azimuth)),theta)
    bottom=drape(bed,x.ravel(),y.ravel(),slope=1.,bend=1.83,clearance=.081).reshape(x.shape)
    curl=r.uniform(.82,8.)*(u-.079*v)**2+.54*v*np.sin(5.*u)
    h=r.uniform(.218,.541)*(1.+.22*v+.17*np.cos(5.*u+v))
    nodes=np.tile(x.ravel(),2),np.tile(y.ravel(),2),np.r_[(bottom+curl).ravel(),(bottom+curl+h).ravel()]
    put(s,bed,'shaved parmesan',nodes,sheet_faces(*x.shape),mat,food,flexible=True)


def menu(r,key):
    def n(a,b): return int(r.integers(a,b+1))
    if key in ('caesar','chicken-caesar'):
        return ('cos','cos','cos','green'),'caesar',{'crouton':n(10,21)}
    if key=='greek':
        return ('green','cos','spinach'),'italian',dict(tomato=n(6,11),olive=n(4,8),cucumber=n(5,9),
                                                       onion=n(6,13),feta=n(14,28))
    if key=='garden':
        return ('cos','red','green','spinach'),'ranch',dict(tomato=n(4,8),crouton=n(6,13),
                                                            cucumber=n(4,7),radish=n(4,9),onion=n(3,9))
    if key=='chicken':
        return ('rocket','green','spinach','red'),'italian',dict(tomato=n(5,10),cucumber=n(4,7),
                                                               feta=n(6,12),onion=n(5,9))
    raise ValueError('Unknown salad')


def salad(s,base,kind):
    r=np.random.default_rng([s.seed,47922])
    greens,dressing,amounts=menu(r,s.menu)
    bowl=kind=='bowl'
    radius=72. if bowl else 95.
    bed=dish_bed(kind,base,.349)
    wet=Tossed(s,dressing)
    direction=r.uniform(-pi,pi)
    count=int(r.integers(78,106))
    scale=r.uniform(.882,1.232) if bowl else r.uniform(1.017,1.274)
    pieces={k:s.ingredient(*produce.PRODUCE[k]) for k in amounts}
    shaders={k:produce.material(k) for k in amounts}
    records=[]
    def drop(k,body,attrs,euler,center=None,scatter=None):
        theta=r.uniform(-pi,pi,69)
        reach=radius*np.sqrt(r.uniform(0.,1.,len(theta)))
        candidates=np.stack([reach*np.cos(theta),reach*np.sin(theta)],1)
        candidates[-1]=0.
        # Deposit near a changing handful. Chicken strips have a
        # correlated entry angle and a shared line across the salad.
        if center is not None:
            candidates[:28]=center+r.normal(0.,scatter,(28,2))
            penalty=np.linalg.norm(candidates-center,axis=1)*.38
        else:
            penalty=.107*np.linalg.norm(candidates-candidates[0],axis=1)
        penalty+=r.exponential(.896,len(candidates))
        matrix=np.asarray(Euler(euler).to_matrix())
        pos,angles,settled=place(bed,body,matrix,candidates,penalty,patch=k!='chicken')
        ob=s.mesh(k,(body[0],body[1].tolist()),shaders[k],pos,angles,pieces[k])
        for name,values in attrs.items(): attribute(ob,name,values)
        records.append(dict(kind=k,part=ob.pass_index,**settled))

    toppings=[k for k,n in amounts.items() for _ in range(n)]
    r.shuffle(toppings)
    layers=np.split(np.arange(count),[int(.597*count),int(.864*count)])
    rounds=np.split(np.array(toppings),[int(.147*len(toppings)),int(.551*len(toppings))])
    chicken=s.menu.startswith('chicken')
    cheese=s.menu in ('caesar','chicken-caesar')
    if chicken:
        pieces['chicken']=s.ingredient(*CHICKEN)
        shaders['chicken']=breast_material()
        slices=list(poultry_batch(r))
        starts=r.uniform(0.,1.,len(slices))<.483
        side=r.uniform(-26.,26.)
    if cheese:
        pieces['parmesan']=s.ingredient(*CHEESE)
        shaders['parmesan']=shaving_material()
    for j,(handful,items) in enumerate(zip(layers,rounds)):
        toss(s,bed,(0.,0.),direction,radius=(radius,radius),kinds=greens,count=len(handful),
             scale=scale,wet=True,dressing=wet)
        for item in items:
            k=str(item)
            body,fields=produce.make(r,k)
            turn=r.uniform(-pi,pi)
            if k in ('crouton','feta','olive'):
                tilt=r.uniform(-pi,pi,2)
            elif k=='tomato':
                tilt=(r.choice([0.,pi],p=[.65,.35])+r.normal(0.,.298),r.normal(0.,.379))
            else: tilt=r.normal(0.,.174,2)
            drop(k,body,fields,(*tilt,turn))
        if j>0 and chicken:
            for i,(body,fields) in enumerate(slices):
                if starts[i]!=(j==1): continue
                offset=radius*(i/(len(slices)-1)-.5)*1.622
                xy=pose(side+r.normal(0.,27.),offset,(0.,0.),direction)
                tilt=r.uniform(-1.48,1.64)
                drop('chicken',body,fields,(tilt,r.normal(0.,.189),direction+r.normal(0.,.561)),
                     center=np.asarray(xy),scatter=18.)
        if cheese:
            for _ in range(int(r.integers(13,25))):
                shave(s,bed,r,pieces['parmesan'],shaders['parmesan'],radius)
    s.solver=dict(engine='tossed_salad_v1',step_mm=bed.step,menu=s.menu,leaf_count=count,
                  dressing=wet.describe(),toppings=pieces,placements=records)
    s.frame_width_mm=204. if bowl else 257.
    return float(np.percentile(bed.z[np.isfinite(bed.z)],82.))
