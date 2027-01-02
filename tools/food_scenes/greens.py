"""Flexible cut greens. Sheet bending is solved at fixed projected coordinates."""
from functools import lru_cache
from math import pi,tau
import numpy as np

from layers import drape
from salad import pose,put
from shaders import Surface
from shapes import shader_attr,heights
from implicit import value_noise


def gravity_sheet(surface,rest,load,*,stretch=1.2,stiffness=.72,steps=62):
    """Projected descent of a loaded, pre-curved leaf against a rigid obstacle.

    Height and rest shape are in mm. Stretch resists changes of slope and
    stiffness resists changes of second differences in the two material axes.
    The dimensionless load is proportional to the local patch area. In-plane
    sliding is neglected. Enforce the obstacle at every iteration.
    """
    if surface.shape!=rest.shape or min(rest.shape)<3 or np.any(np.asarray(load)<0.) or min(stretch,stiffness)<=0:
        raise ValueError('Invalid sheet or material')
    delta=np.asarray(surface,dtype=float)-rest
    # Conservative Lipschitz bound for first and second derivatives.
    step=.99/(8.*stretch+32.*stiffness)
    x=delta.copy()
    y=x
    for it in range(steps):
        g=np.broadcast_to(np.asarray(load,dtype=float),x.shape).copy()
        for a,f in ((y,g),(y.T,g.T)):
            d=a[1:]-a[:-1]
            s=stretch*d
            b=stiffness*(d[1:]-d[:-1])
            s[:-1]-=b
            s[1:]+=b
            f[:-1]-=s
            f[1:]+=s
        new=np.maximum(delta,y-step*g)
        y=new+(it/(it+3.))*(new-x)
        x=new
    return x+rest


@lru_cache(maxsize=8)
def sheet_faces(n,m):
    v=np.arange(n*m).reshape(n,m)
    i=v[:-1,:-1].ravel()
    t=np.vstack([i+offset for offset in (0,m,m+1,1)]).T
    top=np.vstack((t[:,[0,1,2]],t[:,[0,2,3]]))
    edge=np.r_[v[:-1,0],v[-1,:-1],v[:0:-1,-1],v[0,:0:-1]]
    j=np.roll(edge,-1)
    rim=np.column_stack((edge,j,j+n*m,edge+n*m))
    return np.vstack((top[:,::-1],top+n*m,rim[:,[0,1,2]],rim[:,[0,2,3]])).tolist()


KINDS={
    'rocket':('Arugula',169387,['1e400d','3c691c','86a846'],'a9c978'),
    'spinach':('Baby spinach',168462,['08220c','214b1d','55752b'],'759d52'),
    'red':('Red leaf lettuce',168431,['270f1b','56242f','934343'],'b56169'),
    'green':('Green leaf lettuce',169249,['25480a','678624','b6bc58'],'ccdb85'),
    'cos':('Romaine',169247,['173613','578921','b1ca39'],'e6e9af'),
}


def greens_mat(kind,r,wet=False):
    name,_,palette,stem=KINDS[kind]
    s=Surface(name,palette[1],.351,scatter=.24,coat=.123 if wet else .052)
    ribs=shader_attr(s,'veins')
    crown=shader_attr(s,'maturity')
    n=s.noise(7.9,4,.671)
    grain=s.noise(.617,3,.421)
    shade=s.mix(n,crown,.56)
    albedo=s.ramp(shade,list(zip((.215,.479,.82),palette)))
    if kind in ('red','cos','green'):
        albedo=s.mix(albedo,'9daa50' if kind=='red' else 'dce198',
                      s.ramp(crown,[(.06,.86),(.414,0.)]))
    veinlets=s.ramp(s.cells(2.3,edges=True),[(.001,.097),(.048,0.)])
    albedo=s.mix(albedo,stem,s.math('ADD',ribs,veinlets))
    s.set('Base Color',albedo)
    s.set('Roughness',s.ramp(s.mix(n,grain,.41),[(.12,.151),(.5,.293 if wet else .328),(.76,.45)]))
    s.set('Coat Roughness',r.uniform(.121,.198))
    s.bump(s.noise(4.03),.441,.72).bump(veinlets,.083,.41).bump(ribs,.291).bump(grain,.073,.52)
    s.transmit_shadows((.138,.029,.057) if kind=='red' else (.062,.146,.017),translucent=.217)
    return s.mat


def material_sheet(kind,r,length,*,chopped=False):
    """Midrib coordinates. Vary the two margins independently. Each row
    maps monotonically across the leaf, even at the narrowest lobe.
    """
    u,v=np.meshgrid(np.linspace(0.,1.,53),np.linspace(-1.,1.,21),indexing='ij')
    side=np.sign(v)
    s=r.uniform(-.13,.137)
    fork=r.uniform(-.16,.16)
    phi=r.uniform(0.,tau)
    age=r.uniform(.15,.85)
    x=length*(u-.5)
    phase=tau*(r.uniform(4.,7.8)*u+fork*side)
    edge=.027*np.sin(19.3*u+side)+.018*np.sin(28.9*u+side*phase*.27)
    if kind=='rocket':
        width=length*r.uniform(.173,.24)
        notch=.267+.717*(.5+.5*np.cos(phase*.812))**.68
        mask=.07+.93*np.clip((u-.18)*26.,0.,1.)
        section=mask*(.025+np.sin(pi*u)**.56)*(.61+.48*u)
        section*=notch+(1.-notch)*np.clip(9.*(u-.67),0.,1.)
        rip=.29
    elif kind=='spinach':
        width=length*r.uniform(.211,.314)
        t=np.clip((u-.176)/.824,0.,1.)
        section=.025+np.sin(t*pi)**.619*(1.16-.44*t)
        rip=.48
    else:
        lettuce=kind!='cos'
        width=length*r.uniform(.226,.349) if lettuce else length*r.uniform(.163,.275)
        t=u**1.54
        section=.03+np.sin(t*pi)**.452
        section+=.368*(1.-u)**5
        lobes=phase*.531-.64*side+.876*np.sin(4.81*u+.33*phase)*side
        strength=(.081 if kind=='green' else .101) if lettuce else .041
        section*=1.+strength*np.sin(lobes+.26*np.sin(18.*u))
        rip=1. if lettuce else .61
    torn=chopped and kind in ('cos','green','red')
    if torn:
        # A handful of romaine contains pieces from the pale stem
        # through to the softer, fluted crown. Cutting across ribs
        # leaves a finite width at both ends of the leaf section.
        low=r.uniform(.02,.614)
        high=r.uniform(low+.172,min(1.,low+.55))
        t=low+(high-low)*u
        rip=r.uniform(.674,1.59)*(.47+t)
        width=length*r.uniform(.172,.429)
        section=.193+np.sin(t**1.35*pi)**.57
        a=np.sin(phase*.869+side*phi+1.61*np.sin(phase*.382))
        b=np.cos(phase*2.24+fork+3.6*side)
        section*=np.clip(1.+rip*(.119*a+.074*b)+.059*np.sin(phase*3.18),.47,1.38)
        edge+=.077*np.cos(phase*1.45+.792*side)
    half=np.maximum(.59,width*section*(1.+edge*abs(v)))
    y=half*v+length*(.073*np.sin(4.*u+phi)+s*(u-.5)**2)
    # Fine side branches run at a shallow angle into the blade.
    ribs=abs(half*v)
    branch=length*u/r.uniform(5.43,8.24)-.151*ribs-.006*ribs**2+side*.114
    axis=np.exp(-(ribs/(.327+1.04*(1.-u)**2))**2)
    locus=t if torn else u
    if torn:
        axis=np.exp(-(ribs/(.532+3.434*(1.-locus)**2))**1.53)
    veins=np.clip(.849*axis*(1.-.708*locus)+
                  .379*np.exp(-((branch-np.rint(branch))/.062)**2)*(1.-.85*abs(v)),0.,1.)
    curl=.62*np.sin(phase*.76+phi+2.32*v)+.21*np.sin(phase*1.47+v-ribs*.091)+.11*np.sin(phase*2.37)
    ridge=width*(r.uniform(-.137,.689)*abs(v)+.46*v*np.cos(4.6*u+phi))
    shape=section*(ridge+rip*width*.293*curl*abs(v)**2.21)
    shape+=length*(r.uniform(-.191,.133)*np.sin(pi*u)+.087*u*np.cos(4.2*u+phi))
    if torn:
        # Crispy, unbraced edges buckle on either side of the midrib.
        shape+=width*(.219*axis+.187*np.cos(phase*.38+v)*v**2)
        shape+=.719*np.sin(phase*.907+v*3.16)*rip*abs(v)
    local=np.column_stack((x.ravel(),y.ravel(),np.zeros(x.size)))
    shape+=.226*value_noise(local,3.4,r).reshape(x.shape)+veins*.32
    # The thinnest unbraced margins cannot hold a sharp point. Spread
    # curvature along the blade while keeping both attachment ends fixed.
    for _ in range(2):
        for field in (y,shape):
            field[1:-1]=.251*(field[2:]+field[:-2])+.498*field[1:-1]
    # The projected mass of each material patch stays fixed in the
    # solver. Curled parts contain more tissue per horizontal area.
    dx=np.gradient(x,axis=0)
    dy=np.gradient(y,axis=1)
    vz=np.gradient(shape,axis=1)/dy
    uz=(np.gradient(shape,axis=0)-np.gradient(y,axis=0)*vz)/dx
    metric=np.sqrt(1.+np.minimum(5.,vz**2+uz**2))
    lamina=r.uniform(.317,.543) if kind!='cos' else r.uniform(.471,.793)
    thickness=metric*(lamina+(1.549 if torn else .769)*axis*(1.-locus)**2+.148*veins)
    mature=np.clip(.158+.436*locus+age*.314+r.normal(0.,.024,x.shape),0.,1.)
    return x,y,shape,thickness,veins,mature


def toss(s,bed,center,angle,*,radius=(37.,26.),kinds=('green','red','spinach'),count=24,
         scale=1.,wet=False,dressing=None):
    """Toss a side salad, favoring lower-energy landings in the same area."""
    r=s.rng
    materials={} if dressing is None else dressing.materials
    records={} if dressing is None else dressing.leaves
    ring=np.asarray(radius)
    for j in range(count):
        kind=str(r.choice(kinds))
        length=r.uniform(36.,64.)*scale
        chopped=(dressing is not None and kind in ('cos','green','red') and r.random()<.749)
        if chopped: length*=r.uniform(.534,.921)
        x,y,shape,thick,veins,mature=material_sheet(kind,r,length,chopped=chopped)
        limit=bed.coords[-1]-3.-np.max(np.hypot(x,y))
        turn=r.uniform(0.,tau)
        a,b=pose(x,y,(0.,0.),turn)
        free=r.uniform(0.,tau,14)
        reach=np.sqrt(r.random(len(free)))
        positions=np.stack(pose(*[v*z*reach for v,z in zip((np.cos(free),np.sin(free)),ring)],
                                center,angle),axis=1)
        candidates=positions[np.linalg.norm(positions,axis=1)<limit]
        if not len(candidates):
            candidates=np.asarray([center])*min(1.,limit/np.maximum(1.,np.linalg.norm(center)))
        # Prefer support beneath the midrib and avoid piling a few leaves
        # into a tall stack. Keep a random first choice when heights agree.
        sample=np.s_[::5,::5]
        xx=a[sample]+candidates[:,0,None,None]
        yy=b[sample]+candidates[:,1,None,None]
        ground=heights(bed,xx,yy)
        load=ground-shape[sample]
        cost=.66*load.mean((1,2))+.34*load.max((1,2))+.154*np.arange(len(load))
        px,py=candidates[np.argmin(cost)]
        xx=a+px
        yy=b+py
        obstacle=drape(bed,xx.ravel(),yy.ravel(),slope=r.uniform(.84,1.43),
                       bend=r.uniform(1.13,2.237),clearance=.063).reshape(x.shape)
        density=np.maximum(.076,thick*np.gradient(y,axis=1))
        rest=gravity_sheet(obstacle,shape,density*r.uniform(.044,.167),stretch=r.uniform(1.32,2.36))
        if kind not in records:
            name,fdc,_,_=KINDS[kind]
            records[kind]=s.ingredient(name,fdc,.942)
            materials[kind]=greens_mat(kind,r,wet)
        bottom=rest.ravel()
        xyz=np.tile(xx.ravel(),2),np.tile(yy.ravel(),2),np.r_[bottom,bottom+thick.ravel()]
        args=(s,bed,KINDS[kind][0],xyz,sheet_faces(*x.shape),materials[kind],records[kind])
        fields=dict(veins=np.tile(veins.ravel(),2),maturity=np.tile(mature.ravel(),2))
        if dressing is None: put(*args,flexible=True,**fields)
        else: dressing.put(*args,**fields)
    return dict(method='loaded_leaf_v1',leaves=count,ingredients=records)
