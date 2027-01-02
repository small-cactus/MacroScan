"""Hollow extruded pasta and a separately weighed coating in shared solid space."""
from dataclasses import dataclass
from math import pi, tau, sin, cos
from functools import lru_cache
import numpy as np

from gravity import raster,settle
from shapes import attribute,shader_attr
from shaders import Surface
from implicit import value_noise


SAUCES={
    'marinara':('Marinara',171192,1.051),
    'ragu':('Fine meat sauce',{171192:34.,174158:16.,174034:35.,170001:6.,171413:9.},1.036),
    'pesto':('Basil pesto',171579,.976),
    'cheese':('Cheese sauce',171191,1.037),
    'cream':('Parmesan cream',{170859:52.,171265:32.,170848:12.,173410:4.},1.012)
}
SHAPES=('penne','rigatoni','elbows')
PASTA_DENSITY=1.073


def stock(r,cut,style):
    if cut=='penne':
        dimensions=dict(radius=r.uniform(5.40,6.45),length=r.uniform(37.,46.5),
                wall=r.uniform(1.74,2.14),bend=r.uniform(.091,.386),bevel=r.uniform(.54,.87))
    elif cut=='rigatoni':
        dimensions=dict(radius=r.uniform(6.92,8.06),length=r.uniform(29.,47.),
                wall=r.uniform(1.74,2.32),bend=r.uniform(.173,.476),bevel=.04)
    elif cut=='elbows':
        dimensions=dict(radius=r.uniform(4.82,6.39),length=r.uniform(29.,34.),
                wall=r.uniform(1.46,1.93),bend=r.uniform(1.67,2.29),bevel=.054)
    else: raise ValueError('Unknown die')
    limits={'pesto':(.228,.416),'ragu':(.177,.352),'marinara':(.449,.708),'cheese':(.441,.643),'cream':(.332,.545)}
    return dict(cut=cut,ribs=0 if cut=='elbows' else int(r.integers(14,20)),
                coating=r.uniform(*limits[style]),**dimensions)


@lru_cache(maxsize=12)
def pipe_faces(n,count):
    """Oriented closed strip, periodic in both extrusion and die coordinates.
    Match diagonals across the two surfaces of a coating.
    """
    j=np.arange(n*count)
    k=j+np.where(j%n==n-1,1-n,1)
    e=(j+n)%(n*count)
    f=(k+n)%(n*count)
    return np.vstack((np.stack([j,k,f],1),np.stack([j,f,e],1))).astype(np.int32)


def placed(t,a,r,shape):
    """A die with small variations in ovality, twist and longitudinal bend."""
    l,R=shape['length'],shape['radius']
    phase=shape['phase']
    y=r*np.cos(a)*(1.086+.087*np.sin(3.3*t+phase))
    oval=shape['flatten']+.104*np.sin(6.31*t+phase)+.054*np.cos(2.*a+phase)
    z=r*np.sin(a)*oval+.101*r*np.cos(2.*a+phase)+.053*r*np.sin(3.*a+t+phase)
    phi=.321*np.sin(4.12*t+phase)
    y,z=y*np.cos(phi)-z*np.sin(phi),y*np.sin(phi)+z*np.cos(phi)
    # Both knife cuts are in the same local plane as the curved axis.
    s=l*(t-.5)+shape['bevel']*y+.221*np.sin(4.*a+phase)+.121*np.cos(7.*a-phase)
    bend=shape['bend']
    radius=l/bend
    rad=s/radius
    x=(radius+y)*np.sin(rad)
    y=(radius+y)*np.cos(rad)-radius
    z+=.223*R*np.sin(4.1*t+phase)
    v=np.stack((x,y,z),axis=-1)
    return np.ascontiguousarray(v.reshape((-1,3)))


def dimensions(r,params):
    factors={k:v*r.uniform(.925,1.075) for k,v in params.items()
             if k in ('length','radius','wall','coating')}
    # Avoid pinching the inner bend even on short, plump macaroni.
    factors['bend']=min(params['bend']*r.uniform(.84,1.16),factors['length']/(factors['radius']*1.72))
    factors['bevel']=params['bevel']*r.uniform(-1.11,-.87)
    return dict(params,**factors,phase=r.uniform(0.,tau),flatten=r.uniform(.681,.958))


@dataclass
class Pair:
    noodle:tuple
    film:tuple
    profile:dict
    layer:np.ndarray
    grooves:np.ndarray
    body:tuple
    grams:float


def make_pair(r,params,rho):
    shape=dimensions(r,params)
    ribs=shape['ribs']
    # Four cross samples per longitudinal flute, separate inner surface,
    # two short curved lips. The narrow seam is dry where the knife cut.
    n=ribs*4 if ribs else 36
    steps=19 if not ribs else 13
    a=np.arange(n)[None,:]*tau/n
    l=shape['length']
    ts=np.linspace(.341/l,1.-.341/l,steps)[:,None]
    R=shape['radius']
    text=.18*np.sin(3.*a+shape['phase']+3.*ts)+.089*np.cos(8.3*ts-4.*a)
    outer=R+text
    if ribs:
        outer=outer+.124*np.cos(a*ribs+.318*np.sin(4.73*ts))
    inner=R-shape['wall']+.071*np.sin(3.77*ts-3.*a)
    def lip(index,end):
        tip=outer[index:index+1]
        inside=inner[index:index+1]
        z=np.array([.084,.0,.047,.182])[:,None]/l
        v=np.vstack((tip-.14,tip-.434,inside+.35,inside+.117))
        if end: return 1.-z,v
        return z[::-1],v[::-1]
    tf,pf=lip(steps-1,True)
    tb,pb=lip(0,False)
    u=np.vstack((ts,tf,ts[::-1],tb))
    radii=np.vstack((outer,pf,inner[::-1],pb))
    p=placed(u,a,radii,shape)
    f=pipe_faces(n,len(u))
    # Carry sauce across each bevel and into the bore. The core is a
    # periodically stitched profile, so the coating below has the same
    # lateral diagonals even across the end-to-start join of the dry mesh.
    depth=min(4,steps//3)
    first=steps*2+4-depth
    last=steps+4+depth
    rows=np.r_[np.arange(first,len(u)),np.arange(last)]
    t,radius=u[rows],radii[rows]
    dry=placed(t,a,radius,shape)
    cloud=value_noise(dry,4.57,r).reshape(radius.shape)
    grain=value_noise(dry,1.82,r).reshape(radius.shape)
    fraction=1.01+.534*cloud+.291*grain
    groove=np.zeros_like(radius)
    if ribs:
        flute=np.cos(a*ribs+.318*np.sin(4.73*t))
        fraction-=.178*flute
        # Carry the actual curved die phase through the surface shaders.
        # The grooves stop on the knife cut and do not cross the bore.
        outside=slice(depth+4,depth+4+steps)
        groove[outside]=.5-.5*flute[outside]
    # Thicker pulp gathers between ribs. Stay away from the bore rim
    # where a single overhang could invert the tiny annular bevels.
    pulp=np.maximum(0.,cloud+.631*grain-.33)
    bare=np.maximum(0.,.618-pulp)
    shaped=1.+.672*np.minimum(1.45,pulp)**1.61-.467*bare
    region=depth+4
    q=np.clip((t-.061)*9.,0.,1.)*np.clip((.939-t)*9.,0.,1.)
    outer_rows=slice(region,region+steps)
    fraction[outer_rows]+=q[outer_rows]*(shaped[outer_rows]-1.)
    weight=np.r_[np.linspace(.157,.4,depth),[.46,.542,.613,.72],
                 np.ones(steps),[.72,.613,.542,.46],np.linspace(.4,.157,depth)]
    thickness=shape['coating']*np.clip(fraction,.098,3.48)*weight[:,None]
    # Outward normals in the axial cross section. Preserve positive
    # ordering through each round lip even with a thick spot of sauce.
    slope=np.array([-pi]*depth+[-2.91,-2.31,-1.441,-.717]+
                   [0.]*steps+[.717,1.441,2.31,2.91]+[pi]*depth)[:,None]
    def layer(h):
        return placed(t+np.sin(slope)*h/l,a,radius+np.cos(slope)*h,shape)
    wet=layer(thickness+.006)
    inner_skin=layer(.006)
    tube=np.vstack((wet,inner_skin))
    face=pipe_faces(n,len(rows))
    lateral=face[(face//n).max(1)-(face//n).min(1)==1]
    offset=len(wet)
    # Omit the periodic wrap along the length, then join both edges.
    shell=[]
    for j in range(n):
        i=(j+1)%n
        for start,flip in ((0,False),(offset-n,True)):
            u0,v0=start+j,start+i
            for tri in ((v0,u0,u0+offset),(v0,u0+offset,v0+offset)):
                shell.append(tri[::-1] if flip else tri)
    coat=np.vstack((lateral,lateral[:,::-1]+offset,np.asarray(shell,np.int32)))
    v=np.vstack((p,tube))
    faces=np.vstack((f,coat+len(p)))
    # Signed tetrahedral moments for the bonded parts. A pesto coating
    # has a different density from the semolina and changes the load center.
    coords,indices=np.ascontiguousarray(v),np.ascontiguousarray(faces,dtype=np.int32)
    a,b,c=v[faces].transpose(1,0,2)
    volumes=np.einsum('ij,ij->i',a,np.cross(b,c))/6000.
    if not np.isfinite(volumes).all() or volumes[:len(f)].sum()<=0 or volumes[len(f):].sum()<=0:
        raise ValueError('Invalid pasta volume')
    masses=volumes*np.where(np.arange(len(faces))<len(f),PASTA_DENSITY,rho)
    com=np.average((a+b+c)*.25,0,weights=masses)
    g=masses.sum()
    return Pair((p,f.tolist()),(tube,coat.tolist()),shape,np.tile(thickness.ravel(),2),
                np.tile(groove.ravel(),2),(coords,indices,com),float(g))


def finishes(style,r):
    pasta=Surface('hydrated semolina','ffcf75',.312,scatter=1.46,coat=.14)
    pore=pasta.noise(.746,3,.361)
    grain=pasta.noise(4.31,5,.641)
    colour=pasta.ramp(pasta.mix(grain,pore,.21),[(.14,'da9e48'),(.46,'f5c67b'),(.834,'ffe097')])
    tint={'marinara':'c15514','ragu':'f1bb68','pesto':'718416','cheese':'f5900a','cream':'fff2d6'}[style]
    pasta.set('Base Color',pasta.mix(colour,tint,pasta.ramp(grain,[(.15,.084),(.713,.693)])))
    pasta.set('Roughness',pasta.ramp(grain,[(.25,.163),(.78,.385)]))
    pasta.bump(pore,.073,.346).bump(grain,.17,.411)
    m=Surface(style,'ffcf75',.263,scatter=.538,coat=.248)
    m.set('Coat IOR',1.464)
    depth=shader_attr(m,'coating')
    groove=shader_attr(m,'groove')
    # An oil meniscus collects against the extrusion. Pulp obscures it
    # in the thickest patches and the liquid pool has no die pattern.
    furrow=m.math('MULTIPLY',m.math('POWER',groove,3.71),m.ramp(depth,[(.28,.996),(.81,.11)]))
    # Colored transmittance makes the pasta visible in the thinnest areas.
    k={'ragu':1.377,'pesto':7.413,'marinara':4.495,'cream':3.65,'cheese':4.21}[style]
    opacity=m.math('SUBTRACT',1.,m.math('EXPONENT',m.math('MULTIPLY',depth,-k)))
    grain=m.noise(2.81,5,.747)
    colour=m.noise(14.,4,.671)
    oil=m.noise(6.7,6,.336)
    spice=m.cells(.992 if style=='pesto' else 1.63)
    saturate=m.mix(colour,grain,.56)
    palette={
        'marinara':['521200','951d00','be3404','cf4507','ef6b0a'],
        'ragu':['74341e','a05823','b96b35','d78b48','f2b966'],
        'pesto':['172402','364706','58631b','829326','afb33f'],
        'cream':['bd914f','d7ae6e','edd49e','f9e7bf','fffae6'],
        'cheese':['ab4412','e57804','f29a06','ffb92a','ffd974']
    }[style]
    body=m.ramp(saturate,list(zip((.201,.364,.501,.617,.811),palette)))
    # On wet pasta semolina remains pale under a thin glaze. Faint
    # starch granules vary independently from the low-frequency dye.
    semolina=m.noise(.658,3,.34)
    base=m.ramp(m.mix(grain,semolina,.648),[(.163,'dfa55c'),(.501,'f7c980'),(.831,'ffdd96')])
    col=m.mix(base,body,opacity)
    col=m.mix(col,body,m.math('MULTIPLY',furrow,.177))
    if style in ('pesto','marinara','ragu'):
        roughness=m.mix(oil,grain,.381)
        herb=m.ramp(m.noise(1.64 if style=='pesto' else 2.67,2,.531),
                    [(.187,.941),(.24 if style=='pesto' else .222,.68),(.374 if style=='pesto' else .283,0.)])
        col=m.mix(col,'0d2301' if style=='pesto' else '423006',herb)
        fruit=m.ramp(grain,[(.695,0.),(.752,.867)])
        col=m.mix(col,'bcbc5d' if style=='pesto' else 'af1300',fruit)
        m.bump(herb,.151,.47).bump(fruit,.131,.65)
    else:
        roughness=grain
    if style in ('ragu','marinara','pesto'):
        # The sauce carries a fine suspended phase, in addition to the
        # large individually labeled pieces. Resolve fibers at a wet surface.
        crumb=m.noise(2.31,4,.565)
        grainy=m.ramp(crumb,[(.154,.839),(.342,.752),(.401,0.)])
        pulp=m.ramp(depth,[(.139,0.),(.531,.419),(.871,.883)])
        clump=m.math('MULTIPLY',m.math('ADD',pulp,.185),grainy)
        shade={'pesto':'293503','marinara':'801101','ragu':'613119'}[style]
        col=m.mix(col,shade,clump)
        bits=m.ramp(m.noise(.866,3,.674),[(.212,.912),(.289,.413),(.333,0.)])
        col=m.mix(col,shade,bits)
        m.bump(clump,.161,.374).bump(bits,.063,.42)
    if style!='cheese' and r.random()<.87:
        pepper=m.ramp(spice,[(.04,.983),(.105,.788),(.151,0.)])
        col=m.mix(col,'231109',pepper)
        m.bump(pepper,.138,.62)
    m.set('Base Color',col)
    # Break up the specular footprint at two scales. Large uniform
    # reflections make cooked tubes read as solid plastic.
    pebbles=m.noise(1.22,3,.427)
    lenses=m.ramp(m.cells(.957),[(.112,.97),(.316,.11),(.369,0.)])
    glints=m.mix(lenses,pebbles,.432)
    slope=m.mix(roughness,pebbles,.643)
    m.set('Roughness',m.ramp(slope,[(.314,.104),(.497,.208),(.681,.38)]))
    m.set('Coat Roughness',m.ramp(glints,[(.173,.221),(.31,.118),(.524,.071)]))
    m.set('Coat Weight',m.ramp(glints,[(.11,.224),(.331,.701),(.557,.83)]))
    m.transmit_shadows((.841,.76,.478),translucent=.132)
    m.bump(oil,.097,.411).bump(grain,.19,.582)
    m.bump(pebbles,.24,.712).bump(lenses,.156,.784).bump(semolina,.097,.536)
    m.bump(m.math('SUBTRACT',1.,furrow),.071,.693)
    m.set('Coat Normal',m.p.inputs['Normal'].links[0].from_socket)
    pasta.transmit_shadows((.486,.349,.121),translucent=.227)
    return pasta.mat,m.mat


def batch(seed,style,cut=None):
    """A reproducible inventory, partitioned independently of the vessel,
    the view and how many bowlfuls are already gone.
    """
    r=np.random.default_rng([seed,50041])
    choose=str(r.choice(SHAPES))
    params=stock(r,cut or choose,style)
    count=int(r.choice([2,3,4],p=[.446,.398,.156]))
    amount=r.triangular(145.,225.,289.)
    library=[make_pair(r,params,SAUCES[style][2]) for _ in range(19)]
    plan=[]
    for i in range(count):
        grams=0.
        target=amount*r.uniform(.861,1.128)
        while True:
            index=int(r.integers(len(library)))
            inc=library[index].grams
            if grams+.5*inc>=target: break
            plan.append(dict(id=len(plan)+1,portion=i+1,die=index))
            grams+=inc
    return params,count,library,plan


def sauce_budget(seed,count,plan,library,style):
    """Allocate retained liquid by weighed portion, independent of plating."""
    r=np.random.default_rng([seed,3425])
    lo,hi={'pesto':(.017,.047),'cream':(.067,.146),'ragu':(.037,.108),'marinara':(.076,.151),
           'cheese':(.069,.121)}[style]
    fraction=r.uniform(lo,hi)
    return {i:round(sum(library[g['die']].grams for g in plan if g['portion']==i)
                    *fraction*r.uniform(.87,1.15),5) for i in range(1,count+1)}


def pooled(s,bed,kind,material,key,by_portion):
    """Simulate runoff over an empty vessel, then divide the final column
    thicknesses by portion. This keeps exact dose accounting across transfers.
    """
    import cv2
    from liquid import flow,sheet,deposit
    from shapes import waves
    r=np.random.default_rng([s.seed,4965])
    c=bed.coords[::4]
    base=bed.z[::4,::4].copy()
    base[~np.isfinite(base)]=180.
    step=c[1]-c[0]
    radius={'bowl':56.,'skillet':100.,'plate':80.}[kind]
    total=sum(by_portion.values())
    size=radius*np.clip((total/(.00315*radius**2))**.208,.59,1.04)
    a,b=np.meshgrid(c,c)
    x,y=a-r.uniform(-7.,7.),b-r.uniform(-7.,7.)
    t=np.arctan2(y,x)
    edge=np.clip(1.+waves(r,t,[(1,5,.086),(6,14,.034),(15,41,.019),(50,83,.015)]),.57,1.38)
    cloud=cv2.GaussianBlur(r.normal(size=a.shape),(0,0),r.uniform(1.2,2.5))
    border=1.-np.hypot(x,y)/(size*edge)+.439*cloud
    initial=np.clip(border*6.1,0.,1.)*(1.+.625*cloud)
    # A few displaced drops near the edge of the serving spoon.
    spoon=r.uniform(0.,tau)
    for _ in range(r.integers(2,16)):
        theta=spoon+r.normal(0.,.469)
        xx,yy=r.uniform(.93,1.38)*size*np.array([cos(theta),sin(theta)])
        initial+=r.uniform(.163,.713)*np.exp(-((x-xx)**2+(y-yy)**2)/r.uniform(.854,8.75))
    initial[np.hypot(a,b)>bed.coords[-1]-10.]=0.
    initial*=1000.*total/(step**2*initial.sum())
    wet=flow(base,initial,41,mobility=.76,pinning=.036)
    wet[np.hypot(a,b)>bed.coords[-1]-6.]=0.
    v,f=sheet(c,base.astype(float)+.022,wet.astype(float),threshold=.069)
    n=len(v)//2
    # Renormalize the actual closed triangulation; threshold losses at
    # dry edges and the background grid phase must not alter labeled mass.
    a,b,d=v[np.asarray(f)].transpose(1,0,2)
    cc=np.einsum('ij,ij->',a,np.cross(b,d))/6000.
    h=(v[n:,2]-v[:n,2])*total/cc
    offset=0.
    records=[]
    for unit,amount in sorted(by_portion.items(),reverse=True):
        layer=v.copy()
        layer[:n,2]+=offset*h
        offset+=amount/total
        layer[n:,2]=v[:n,2]+offset*h
        ob=deposit(s,'sauce pool',(layer,f),material,key)
        attribute(ob,'coating',np.tile(h,2))
        records.append(dict(portion=unit,part=ob.pass_index,dose_cc=amount,
                            meshed_cc=s.parts[ob.pass_index]['volume_cc']))
    v[n:,2]=v[:n,2]+h
    bed.cast((v,f))
    return dict(portions=records,grid_mm=step,flow_cc=float(wet.sum()*step**2/1000.),wet_mesh_cc=cc)


def scatter(r,kind):
    # Smaller offset radius in a bowl. Use a radial potential that
    # discourages overspill without aligning each tube to the rim.
    R={'plate':91.,'bowl':71.,'skillet':108.}[kind]
    az=r.uniform(0,tau,61)
    radius=np.sqrt(r.random(len(az)))
    xy=np.column_stack((radius*np.cos(az),radius*np.sin(az)))*R
    xy[-1]=0.
    attract=r.uniform(-.241,.241,2)*R
    penalty=r.uniform(.73,2.12)*np.sum(((xy-attract)/R)**2,1)
    if kind=='plate': penalty+=12.1*radius**3
    return xy,penalty


def turn_travel(dispersion,initial,final):
    """Horizontal RMS slip in mm if the center of mass does not translate."""
    delta=(final-initial)[:2]
    return float(np.sqrt(np.maximum(0.,np.trace(delta@dispersion@delta.T))))


def deposit(bed,body,kind,r):
    from mathutils import Euler
    roll=r.uniform(-pi,pi)
    yaw=r.uniform(-pi,pi)
    pitch=r.normal(0.,.196)
    rotation=np.asarray(Euler((roll,pitch,yaw)).to_matrix())
    points,cost=scatter(r,kind)
    # A short roll or yaw as the piece falls can let it nest between
    # neighbors. Compare the potential energy gain against friction from turning
    # the ends of the noodle. Divide energy by weight to compare in mm.
    v=body[0]-body[2]
    dispersion=v.T@v/len(v)
    best=np.inf
    pose=rotation
    turn=0.
    for step in (0.,.743,-.669):
        mat=np.asarray(Euler((roll+.561*step,pitch*(1.-.72*abs(step)),yaw+step)).to_matrix())
        stamp=raster(body,mat,bed.step)
        pos=bed.drop(stamp,points,cost,commit=False)
        if pos is None: continue
        slip=turn_travel(dispersion,rotation,mat)
        j=np.argmin(np.sum((points-pos[:2])**2,axis=1))
        height=pos[2]+(mat@body[2])[2]+.33*slip+cost[j]
        if height<best: pose,best,turn=mat,height,float(slip)
    pos,angles,support=place(bed,body,pose,points,cost,patch=False)
    return pos,angles,dict(**support,initial_euler_rad=[roll,pitch,yaw],turn_travel_mm=turn)


def place(bed,body,rotation,points,penalty,*,patch=True):
    from mathutils import Euler,Matrix
    initial=raster(body,rotation,bed.step)
    phi=np.arange(32)*pi/16
    directions=np.array([np.cos(phi),np.sin(phi)])
    center=(rotation@body[2])[:2]
    possible=[]
    for attempt in range(15 if patch else 21):
        if len(points)==0: break
        if patch and attempt and attempt%3==0:
            # Crumbles can turn onto a different facet before coming to
            # rest. Moving sideways alone won't fix a pointed bottom.
            rotation=np.asarray(Euler((1.147,-.391,.774)).to_matrix())@rotation
            initial=raster(body,rotation,bed.step)
            center=(rotation@body[2])[:2]
        elif not patch and attempt in (9,15):
            # Let a precarious tube roll about its own long axis. Try
            # a different set of contacts before accepting an overhang.
            rotation=rotation@np.asarray(Euler((1.18,.059,-.194)).to_matrix())
            initial=raster(body,rotation,bed.step)
            center=(rotation@body[2])[:2]
        site=bed.drop(initial,points,penalty,stable_center=center,patch=patch,commit=False)
        if site is None: break
        other=np.linalg.norm(points-site[:2],axis=1)>5.
        points,penalty=points[other],penalty[other]
        basis,at,drop=settle(body,rotation,site[:2],bed.z,bed.step)
        euler=tuple(Matrix(basis).to_euler())
        basis=np.asarray(Euler(euler).to_matrix())
        placed=raster(body,basis,bed.step)
        pos=bed.drop(placed,[at[:2]],commit=False)
        if pos is None: continue
        i,j=np.rint(at[:2]/bed.step).astype(int)+bed.mid
        h=pos[2]+placed.bottom-bed.z[j+placed.y,i+placed.x]
        foot=h<.392
        d=np.stack((placed.x[foot],placed.y[foot]),1)*bed.step-(basis@body[2])[:2]
        # Don't rely on an isolated point at a flute or at the grazing
        # edge of another piece. Such a hit can vanish under resampling.
        projections=d@directions
        margin=float(projections.max(axis=0).min())
        support=min(len(d),3)
        robust=float(np.partition(projections,-support,axis=0)[-support].min())
        area=foot.sum()*bed.step**2
        possible.append((robust,margin,area,placed,euler,pos,drop))
        if robust>=.16 and margin>=.51 and area>=1.54: break
    if not possible: raise ValueError('No landing on this dish')
    robust,margin,area,placed,euler,pos,drop=max(possible,key=lambda x:
        (min(0.,x[1]),min(.15,x[0]),min(.52,x[1]),x[2]))
    pos=bed.drop(placed,[pos[:2]],embed=.028)
    return pos,euler,dict(drop_mm=drop,bearing_mm=margin,redundant_mm=robust,
                          contact_mm2=area,trials=len(possible))


def pasta(s,base,kind):
    from shapes import dish_bed
    serving=getattr(s,'serving',None)
    served=getattr(s,'served',0)
    params,count,library,plan=batch(s.seed,s.menu,getattr(s,'cut',None))
    if kind=='skillet':
        if serving is not None or not 0<=served<count: raise ValueError(f'This batch has {count} portions')
    else:
        serving=1 if serving is None else serving
        if served or not 1<=serving<=count: raise ValueError(f'This batch has {count} portions')
    r=np.random.default_rng([s.seed,59441])
    step=.397
    bed=dish_bed(kind,base,step)
    pasta_mat,sauce_mat=finishes(s.menu,r)
    name,source,density=SAUCES[s.menu]
    core=s.ingredient(params['cut'].capitalize(),169751,PASTA_DENSITY)
    coat=(s.mixture(name,source,density) if isinstance(source,dict) else s.ingredient(name,source,density))
    budget=sauce_budget(s.seed,count,plan,library,s.menu)
    doses={k:x for k,x in budget.items() if k>served and (not serving or k==serving)}
    pool=pooled(s,bed,kind,sauce_mat,coat,doses)
    records=[]
    from pasta_extras import Toppings
    mix=Toppings(s,bed,count,kind,plan)
    # Deposit in reverse portion order. Removing the last pile cannot
    # strand a piece on supports that have disappeared.
    for item in reversed(plan):
        if serving and item['portion']!=serving: continue
        if item['portion']<=served: continue
        key=item['die']
        pair=library[key]
        p,angles,drop=deposit(bed,pair.body,kind,r)
        dry=s.mesh('tube',pair.noodle,pasta_mat,p,angles,core,cache=('tube',key))
        film=s.mesh('coating',pair.film,sauce_mat,p,angles,coat,cache=('sauce',key))
        if 'coating' not in film.data.attributes:
            attribute(film,'coating',pair.layer)
            attribute(film,'groove',pair.grooves)
        records.append(dict(**item,core=dry.pass_index,coat=film.pass_index,**drop))
        mix.toss(item['id'])
    s.solver=dict(engine='extruded_pasta_v1',step_mm=step,style=s.menu,die=params,batch_size=count,
                  serving=serving,served=served,inventory=plan,units=records,pool=pool,budget_cc=budget,
                  profiles=[g.profile for g in library],pasta_id=core,sauce_id=coat,
                  mix_ins=mix.stock,extra_ingredients=mix.keys,extras=mix.labels)
    s.frame_width_mm={'plate':246.,'skillet':291.,'bowl':205.}[kind]
    return float(np.percentile(bed.z[np.isfinite(bed.z)],86))
