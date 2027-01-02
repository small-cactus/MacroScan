"""A pitted avocado half sliced across the long axis, or fork-crushed."""
from math import pi,sin,cos
import cv2
import numpy as np
from shapes import attribute,shader_attr,heights
from implicit import Solid,value_noise
from shaders import Surface
from roast import rounded_max
from supper import place_xy


def flesh():
    m=Surface('avocado flesh','b8cf36',.373,scatter=1.47,coat=.051)
    spot=m.noise(7.6,5,.53)
    grain=m.noise(1.72,3,.41)
    ripe=m.ramp(shader_attr(m,'flesh'),[(.0,'6b9e23'),(.12,'9cc834'),(.268,'b5d64a'),
               (.56,'d7e371'),(.776,'f0e675'),(.983,'ffe990')])
    color=m.mix(ripe,m.mix(grain,spot,.58),.296,'MULTIPLY')
    m.set('Base Color',color)
    m.set('Roughness',m.ramp(spot,[(.28,.174),(.72,.412)]))
    m.bump(spot,.574,.441).bump(grain,.312,.58).bump(m.noise(.44,2),.085,.441)
    return m.mat


def fan(s,bed,center,angle):
    r=s.rng
    a,b=r.uniform(32.1,36.1),r.uniform(28.1,31.9)
    pit=r.uniform(15.2,19.)
    count=int(r.integers(8,13))
    slope=r.uniform(.808,.941)
    # Use one continuous peel and pit before cutting rather than growing
    # separate crescents. Measured mass excludes the stone and the peel.
    def outside(x,y,z):
        u=x/a
        v=(y+1.58*np.sin(u*1.76))/b
        w=(z+.48)/b
        return b*(np.sqrt(u*u+(v*v+w*w)*(1.+.393*u))-1.)
    mat=flesh()
    food=s.ingredient('Sliced avocado',171705,.972)
    pitch=2.*a/count
    cuts=np.linspace(-a,a,count+1)
    cuts[1:-1]+=r.uniform(-.11,.11,count-1)*pitch
    levels=[]
    # The positive end is under the next leaning slice. Start there or
    # the drop will try to stack each bottom over the preceding tip.
    shelf=float(np.max(bed.z))
    for i in reversed(range(count)):
        lo,hi=cuts[i:i+2]
        location=(lo+hi)*.5
        field=Solid(((lo-2.,-41.,-3.),(hi+2.,41.,39.)),.735)
        x,y,z=np.ix_(*field.coords)
        hole=pit-np.sqrt((x+a*.251)**2+(y-1.)**2+(z+.823)**2)
        body=rounded_max(outside(x,y,z),np.maximum(-z,hole),1.42)
        field.value=rounded_max(body,np.maximum(lo+.083-x,x-hi+.083),.914)
        p,f=field.extract()
        ripe=np.clip(-outside(*p.T)/8.8+value_noise(p,2.9,r)*.052+.032,.023,1.)
        p[:,0]-=location
        geo=p,f.tolist()
        # Lean each piece over the preceding slice. A rotating cut plane
        # makes the fanned row longer than the original half.
        roll=slope+r.uniform(-.018,.018)
        rot=(0.,roll,angle+r.uniform(-.014,.014))
        loc=location/cos(slope)-7.6+.67*(i-.5*(count-1.))
        target=place_xy(loc,3.6*sin(3.*location/a),center,angle)
        stamp=bed.stamp(('avocado',i),geo,rot)
        offsets=np.column_stack((np.linspace(.0,-4.17,9),r.uniform(-1.47,1.47,9)))
        poses=np.column_stack(place_xy(*offsets.T,target,angle))
        pos=bed.drop(stamp,poses,-.68*offsets[:,0],embed=.064,ceiling=shelf+10.)
        if pos is None: raise ValueError('Avocado exceeds toast support')
        obj=s.mesh('slice',geo,mat,pos,rot,food)
        attribute(obj,'flesh',ripe)
        levels.append(float(stamp.top.max()+pos[2]))
    return dict(method='fan',count=count,pit_radius_mm=pit,ingredient=food,peak_mm=max(levels))


def smashed(s,bed,center,angle):
    r=s.rng
    field=Solid(((-68.,-44.,9.),(68.,44.,78.)),.923)
    x,y,z=np.ix_(*field.coords)
    xx,yy=place_xy(x,y,center,angle)
    # Mashed pieces can fall into larger holes, but the cohesive mix
    # bridges narrow pores in the toast.
    upper=cv2.dilate(np.maximum(9.,bed.z),cv2.getStructuringElement(cv2.MORPH_ELLIPSE,(5,5)))
    floor=heights(bed,xx,yy,upper)+.087
    # Follow the crumb and press the pulp toward the crust. Keep the
    # thickest ridge to one side of the knife's last pass.
    a,b=r.uniform(49.,55.),r.uniform(27.,32.)
    level=np.percentile(floor,78)
    top=level+r.uniform(5.97,9.62)
    dist=np.hypot(x/a,y/b)
    broad=top-1.86*dist+1.32*np.sin(.17*y+.072*x)-1.16*np.sin(.072*x)
    field.value=np.maximum(z-broad,23.*(dist-1.))
    for _ in range(81):
        xy=r.uniform([-.96,-.86],[.96,.86])
        if np.linalg.norm(xy)>.99: continue
        pos=[xy[0]*a,xy[1]*b,top-r.uniform(1.08,4.72)]
        rad=r.uniform(2.47,5.35)
        field.add(pos,pos,rad,rad,.74)
    region=np.where(np.abs(field.value)<7.)
    v=np.column_stack([c[i] for c,i in zip(field.coords,region)])
    rough=1.03*value_noise(v,6.8,r)+.682*value_noise(v,2.2,r)
    # Parallel furrows and little dislodged lumps left by the tines.
    t=np.maximum(0.,np.sin(v[:,1]*1.39+.26*v[:,0]))
    rough+=1.483*t**4*np.exp(-((v[:,0]+6.)/19.)**2)
    field.value[region]+=np.clip(rough,-4.6,4.6)
    field.value=rounded_max(field.value,np.maximum(floor,level-3.7)-z,.893)
    p,f=field.extract()
    ripe=np.clip(.421+.275*value_noise(p,5.2,r)+.118*value_noise(p,1.4,r),0.,1.)
    food=s.ingredient('Smashed avocado',171705,.953)
    rot=0.,0.,angle
    pos=(*center,0.)
    geo=p,f.tolist()
    obj=s.mesh('avocado',geo,flesh(),pos,rot,food)
    attribute(obj,'flesh',ripe)
    bed.cast(geo,rot,pos)
    return dict(method='smashed',ingredient=food,peak_mm=float(p[:,2].max()))
