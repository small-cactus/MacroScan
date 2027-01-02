"""Cut fruit, fresh cheese and basil. All lengths are in millimetres."""
from math import cos, sin, tau
import cv2
import numpy as np

from implicit import value_noise
from layers import drape,lower,balance
from shapes import disk, waves, attribute, shader_attr, dish_bed
from shaders import Surface
from liquid import sheet, flow, glaze, drain_edges
from seasoning import cracked_pepper


def pose(x,y,center,angle):
    return center[0]+x*cos(angle)-y*sin(angle),center[1]+y*cos(angle)+x*sin(angle)


def put(s,bed,name,xyz,faces,mat,food,*,flexible=False,**values):
    settle=balance if flexible else lower
    geo=settle(bed,np.column_stack(xyz),faces),faces
    ob=s.mesh(name,geo,mat,food=food)
    for key,array in values.items(): attribute(ob,key,array)
    bed.cast(geo)
    return float(np.max(geo[0][:,2]))


def flesh():
    m=Surface('tomato section','ce280e',.205,scatter=2.64,coat=.144)
    locule=shader_attr(m,'locule')
    seed=shader_attr(m,'pip')
    side=shader_attr(m,'pericarp')
    marrow=shader_attr(m,'heart')
    grain=m.noise(.81,3)
    knots=m.noise(7.3,4,.372)
    meat=m.ramp(knots,[(.208,'ae170b'),(.42,'e63921'),(.62,'fa4d34'),(.819,'fb8563')])
    skin=m.ramp(m.noise(14.,4),[(.22,'8f0905'),(.481,'ce1a09'),(.689,'e23107'),(.83,'fe5016')])
    gel=m.ramp(knots,[(.19,'742211'),(.42,'98190a'),(.674,'dd3b10'),(.79,'e7803a')])
    meat=m.mix(meat,'ffba78',marrow)
    meat=m.mix(meat,gel,locule)
    pip=m.ramp(grain,[(.19,'975a21'),(.57,'efe090'),(.78,'fff494')])
    meat=m.mix(meat,pip,seed)
    m.set('Base Color',m.mix(meat,skin,side))
    m.set('Roughness',m.mix(m.ramp(grain,[(.21,.16),(.72,.369)]),(.132,.132,.132,1.),locule))
    m.bump(grain,.081).bump(m.noise(3.83,detail=4),.153).bump(seed,.27,.612)
    return m.mat


def tomato(s,bed,center,angle,radius,height,food,mat):
    """A cut through a set of irregular chambers. Seeds sit in the
    gel and share a closed mesh and nutrient record with the fruit.
    """
    r=s.rng
    q,t,e,f=disk(232,69,12,paired_faces=True)
    top=.5-.5*np.cos(e)
    rim=waves(r,t,[(2,5,.026),(6,12,.012),(15,27,.004)])
    rad=(q+.019*np.sin(e))*(1.+rim)
    x,y=rad*np.cos(t)*radius,rad*np.sin(t)*radius*r.uniform(.897,1.037)
    p=np.column_stack((x,y,np.zeros_like(y)))
    fine=value_noise(p,1.34,r)
    wet=value_noise(p,5.71,r)
    chambers=int(r.integers(3,7))
    # A dense vascular core with radial septa and fleshy outer wall.
    core=r.uniform(.175,.322)
    ring=r.uniform(.73,.82)
    a=t+waves(r,t,[(1,2,.082),(3,5,.022)])+.089*np.sin(4.*q)
    arc=a*chambers/tau
    offset=(arc+.5)%1.-.5
    taper=np.sqrt(np.clip(1.-(offset/.455)**2,0.,1.))
    outer=ring+.032*wet+.021*fine
    inner=core+.039*wet+.153*np.exp(-(offset/.146)**2)
    chamber=(outer-inner)*(.14+.36*taper)
    d=np.minimum(chamber-np.abs(q-.5*(outer+inner)),.45-np.abs(offset))
    pocket=np.clip(d*16.+.44,0.,1.)
    pips=np.zeros_like(x)
    for i in range(chambers):
        # Two profuse, uneven rows of soft pale seeds flanking the core.
        for sign in (-1.,1.):
            for j in range(r.integers(3,6)):
                da=(arc-i-sign*r.uniform(.067,.342)+chambers*.5)%chambers-chambers*.5
                rr=r.uniform(core+.057,ring-.044)
                dq=(q-rr)*radius
                ds=da*rr*radius*tau/chambers
                turn=r.uniform(-1.1,1.1)
                u,v=pose(ds,dq,(0.,0.),turn)
                dist=(u/r.uniform(.68,1.033))**2+(v/r.uniform(1.21,1.89))**2
                pips=np.maximum(pips,np.clip(1.75-1.32*dist,0.,1.)*r.uniform(.63,.972))
    pips*=pocket
    heart=np.clip(1.-q/(core+.018)+.043*wet,0.,1.)**1.7
    # A shallow meniscus around the jelly, a slightly domed seed surface,
    # and narrow bands from the knife that cut the slice.
    drag=.037*np.sin(.966*y+x*.13+wet)
    thickness=height*(1.+.079*x/radius+.011*wet)+drag+.058*fine
    thickness-=pocket*(.27+wet*.107)-.32*pips
    px,py=pose(x,y,center,angle)
    base=drape(bed,px,py,slope=.397,bend=2.76)
    z=base+top*thickness
    return put(s,bed,'tomato slice',(px,py,z),f,mat,food,locule=pocket,pip=pips,
               heart=heart,pericarp=np.clip((rad-.973)*24.+np.sin(e),0.,1.))


def curd():
    m=Surface('moist mozzarella','fff8e4',.28,scatter=2.25,coat=.096)
    dimples=shader_attr(m,'curds')
    thread=m.noise(1.64,3,.287,stretch=(2.3,1,.72))
    milk=m.ramp(m.noise(9.,4),[(.228,'dfcda1'),(.436,'f4eddb'),(.725,'fffef7')])
    m.set('Base Color',m.mix(milk,'d1bf91',dimples))
    m.set('Roughness',m.ramp(thread,[(.21,.134),(.58,.243),(.721,.307)]))
    m.bump(thread,.128,.672).bump(m.math('SUBTRACT',1.,dimples),.398,.742).bump(m.noise(.65,3),.036,.452)
    return m.mat


def mozzarella(s,bed,center,angle,radius,height,food,mat):
    r=s.rng
    q,t,e,f=disk(145,36,13,paired_faces=True)
    top=.5-.5*np.cos(e)
    rim=waves(r,t,[(2,4,.046),(5,10,.021),(11,24,.012),(28,44,.004)])
    rad=(q+.068*np.sin(e))*(1.+rim)
    x,y=rad*np.cos(t)*radius,rad*np.sin(t)*radius*r.uniform(.844,1.047)
    p=np.column_stack((x,y,top*height))
    shape=value_noise(p,6.87,r)
    dimples=np.clip((value_noise(p,1.72,r)-.945)*1.76,0.,1.)
    thickness=height*(1.+r.uniform(-.133,.135)*x/radius+.036*shape)
    thickness-=.255*dimples+.119*value_noise(p,2.17,r)
    px,py=pose(x,y,center,angle)
    base=drape(bed,px,py,slope=.501,bend=2.04)
    z=base+top*thickness
    return put(s,bed,'mozzarella slice',(px,py,z),f,mat,food,curds=dimples)


def basil_mat():
    m=Surface('sweet basil','396320',.283,scatter=.326,coat=.055)
    veins=shader_attr(m,'veins')
    margin=shader_attr(m,'edge')
    leaf=m.ramp(m.noise(9.,4,.717),[(.181,'112808'),(.443,'1d490f'),(.648,'487815'),(.802,'89a72d')])
    speck=m.ramp(m.cells(1.036),[(.06,.79),(.148,.01)])
    leaf=m.mix(m.mix(leaf,'8aab25',speck), '608721',margin)
    m.set('Base Color',m.mix(leaf,'88a93c',veins))
    m.set('Roughness',m.ramp(m.noise(3.61),[(.26,.203),(.753,.441)]))
    m.bump(m.noise(3.7,4),.261).bump(veins,.19).bump(m.noise(.389),.027)
    return m.mat


def basil(s,bed,center,angle,size,food,mat):
    r=s.rng
    q,t,e,f=disk(112,31,6,paired_faces=True)
    x,y=q*np.cos(t),q*np.sin(t)
    edge=waves(r,t,[(2,5,.038),(7,11,.011),(15,23,.012)])
    u=x*(1.+edge)
    v=y*(1.+edge)*(1.-.367*u-.187*u**2)
    x,y=size*u,size*r.uniform(.445,.613)*v
    # Midrib, paired lateral veins, curled tip and book fold.
    x+=r.normal(0,.817)*v**2
    y+=r.uniform(-.12,.12)*x*u
    ribs=np.abs(v)
    axis=np.exp(-(v/.05)**2)
    branch=5.1*u-1.931*ribs-1.078*ribs**2+.094*np.sign(v)
    d=np.abs((branch+.5)%1.-.5)
    veins=(.709*axis+.287*np.exp(-(d/.111)**2))*(1.-.867*q)
    bend=1.19*ribs+.168*veins+1.01*np.sin(t*5.)*q**5
    bend+=r.uniform(1.,3.33)*np.maximum(0.,u)**2+.313*np.sin(t*13)*q**9
    bend+=.483*(1-np.cos(branch*tau))*(1.-q)*ribs
    px,py=pose(x,y,center,angle)
    rest=drape(bed,px,py,slope=.801,bend=1.314,clearance=.039)
    # A folded, thin solid. Paired vertical edges keep lamina thickness
    # independent of the slope of the plate or neighboring tomato.
    z=rest+bend-bend.min()+(.5-.5*np.cos(e))*(.184+.16*axis)
    return put(s,bed,'basil leaf',(px,py,z),f,mat,food,veins=veins,edge=np.clip((q-.96)*14.,0.,1.))


def dressing(s,bed,center,radius,*,vinaigrette=False):
    r=s.rng
    stride=2 if vinaigrette else 3
    c=bed.coords[::stride]
    step=bed.step*stride
    bottom=bed.z[::stride,::stride].astype(float)
    bottom[~np.isfinite(bottom)]=180.
    angle=r.uniform(0,tau)
    if vinaigrette:
        # A variable-speed hand pass with a few breaks in the trail.
        t=np.linspace(0.,1.,620)
        x=radius*(t-.5)*1.93
        y=radius*(np.sin(t*r.uniform(14.,26.))*.756+.064*np.cos(8.3*t))
        x,y=pose(x,y,center,angle)
        pts=np.rint((np.column_stack((x,y))-c[0])/step).astype(int)
        initial=np.zeros_like(bottom)
        drips=np.interp(t,np.linspace(0.,1.,22),r.uniform(-.34,1.,22))
        np.add.at(initial,(pts[:,1],pts[:,0]),np.maximum(drips,0.))
        initial=cv2.GaussianBlur(initial,(0,0),r.uniform(1.06,2.17)/step)
        cc=r.uniform(1.9,4.6)
        name,key,rho='Dark oil and vinegar dressing',171417,.996
        color,ior,k='372118',1.377,(.761,1.568,2.06)
    else:
        x,y=np.meshgrid(c-center[0],c-center[1])
        t=np.arctan2(y,x)
        radial=np.hypot(x,y)/(radius*(1.+waves(r,t,[(2,4,.075),(5,12,.058)])))
        rough=cv2.GaussianBlur(r.normal(size=x.shape),(0,0),2.31/step)
        initial=np.clip((.953-radial+.546*rough)*4.,0.,1.)
        initial*=.36+.618*(.5+.5*np.sin(x*.072+angle+np.cos(y*.136)))**3
        cc=r.uniform(3.2,8.4)
        name,key,rho='Olive oil',171413,.911
        color,ior,k='d7b946',1.466,(.072,.107,1.272)
    initial[np.hypot(*np.meshgrid(c,c))>c[-1]-5.]=0.
    initial*=1000.*cc/(np.sum(initial)*step**2)
    film=flow(bottom,initial,58,mobility=.88,pinning=.029)
    if vinaigrette: film=drain_edges(bottom,film,1.58)
    if abs(film.sum()/initial.sum()-1.)>.00002: raise ValueError('Lost dressing volume')
    geo=sheet(c,bottom+.019,film.astype(float),threshold=.047)
    food=s.ingredient(name,key,rho)
    mat=Surface(name,color,.165,transmission=1.)
    mat.set('IOR',ior).bump(mat.noise(5.1,3),.088)
    glaze(s,name,geo,mat,food,k)
    bed.cast(geo)
    return dict(ingredient=food,initial_cc=cc,simulated_cc=float(film.sum()*step**2*.001),
                meshed_cc=s.entries[food]['volume_cc'])


def caprese(s,base,kind):
    if s.menu=='cherry':
        from assemblies import add_cluster
        h=add_cluster(s,kind,base,'caprese')
        s.solver['menu']=s.menu
        return h
    r=s.rng
    bed=dish_bed(kind,base,.42)
    turn=r.uniform(0,tau)
    data=dict(menu=s.menu,engine='draped salad',step_mm=bed.step)
    data['oil']=dressing(s,bed,(0.,0.),r.uniform(66.,86.))
    red=s.ingredient('Sliced tomato',170457,.973)
    white=s.ingredient('Whole milk mozzarella',170845,1.042)
    green=s.ingredient('Sweet basil',172232,.78)
    peel,cheese,herb=flesh(),curd(),basil_mat()
    centers=[]
    leaves=[]
    height=base
    if s.menu=='stacked':
        n=int(r.choice([3,3,3,4]))
        radius=r.uniform(24.2,28.1 if kind=='board' else 31.5)
        layers=int(r.choice([3,3,4,5]))
        for i in range(n):
            a=turn+tau*i/n
            center=np.array([cos(a),sin(a)])*(radius+(18.8 if n==3 else 25.6))+r.uniform(-3.,3.,2)
            centers.append(center)
            for layer in range(layers):
                point=center+np.clip(r.normal(0.,3.47,2),-5.,5.)
                angle=r.uniform(0.,tau)
                if layer%2:
                    z=mozzarella(s,bed,point,angle,radius*r.uniform(.893,1.015),r.uniform(7.8,11.7),white,cheese)
                else:
                    z=tomato(s,bed,point,angle,radius*r.uniform(.928,1.046),r.uniform(6.,10.3),red,peel)
                height=max(z,height)
            leaves.append((center,r.uniform(16.,26.)))
    else:
        radius=r.uniform(25.,32.)
        count=int(r.integers(6,10))
        reach=58. if kind=='board' else r.uniform(55.,71.)
        for i,x in enumerate(np.linspace(-reach,reach,count)):
            y=r.uniform(-5.,5.)+.00251*x*x+(-1)**i*r.uniform(5.23,9.55)
            point=np.array(pose(x,y,(0.,0.),turn))
            angle=r.uniform(0.,tau)
            if i%2:
                z=mozzarella(s,bed,point,angle,radius*r.uniform(.761,.98),r.uniform(6.1,9.11),white,cheese)
            else:
                z=tomato(s,bed,point,angle,radius*r.uniform(.913,1.049),r.uniform(5.83,9.6),red,peel)
            centers.append(point)
            height=max(height,z)
            if i%2 or r.random()<.35:
                leaves.append((np.array(pose(x,y+(-1)**i*16.,(0.,0.),turn)),r.uniform(12.7,19.4)))
    data['vinaigrette']=dressing(s,bed,(0.,0.),69.,vinaigrette=True) if r.random()<.78 else None
    for center,size in leaves:
        basil(s,bed,center,r.uniform(0.,tau),size,green,herb)
    cracked_pepper(s,bed,centers,int(r.integers(34,99)))
    s.frame_width_mm=r.uniform(179.,232.)
    s.solver=data
    return float(height)
