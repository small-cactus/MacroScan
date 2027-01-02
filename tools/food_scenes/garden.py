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
from roast import roast_material
from salad import pose,put
from salad_coat import Tossed
from shaders import Surface
from shapes import dish_bed,attribute,disk

CHICKEN=('Chicken breast',171477,1.039)
CHEESE=('Parmesan shavings',170848,1.08)


def poultry_batch(r):
    """Transverse cuts through one tapered breast. Retain the position
    along the original roast when evaluating griddle contact and crust.
    """
    width=r.uniform(29.7,38.)
    length=r.uniform(84.,116.)
    thick=r.uniform(16.1,23.7)
    count=int(r.integers(6,10))
    skew=r.uniform(-.13,.22)
    slope=r.uniform(-.641,.785)
    bars=r.uniform(11.,19.)
    pressure=r.uniform(.126,.634)
    edges=np.linspace(-.5,.5,count+1)
    edges[1:-1]+=r.uniform(-.152,.148,count-1)/count
    q,t,a,f=disk(53,10,16,paired_faces=True)
    face=.5-.5*np.cos(a)
    u=(q+.054*np.sin(a))*np.sign(np.cos(t))*abs(np.cos(t))**.731
    v=(q+.054*np.sin(a))*np.sign(np.sin(t))*abs(np.sin(t))**.671
    for lo,hi in zip(edges,edges[1:]):
        axis=(lo+.005/count)+(hi-lo-.01/count)*face
        taper=np.maximum(.02,1.-(axis*1.872)**2)**.283*(1.-.588*axis)
        x=u*width*taper+3.854*np.cos(6.*axis)
        # Keep knife faces in parallel sections normal to local Y.
        y=length*axis
        z=-v*thick*.5*taper*(1.-.21*u)
        point=np.column_stack([x,y,z])
        grain=value_noise(point*[.48,1.,1.07],2.31,r)
        ripple=.074*grain+.038*value_noise(point,6.42,r)
        # Multiplying radial coordinates preserves the orientation of
        # each cut. Low-frequency variation avoids pinched adjacent rings.
        phase=(x*slope+y+.831*np.cos(.172*x))/bars
        grill=pressure*np.maximum(0.,np.cos(tau*phase))**2.37
        z+=.837*np.cos(x*.173+y*.027)+.392*np.sin(.13*y)
        z-=grill*np.clip(-2.1*v,0.,1.)*.97
        x+=.318*u*np.sin(3.*t+axis*5.3)
        pos=np.column_stack([x,y-length*(lo+hi)*.5+x*skew,z*(1.+.021*np.tanh(ripple*10.))])
        rind=np.clip((q-.878)*10.3,0.,1.)
        seam=np.clip(1.62*grain-1.112,0.,1.)*.52
        heat=grill+.099*np.cos(.23*x+.081*y)+ripple-.063
        yield solid((pos,f)),dict(rind=rind,toast=heat,seam=seam)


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
    width=r.uniform(2.74,6.67)
    length=r.uniform(15.,33.)
    x=u*length
    y=width*v*(1.+.36*u+.084*r.normal(size=u.shape))
    y=np.maximum.accumulate(y+.2*v,axis=1)+.34*v
    theta=r.uniform(0.,tau)
    d=min(bed.coords[-1]-22.,reach)*np.sqrt(r.random())
    azimuth=r.uniform(0.,tau)
    x,y=pose(x,y,(d*np.cos(azimuth),d*np.sin(azimuth)),theta)
    bottom=drape(bed,x.ravel(),y.ravel(),slope=1.,bend=1.83,clearance=.081).reshape(x.shape)
    curl=r.uniform(5.,14.)*(u-.079*v)**2+.54*v*np.sin(5.*u)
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
    count=int(r.integers(52,78))
    scale=r.uniform(1.012,1.294) if bowl else r.uniform(1.13,1.39)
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
    layers=np.split(np.arange(count),[int(.681*count),int(.922*count)])
    rounds=np.split(np.array(toppings),[int(.284*len(toppings)),int(.796*len(toppings))])
    chicken=s.menu.startswith('chicken')
    cheese=s.menu in ('caesar','chicken-caesar')
    if chicken:
        pieces['chicken']=s.ingredient(*CHICKEN)
        shaders['chicken']=roast_material(True)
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
        if j==2 and chicken:
            slices=list(poultry_batch(r))
            side=r.uniform(-12.,12.)
            for i,(body,fields) in enumerate(slices):
                offset=radius*(i/(len(slices)-1)-.5)*1.374
                xy=pose(side,offset,(0.,0.),direction)
                tilt=r.uniform(-1.103,.771)
                drop('chicken',body,fields,(tilt,r.normal(0.,.138),direction+r.normal(0.,.231)),
                     center=np.asarray(xy),scatter=15.)
        if cheese:
            for _ in range(int(r.integers(3,8))):
                shave(s,bed,r,pieces['parmesan'],shaders['parmesan'],radius)
    s.solver=dict(engine='tossed_salad_v1',step_mm=bed.step,menu=s.menu,leaf_count=count,
                  dressing=wet.describe(),toppings=pieces,placements=records)
    s.frame_width_mm=204. if bowl else 257.
    return float(np.percentile(bed.z[np.isfinite(bed.z)],82.))
