"""Sliced fruit, including the spatial structure of the cut face, in millimeters."""
from math import pi,tau
import numpy as np
from contact import footprint
from gravity import solid,settle
from mathutils import Euler, Matrix
from shapes import disk,shader_attr,attribute
from shaders import Surface


def berries_surface():
    s=Surface('Strawberry','c51113',.31,coat=.104,scatter=1.99)
    m=s.math
    seed=shader_attr(s,'achene')
    cut=shader_attr(s,'face')
    pit=shader_attr(s,'dimple')
    t=shader_attr(s,'axis')
    fair=shader_attr(s,'pulp')
    skin=s.noise(4.8,detail=5,warp=.31)
    grain=s.noise(.69,3)
    frost=s.noise(1.54,detail=4,warp=1.)
    base=s.ramp(m('MULTIPLY_ADD',t,-.186,skin),
        [(.09,'6e0509'),(.23,'9d0a0d'),(.39,'ce1116'),(.54,'f33121'),(.66,'f66430'),(.84,'ffc79a')])
    body=s.mix(base,'730513',m('MULTIPLY',pit,.68))
    pip=s.ramp(frost,[(.23,'7a2116'),(.48,'b33a18'),(.69,'faac48')])
    body=s.mix(body,pip,s.ramp(seed,[(.158,0.),(.41,.78),(.71,.99)]))
    center=s.ramp(m('MULTIPLY_ADD',s.mix(frost,grain,.45),.24,fair),
        [(.03,'950c0e'),(.17,'d81617'),(.32,'f73829'),(.56,'fa7354'),(.79,'fec19d'),(.97,'ffedcb')])
    s.set('Base Color',s.mix(body,center,cut))
    rough=s.ramp(grain,[(.25,.14),(.59,.27),(.84,.49)])
    s.set('Roughness',rough)
    s.bump(frost,.172,.67).bump(grain,.079,.58).bump(pit,.215,.4)
    return s.mat


def strawberry(r):
    """Longitudinal half. Join a pitted half ellipsoid to a wet cut with no seams.
    Achenes lie on staggered latitude rings. The vascular channels diverge
    from the core to the rim of the blade section.
    """
    a=r.uniform(13.8,21.3)
    b=a*r.uniform(.694,.86)
    c=b*r.uniform(.839,1.012)
    side=90
    cut=56
    n=side+cut
    nx=76
    # First run along the lower arc, then span the cut back to the start.
    phi=np.linspace(-pi,0,side+1)
    u=np.r_[np.cos(phi),np.linspace(1,-1,cut+1)[1:-1]][None,:]
    v=np.r_[np.sin(phi),np.zeros(cut-1)][None,:]
    blade=np.arange(n)>side
    t=np.linspace(.0,pi,nx+1)[1:-1,None]
    m=-np.cos(t)
    phase=r.uniform(-pi,pi)
    width=np.sin(t)*(1.-.296*m+.056*np.sin(3.*t+phase))
    skew=r.uniform(-.148,.148)*b*(m*m-.45)
    lathe=1.+.036*np.cos(3.*phi+phase+.7*m)+.017*np.sin(6*phi-.74*m+phase)
    # Radius changes close to either cut edge must not invert the face cells.
    arc=np.c_[lathe,np.column_stack([lathe[:,-1]*(1.-p)+lathe[:,0]*p for p in np.arange(1,cut)/cut])]
    # Measured along a meridian, s remains regular near the stem and tip.
    meridian=np.cumsum(np.hypot(np.gradient(m[:,0]*a),np.gradient(width[:,0]*b)))
    pit=np.zeros((len(t),side+1))
    seed=pit.copy()
    rows=np.arange(1.6,meridian[-1]-.96,r.uniform(2.66,3.23))
    for k,loc in enumerate(rows):
        j=np.abs(meridian-loc).argmin()
        radius=width[j,0]*b
        count=max(2,round(pi*radius/r.uniform(2.24,3.29)))
        p=-pi+(np.arange(count)+.5+r.uniform(-.136,.136,count)+.239*(-1)**k)*pi/count
        # Only a strip of a few millimeters can see each seed.
        subset=np.abs(meridian-loc)<3.32
        azimuth=radius*(phi[:,None]-p)
        vertical=meridian[subset,None,None]-(loc+r.normal(0,.165,count))
        d=np.min((azimuth/.861)**2+(vertical/1.27)**2,axis=2)
        pit[subset]=np.maximum(pit[subset],np.exp(-d*1.39))
        seed[subset]=np.maximum(seed[subset],np.sqrt(np.maximum(0.,1.-d*4.)))
    dimples=np.zeros_like(arc)
    dimples[:,:side+1]=pit
    achenes=np.zeros_like(arc)
    achenes[:,:side+1]=seed
    skin=np.zeros_like(arc)
    skin[:,blade]=1.
    skin[:,[0,side]]=.052
    rho=width*arc
    fade=np.clip(-v*width*14,0.,1.)
    relief=(.493*achenes-.571*dimples)*fade
    y=skew+(b*rho+relief)*u
    z=(c*rho+relief)*v
    z+=skin*width*(1.-u**2)*(.073*np.sin(m*22.+u*11.)+.153*np.cos(m*9.7))
    x=a*np.broadcast_to(m,arc.shape)
    core=np.exp(-((u-.08*np.sin(m*6+phase))/(.36-.175*m))**2)
    rays=np.sin(m*49.+7.54*np.abs(u)+1.34*np.sin(6.*m+u*6))
    pulp=.38-.297*np.abs(u)**2-.133*m+.361*core+.042*rays
    pulp-=.25*np.clip((np.abs(u)-.88)*9,0.,1.)
    pulp+=.033*np.sin(21.*u+8.*m)
    xyz=np.stack([x,y,z],axis=-1).reshape(-1,3)
    poles=skew[[0,-1],0]
    pts=np.vstack(([-a,poles[0],0.],xyz,[a,poles[1],0.]))
    j=np.arange(1,n+1)
    k=np.roll(j,-1)
    cap=len(pts)-1
    hi=cap-1-n
    lower=np.stack((j*0,k,j),-1)
    upper=np.stack((hi+j,hi+k,j*0+cap),-1)
    i=np.arange(1,hi+1)
    nxt=i+1-(i%n==0)*n
    faces=np.vstack((lower,upper,np.stack((i,nxt,nxt+n),-1),np.stack((i,nxt+n,i+n),-1)))
    attrs=dict(achene=achenes,dimple=dimples,pulp=pulp,face=skin,axis=(x/a+1)*.5)
    return (pts,faces.tolist()),{k:np.r_[v[0,-1],v.ravel(),v[-1,-1]] for k,v in attrs.items()}


def banana_surface():
    s=Surface('Banana flesh','ffe8b6',.39,coat=.041,scatter=1.71)
    p=shader_attr(s,'ovule')
    v=shader_attr(s,'grain')
    edge=shader_attr(s,'outer')
    fibers=s.noise(2.61,4,.387,stretch=(1.,1.,5.))
    dust=s.noise(.49,detail=3)
    flesh=s.ramp(s.math('MULTIPLY_ADD',v,.34,fibers),
               [(.186,'c37d46'),(.42,'e1be70'),(.54,'f9dc97'),(.63,'ffe6b5'),(.79,'fff1d2')])
    sides=s.ramp(fibers,[(.27,'c38a53'),(.52,'f0c277'),(.69,'ffdd9d')])
    s.set('Base Color',s.mix(s.mix(flesh,sides,edge),'713317',p))
    s.bump(fibers,.21).bump(dust,.135,.61).bump(v,.24)
    return s.mat


def banana(r,width,phase):
    q,t,a,f=disk(100,36,7)
    radius=width*(1.+.034*np.sin(5*t+phase)+.028*np.sin(3*t))
    rho=q+.067*np.sin(a)
    x=radius*rho*np.cos(t)
    y=radius*rho*np.sin(t)*1.052
    pulp=np.sin(3*t+phase+q*.22)
    heart=.324+.094*pulp
    fiber=1.-np.exp(-((q-heart)/.061)**2)*.41
    fiber*=.765+.161*np.sin(42*t+.86*np.sin(t*5.)+.92*q+phase)+.063*np.sin(75*t-6.9*q)
    spots=np.zeros_like(t)
    for i in range(3):
        loc=(i*tau+pi*.5-phase)/3
        for off in (-.18,.14):
            j=loc+off+r.normal(0,.045)
            d=r.uniform(.128,.268)*width
            dist2=(x-d*np.cos(j))**2+(y-d*np.sin(j))**2
            spots=np.maximum(spots,.98*np.exp(-dist2/.198))
    middle=(.074*np.sin(1.67*x+y*.49)+.042*np.cos(2.7*y))*(1.-rho*.51)
    z=-np.cos(a)*(r.uniform(2.6,5.33)+.104*fiber-.461*spots)+middle
    return (np.column_stack((x,y,z)),f),dict(ovule=spots,grain=fiber,outer=np.sin(a)**.67)


def slices(s,bed,name,count,center,*,radius=39.,follow_surface=True,foundation=None):
    """Land a loose group on a cake, or in a soft base before it sets."""
    r=s.rng
    berry=name=='strawberry'
    if name not in ('strawberry','banana'): raise ValueError('Unknown fruit')
    if berry:
        food=s.ingredient('Strawberries',167762,.914)
        material=berries_surface()
    else:
        food=s.ingredient('Banana',173944,.949)
        material=banana_surface()
    bed.density=s.entries[food]['density_g_cc']
    soft=hasattr(bed,'load_surface')
    surface=bed.z.copy() if foundation is None else foundation
    if soft:
        reference=float(np.median(bed.free[bed.allowed]))
        ceiling=reference+(24. if berry else 17.)
    # Encourage slices near the requested ring even when a tall stack
    # would otherwise make the empty rim energetically preferable.
    phase=r.uniform(-pi,pi)
    width=r.uniform(12.0,15.2)
    for i in range(count):
        geo,attrs=strawberry(r) if berry else banana(r,width,phase)
        at=phase+tau*i/count+r.normal(0.,.198)
        dx=np.array([np.cos(at),np.sin(at)])
        dest=np.asarray(center)+dx*radius*r.uniform(.735,1.185)
        spin=r.normal(at,.688)
        tilt=pi if berry and r.random()<.258 else 0.
        rot=(tilt+r.normal(0,.105),r.normal(0,.158),spin)
        stamp=footprint(geo,rot,bed.step)
        shape=solid(geo)
        pose=np.array(Euler(rot).to_matrix())
        candidates=np.vstack((r.normal(dest,12.,(38,2)),r.normal(center,19.,(14,2)),[0.,0.]))
        if soft:
            candidates=np.vstack((candidates,r.uniform(-bed.mid*bed.step,bed.mid*bed.step,(58,2))))
        cost=(.156 if soft else .632)*np.linalg.norm(candidates-dest,axis=1)
        if follow_surface:
            x,y=np.clip(np.rint(candidates/bed.step).astype(int)+bed.mid,0,2*bed.mid).T
            cost-=np.where(np.isfinite(surface[y,x]),surface[y,x],0.)*.94
        pos=bed.drop(stamp,candidates,cost,stable_center=(pose@shape[2])[:2],patch=True,commit=False)
        if pos is None: raise ValueError('Fruit outside vessel')
        support=bed.load_surface(stamp) if soft else bed.z
        tilted,xyz,_=settle(shape,pose,pos[:2],support,bed.step)
        rot=tuple(Matrix(tilted).to_euler())
        rested=footprint(geo,rot,bed.step)
        final=bed.drop(rested,xyz[:2],embed=.016 if soft else .056,
                       ceiling=ceiling-(tilted@shape[2])[2] if soft and s.entries[food]['count'] else None)
        if final is None:
            if soft and s.entries[food]['count']: continue
            raise ValueError('Fruit did not settle')
        ob=s.mesh(name,geo,material,final,rot,food)
        for key,values in attrs.items(): attribute(ob,key,values)
    return food
