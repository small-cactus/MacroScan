"""Assemblies. All recipe solids use outward-wound closed surfaces."""
from math import pi, tau, sin, cos
from soft import SoftBed
from salmon import salmon
from geometry import ellipsoid
from shaders import Surface, mottled
import numpy as np
from fruit import fruit_cluster,blueberry_mat,bramble_mat
from fruitcuts import slices


def cream_surface(s):
    r=s.rng
    scale=s.bowl_scale
    height=r.uniform(28.,36.)
    radius=88+(height-39)*.375 if height>=39 else 80+(height-26)*8/13
    edge=radius*scale
    phase=r.uniform(0,tau)
    # A thick stirred base with a raised meniscus following the bowl wall.
    # Swirls have a characteristic width and rounded peaks from a spoon pass.
    def top(x,y):
        d=np.hypot(x,y)
        t=np.arctan2(y,x)
        u=x+9*np.sin(y*.076+phase)+10.
        v=y+3.*np.cos(u*.08)+5.
        path=np.hypot(u,v)
        a=np.arctan2(v,u)
        swirl=np.cos(.235*path+a+1.2*np.sin(a+path*.063))
        spatula=3.2*np.maximum(0,swirl)**3-1.25*np.sin(.19*path+a*2)
        curve=spatula*np.minimum(1.,path*.14)+.89*np.sin(u*.063+phase)+.22*np.sin(v*.44+u*.01)
        rim=np.clip((d-edge+4.2)/4.2,0.,1.)
        return height+curve*np.clip((edge-d)/9,0.,1.)+rim*rim*(1.51+.62*np.sin(t*5+phase))
    bed=SoftBed(edge+7.,step=.493,compliance=.38)
    x,y=np.meshgrid(bed.coords,bed.coords)
    dist=np.hypot(x,y)
    floor=np.interp(dist/scale,[0.,43.,57.,69.,80.,88.,94.],[11.,11.,13.,18.,26.,39.,55.])+.046
    bed.fill(floor,top(x,y),dist<edge-.2)
    cream=Surface("strained yogurt","f4f1e9",.21,scatter=1.62,coat=.096)
    grain=cream.noise(2.4,detail=2)
    milk=cream.ramp(grain,[(.21,'eee8de'),(.66,'fcf9f1')])
    cream.set('Base Color',milk)
    cream.bump(cream.noise(.69,detail=2),.075).bump(cream.noise(8.4),.275)
    food=s.ingredient("Greek yogurt",170894,1.038)
    def finish():
        geo,solver=bed.mesh()
        s.mesh('yogurt',geo,cream.mat,food=food)
        s.solver=dict(**solver,meshed_cc=s.entries[food]['volume_cc'])
    return height,edge,bed,finish


def oats(s,bed,edge,angle):
    r=s.rng
    bed.density=.64
    nuts=s.ingredient("Granola",171646,.64)
    oat=mottled("toasted oats",['753407','af6421','dea561','f2cb92'],2.9,.53,.21,.52)
    nut=mottled("honey oat",['421703','985217','d9892b'],1.8,.63,.28,.46)
    light=mottled("rolled oat",['b68246','e2b776','f7dbac'],3,.21,.06,.55)
    crumb=mottled("toasted crumb",['4e220b','ac6a21','d49555'],1.26,.22,.18,.43)
    origin=edge*.62*np.array([cos(angle),sin(angle)])
    for _ in range(int(r.integers(740,1510))):
        dr=r.random()
        a=r.normal(angle,.69)
        d=r.normal(edge*.64,11.)
        if dr<.23: d=r.uniform(0,edge-4)
        if dr<.11: a=r.uniform(0,tau)
        loc=np.array([d*cos(a),d*sin(a)])
        index=int(r.integers(36))
        if index<15:
            material=light
            axes=3.5+.81*sin(index),1.81+.38*sin(index*5.),.51+.195*cos(index)
        elif index<25:
            material=nut if index>19 else oat
            axes=3.65+1.15*sin(index),2.1+.7*cos(index),1.68+.74*sin(index)
        else:
            material=crumb
            axes=1.36+.55*sin(index),1.04+.18*cos(index),.87+.25*sin(index)
        def distort(x,y,z,t):
            u,v=x/axes[0],y/axes[1]
            if index<15:
                seam=.127*max(0.,1.-v*v*15.)
                return x*(1.+.043*cos(5*t)),y*(1.+.19*u+.088*sin(4*t+index)),z+.34*u*u-seam+.18*u*v
            f=1+.156*sin(4*t+index)+.11*cos(6*t+1.8*index+v)
            g=.37*(u*u+v*v)
            return (x*f,y*f,z*(.93+.11*cos(4*t)) + g*sin(index+2*t)+.3*u*v)
        rot_id=int(r.integers(12))
        rng=np.random.default_rng([6051,rot_id,index])
        rotation=(rng.normal(0,.56),rng.normal(0,.32),rng.uniform(-pi,pi))
        stamp=bed.stamp(('oat',index,rot_id),lambda:ellipsoid(axes,16,distort),rotation)
        points=r.normal(loc,5.6,(12,2))
        pos=bed.drop(stamp,points,.082*np.linalg.norm(points-origin,axis=1)+r.uniform(0,2.3,len(points)),
                     embed=.055,patch=index<25)
        if pos is not None:
            s.mesh('granola',stamp.mesh,material,pos,rotation,nuts,cache=('oat',index))


def breakfast(s,base,kind):
    r=s.rng
    height,edge,bed,finish=cream_surface(s)
    options={'bramble':['red','blue'],'strawberry':['strawberry','blue'],
             'banana':['banana','red'],'mixed':['strawberry','banana','blue']}
    garnish=options[s.menu]
    angle=r.uniform(-pi,pi)
    oat_angle=angle+r.uniform(1.25,3.7)
    earlier=r.random()<.4 and s.menu=='bramble'
    if earlier: oats(s,bed,edge,oat_angle)
    # Heavy slices normally land first and on the yogurt itself. Roll
    # loose berries into the spaces around the cut fruit.
    order=garnish if r.random()<.7 else garnish[::-1]
    for typ in sorted(order,key=lambda k:k in ('blue','red')):
        center=edge*.41*np.array([cos(angle),sin(angle)])
        angle-=r.uniform(1.05,2.4)
        bed.density=.72 if typ=='red' else .985
        if typ=='red':
            raspberry_id=s.ingredient("Raspberries",167755,.72)
            fruit_cluster(s,bed,'raspberry',center,edge,int(r.integers(5,13)),(10,14),bramble_mat(),raspberry_id)
        elif typ=='blue':
            blue=s.ingredient("Blueberries",171711,.985)
            fruit_cluster(s,bed,'blueberry',center,edge,int(r.integers(15,32)),(6,10),blueberry_mat(),blue)
        else:
            count=r.integers(3,6) if s.menu=='mixed' else r.integers(4,8)
            slices(s,bed,typ,count,center,radius=23.,follow_surface=False)
    if not earlier: oats(s,bed,edge,oat_angle)
    finish()
    s.solver['menu']=s.menu
    return height+13


from assemblies import assembly, RECIPES as CLUSTERS
from griddle import pancakes
from supper import supper,grill
from skillet import brunch
from catalog import FAMILIES
from salad import caprese
from burger import burger
from pizza import pizza
from pasta import pasta
from garden import salad

BUILDERS={'berries':breakfast,'salmon':salmon,'pancakes':pancakes,'supper':supper,'grill':grill,'toast':brunch,
          'salad':salad,'burger':burger,'pizza':pizza,'pasta':pasta,'caprese':caprese,**{key:assembly(key) for key in CLUSTERS if key!='caprese'}}
if set(BUILDERS)!=FAMILIES.keys():
    raise ValueError("A registered family needs both a recipe and compatible serving vessels")
RECIPES={key:(BUILDERS[key],vessels) for key,vessels in FAMILIES.items()}
