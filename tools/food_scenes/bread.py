"""Fermented crumb, connected cavities and the crust of a baked loaf."""
import numpy as np
from implicit import Solid,value_noise
from shapes import attribute,shader_attr
from shaders import Surface
from roast import rounded_max


def crust(r):
    m=Surface('Sourdough','f5d8a8',.581,scatter=.59)
    rind=shader_attr(m,'rind')
    heat=shader_attr(m,'heat')
    toast=m.noise(12.2,6,.54)
    flour=m.noise(3.68,4,.92)
    crumbs=m.noise(1.33,4,.276,stretch=(1.46,1.12,.85))
    p=m.cells(1.26)
    pit=m.ramp(p,[(.143,.91),(.249,.53),(.289,.0)])
    golden=m.math('ADD',m.mix(toast,flour,.28),heat)
    outer=m.ramp(golden,[(.246,'f6cb76'),(.42,'c5782e'),(.516,'9d4d18'),(.634,'67250d'),(.824,'321407')])
    inner=m.ramp(golden,[(.22,'fff7d5'),(.355,'fde5bb'),(.48,'f0c480'),(.588,'db8543'),(.703,'aa4c16'),(.789,'602606'),(.94,'301407')])
    skin=m.mix(inner,outer,rind)
    skin=m.mix(skin,'491b0d',m.math('MULTIPLY',pit,.742))
    # Split flour pockets clinging to the crust.
    dust=m.ramp(m.mix(toast,crumbs,.59),[(.52,.0),(.642,.35),(.739,.8)])
    m.set('Base Color',m.mix(skin,'fee8bb',m.math('MULTIPLY',dust,rind)))
    m.set('Roughness',m.ramp(flour,[(.23,.39),(.63,.79)]))
    m.bump(toast,1.2,.66).bump(flour,.876,.667).bump(crumbs,.397,.81)
    m.bump(m.math('MULTIPLY',pit,-1.),.421,.89).bump(m.noise(.38,2),.17,.75)
    return m.mat


def sourdough(r,length,breadth,thick):
    """A slice through an ellipsoidal loaf. Keep the actual holes in 3D."""
    a,b=length/2,breadth/2
    if not (35.<a<75. and 24.<b<46. and 9.<thick<27.): raise ValueError('Invalid slice')
    field=Solid(((-88.,-58.,-6.),(88.,58.,thick+7.)),.712)
    x,y,z=np.ix_(*field.coords)
    phase=r.uniform(0.,6.28)
    skew=r.uniform(-.169,.169)
    lean=r.uniform(-.148,.148)
    brown=r.uniform(-.061,.054)
    def exterior(x,y,z):
        u=(x+skew*z)/a
        v=(y+lean*z)/b
        # Expand a dome over the flatter area that lay on the baking stone.
        t=np.arctan2(v,u)
        envelope=np.hypot(u,v)-1.-.027*np.sin(5*t+phase)-.016*np.cos(9*t-1.7*phase)
        envelope=np.maximum(envelope,-v-.821+.019*np.sin(.116*x))
        score=.058*np.exp(-((v-.65+.32*u)/.083)**2)
        return b*(envelope+score)
    def face(x,y):
        return thick+1.24*np.sin(x*.047+.8)+.588*np.sin(.086*y-.061*x)
    rim=exterior(x,y,z)
    upper=face(x,y)-z
    field.value=rounded_max(rim,np.maximum(-z,-upper),1.68)
    sel=np.where(np.abs(field.value)<3.)
    v=np.column_stack([c[i] for c,i in zip(field.coords,sel)])
    ragged=.41*value_noise(v,4.,r)+.31*value_noise(v,1.3,r)
    # The underside contacts the vessel at broad, dry patches.
    field.value[sel]+=np.clip(ragged,-1.66,1.66)*np.clip(v[:,2]*.7,0.,1.)
    field.value=np.maximum(field.value,-z)
    # Grow a polydisperse set of gas pockets. They can run into one
    # another before the loaf is cut. Leave a denser band by the crust.
    density=r.uniform(.008,.0136)
    n=round(length*breadth*thick*density)
    bubbles=Solid(((-88.,-58.,-6.),(88.,58.,thick+7.)),field.step)
    for i in range(n):
        pos=r.uniform([-a,-b,-3.],[a,b,thick+3.])
        rad=np.clip(r.lognormal(.316,.615),.52,5.12)
        growth=r.uniform([-.47,.18,-.63],[.53,1.36,.63])
        bubbles.add(pos,pos+growth*rad,rad,rad*r.uniform(.571,1.162),.434)
    holes=np.maximum(bubbles.value,rim+3.48)
    field.value=rounded_max(field.value,-holes,.464)
    points,faces=field.extract()
    x,y,z=points.T
    # Simulate heat penetrating around the crust and into the two cut faces.
    side=exterior(x,y,z)
    inner=np.minimum(np.abs(z),np.abs(face(x,y)-z))
    rind=np.clip(.5*(side+3.43)+.152*value_noise(points,2.1,r),0.,1.)
    falloff=np.exp(-inner/1.7)
    heat=brown+.057*value_noise(points,7.72,r)-.137+.207*falloff
    heat+=.119*np.exp(-np.abs(side+3.)/5.)
    return (points,faces.tolist()),dict(rind=rind,heat=heat),n


def toast(s,bed,where,angle):
    r=s.rng
    length=r.uniform(119.,141.)
    width=r.uniform(74.,87.)
    thickness=r.uniform(14.,21.)
    geo,attrs,n=sourdough(r,length,width,thickness)
    rot=0.,0.,angle
    stamp=bed.stamp('bread',geo,rot)
    at=bed.drop(stamp,[where],embed=-.021)
    if at is None: raise ValueError('Bread outside vessel')
    bread=s.ingredient('Sourdough toast',174911,r.uniform(.287,.394))
    obj=s.mesh('sourdough',geo,crust(r),at,rot,bread)
    for key,value in attrs.items(): attribute(obj,key,value)
    return dict(length_mm=length,width_mm=width,thickness_mm=thickness,gas_nuclei=n,
                bread_id=bread,center_mm=list(at),angle=angle)
