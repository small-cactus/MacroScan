"""Transfer cooking juices from a pan, then scatter coarse pepper on a meal."""
import numpy as np
import cv2
from geometry import ellipsoid
from liquid import sheet,flow
from shaders import Surface


def oil(s,bed,center,angle):
    """A thin oval spill displaced around a hot fillet, in mm."""
    r=s.rng
    c=bed.coords[::3]
    x,y=np.meshgrid(c-center[0],c-center[1])
    u=x*np.cos(angle)+y*np.sin(angle)
    v=y*np.cos(angle)-x*np.sin(angle)
    bottom=bed.z[::3,::3].astype(float)
    bottom[~np.isfinite(bottom)]=120.
    d=np.hypot(u/r.uniform(27.,41.),v/r.uniform(53.,74.))
    for scale,strength in ((10.,.28),(4.,.122),(1.,.047)):
        f=cv2.GaussianBlur(r.normal(0,1,d.shape),(0,0),scale/(c[1]-c[0]))
        d+=f*strength/f.std()
    t=np.clip((1.-d)*5.,0.,1.)*np.clip((12.5-bottom)*.8,0.,1.)
    t*=r.uniform(.46,.83)
    # Greater initial height at the edges, less where the main sits.
    t*=1.-.61*np.exp(-((u/24.)**4+(v/51.)**4))
    h=flow(bottom,t,26,mobility=1.13,pinning=.019)
    geo=sheet(c,bottom+.015,h.astype(float),threshold=.041)
    mat=Surface('olive oil','f7ca65',.153,transmission=.83,coat=.11)
    shade=mat.ramp(mat.cells(4.1),[(.06,.9),(.114,.55),(.199,0.)])
    mat.set('Base Color',mat.mix('fff9ea','682802',shade))
    mat.set('Transmission Weight',mat.math('SUBTRACT',.988,shade))
    mat.set('IOR',1.466).transmit_shadows((.928,.854,.753))
    absorption=mat.node('VolumeAbsorption')
    absorption.inputs['Color'].default_value=(.85,.57,.29,1.)
    absorption.inputs['Density'].default_value=526.
    mat.tree.links.new(absorption.outputs[0],mat.tree.nodes.get('Material Output').inputs['Volume'])
    mat.bump(shade,.17).bump(mat.noise(6.,3),.058)
    food=s.ingredient('Olive oil',171413,.911)
    s.mesh('pan oil',geo,mat.mat,food=food)
    bed.cast(geo)
    return s.entries[food]['volume_cc']


def cracked_pepper(s,bed,centers,count):
    r=s.rng
    food=s.ingredient('Cracked pepper',170931,1.02)
    shells=[Surface('pepper',shade,.62).mat for shade in ('3b2517','292019','745039','272416','a58b64')]
    cache=[]
    for i in range(13):
        size=r.uniform(.54,1.03)
        p,f=ellipsoid((size,size*r.uniform(.69,1.13),size*r.uniform(.31,.73)),8)
        geo=(np.asarray(p)*r.uniform(.78,1.21,(len(p),1)),f)
        rot=tuple(r.uniform(-1,1,3))
        stamp=bed.stamp(('pepper',i),geo,rot)
        cache.append((stamp,shells[i%len(shells)]))
    for _ in range(count):
        center=centers[r.integers(len(centers))]
        p=r.normal(center,(24.,29.))
        if np.linalg.norm(p)>111.: continue
        i=int(r.integers(len(cache)))
        stamp,mat=cache[i]
        dest=bed.drop(stamp,[p],embed=.144)
        if dest is not None:
            s.mesh('pepper',stamp.mesh,mat,dest,stamp.rotation,food,smooth=False,cache=('pepper',i))


def sprinkle(s,bed,center,angle):
    r=s.rng
    # Whole sesame seeds, dried red pepper skin and a few pale cores.
    distribution=r.choice(['sesame','chili','both'])
    for seed in (True,False):
        if (seed and distribution=='chili') or (not seed and distribution=='sesame'): continue
        name='Toasted sesame' if seed else 'Dried red pepper'
        food=s.ingredient(name,170151 if seed else 170932,.894 if seed else .842)
        colors=['e6bd77','fbe7a3','ffefc9','e5c686'] if seed else ['9a2410','dc3511','bd1c0c','fabb3f']
        mats=[Surface(name,c,.371,coat=.067).mat for c in colors]
        count=int(r.integers(62,148) if seed else r.integers(15,46))
        for _ in range(count):
            index=int(r.integers(4))
            scale=r.uniform(.81,1.18)
            if seed:
                def grain(x,y,z,t):
                    return x,y*(1.-x*.21),z+.048*x*x
                geo=ellipsoid((scale*1.64,scale*.859,.449),16,grain)
            else:
                length=r.uniform(.78,2.44)
                p,f=ellipsoid((length,r.uniform(.663,1.32),.237),8)
                p=np.array(p)
                p[:,:2]*=r.uniform(.67,1.27,(len(p),1))
                p[:,2]+=.184*p[:,0]**2+.103*p[:,1]**2
                geo=p,f
            rot=r.normal(0.,.31),r.normal(0.,.31),r.uniform(0.,6.28)
            stamp=bed.stamp((name,_),geo,rot)
            x,y=r.normal(0.,[25.,15.])
            loc=center+np.array([x*np.cos(angle)-y*np.sin(angle),x*np.sin(angle)+y*np.cos(angle)])
            poses=r.normal(loc,1.14,(7,2))
            pos=bed.drop(stamp,poses,patch=True,embed=.092)
            if pos is not None: s.mesh(name,geo,mats[index],pos,rot,food,smooth=seed)
