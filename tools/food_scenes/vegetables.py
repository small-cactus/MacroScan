"""Vegetable structures from branching growth and cooking deformations."""
from math import pi,tau,sin,cos
import numpy as np

from implicit import Solid
from shaders import Surface
from shapes import shader_attr,attribute


def floret(r,size):
    # Build a branching stalk and lobed crown as a single continuous solid.
    # All junctions are unions, so a fork in a stem is measured only once.
    core=Solid(((-35,-35,-27),(35,35,34)),.904)
    width=r.uniform(5.3,8.8)
    core.add([0,0,-21.],[0.,0.,-6.],width,width*.78)
    core.add([0.,0.,-8.],[1.,.45,9.],width*.84,3.5,1.46)
    n=int(r.integers(6,10))
    buds=[]
    for k in range(n+1):
        a=tau*(k+r.uniform(-.14,.14))/n
        axis=np.array((cos(a),sin(a),0.))
        tangent=np.array((-sin(a),cos(a),0.))
        source=axis*2.2+[0,0,r.uniform(-15.,-7.)]
        end=axis*r.uniform(12.,18.4)+tangent*r.normal(0,1.25)+[0.,0.,r.uniform(5.9,10.8)]
        if k==n:
            end=np.array([.4,-.4,13.2])
        elbow=source*.49+end*.51+axis*1.31
        core.add(source,elbow,3.42,2.52,1.24)
        core.add(elbow,end,2.62,2.16,.88)
        m=int(r.integers(4,7)) if k<n else 9
        for j in range(m):
            b=tau*j/m+.35*a
            tip=end+np.array([cos(b)*r.uniform(2.4,6.1),sin(b)*r.uniform(3.1,6.3),r.uniform(3.2,7.65)])
            core.add(end*.82+.18*elbow,tip,1.75,1.65,.97)
            buds.append((tip,r.uniform(3.42,5.28)))
    head=Solid(((-35,-35,-27),(35,35,34)),.904)
    for pos,radius in buds:
        tip=pos+np.array([.035*pos[0],.035*pos[1],1.8])
        head.add(pos,tip,radius*.95,radius,.67)
        # Secondary lobes are many smaller clusters of flower buds.
        for k in range(3):
            d=r.normal(0,1,3)
            d[2]=abs(d[2])
            u=tip+d*(radius*.75)/np.linalg.norm(d)
            head.add(u,u,radius*r.uniform(.37,.58),0.,.22)
    # Keep the cut stem flat. Seeded multiscale roughness on the crown is
    # in the scalar field before extraction, including silhouette detail.
    x,y,z=np.ix_(*core.coords)
    head.value+=r.normal(0,.364,head.value.shape).astype('f')
    core.value=np.maximum(z*-1.-19.56+.131*x,np.minimum(core.value,head.value))
    xyz,triangles=core.extract()
    # Color follows the distance to the crown field. It can travel down an
    # individual branch independent of that branch's inclination.
    index=np.rint((xyz-core.lo)/core.step).astype(int)
    crown=np.clip(1.-head.value[tuple(index.T)]*.48,0.,1.)
    return (xyz*size,triangles.tolist()),crown


def green_mat():
    s=Surface('steamed broccoli','346217',.42,coat=.057,scatter=.78)
    role=shader_attr(s,'crown')
    height=s.axis('Z',True)
    dots=s.cells(1.38)
    patches=s.noise(7.14,detail=5,warp=.81)
    grain=s.noise(1.97,detail=3)
    stem=s.ramp(height,[(.05,'c2d65e'),(.27,'91ba3a'),(.54,'609421'),(.81,'3e6b24')])
    fiber=s.noise(1.2,stretch=(1,1,11))
    stem=s.mix(stem,fiber,.32,'MULTIPLY')
    bud=s.ramp(s.mix(patches,grain,.55),[(.27,'1b2b12'),(.407,'264813'),(.512,'437322'),(.66,'60823a'),(.81,'94ae41')])
    d=s.ramp(dots,[(.08,1.),(.27,.91),(.46,.45),(.54,.19),(.78,.042)])
    bud=s.mix(bud,d,.42,'MULTIPLY')
    s.set("Base Color",s.mix(stem,bud,role))
    s.set("Roughness",s.ramp(grain,[(.22,.19),(.47,.35),(.7,.49)]))
    s.bump(fiber,.12).bump(s.math('MULTIPLY',d,role),.79,.86).bump(grain,.113,.49)
    return s.mat


def broccoli(s,bed,location,rotation,count=6):
    r=s.rng
    food=s.ingredient("Steamed broccoli",169967,.907)
    material=green_mat()
    where=np.array(location)
    group=r.uniform(.84,1.037)
    for k in range(count):
        size=group*r.uniform(.77,1.03)
        geo,role=floret(r,size)
        # Some florets rest on their crowns, others tip onto a branch.
        angle=r.uniform(-pi,pi)
        tilt=r.choice([pi,pi*.57,pi*.43,0.],p=[.18,.34,.35,.13])
        rot=(tilt+r.normal(0.,.145),r.uniform(-.4,.4),angle)
        stamp=bed.stamp(('floret',k),geo,rot)
        dest=where+r.normal(0,17.,2)
        points=r.normal(dest,20.,(48,2))
        points[-2:]=[where,(0.,0.)]
        loss=.64*np.linalg.norm(points-dest,axis=1)+.27*np.linalg.norm(points-where,axis=1)
        place=bed.drop(stamp,points,loss,embed=.33)
        ob=s.mesh('broccoli',geo,material,place,rot,food)
        attribute(ob,'crown',role)
