"""Local batches of sauce solids, browned meat, herbs and shavings.

Use the same rigid meshes after a transfer. A plate can change the relative
positions and orientations but it cannot turn a small crumble into a big one.
"""
from math import pi
from collections import defaultdict
import numpy as np

from geometry import ellipsoid
from gravity import solid,raster
from implicit import value_noise
from shaders import Surface


INGREDIENTS={
    'tomato':('Crushed tomatoes',170501,1.018),
    'mince':('Ground beef',174034,1.026),
    'onion':('Cooked onion',170001,.964),
    'parmesan':('Shredded Parmesan',173431,1.081),
    'parsley':('Chopped parsley',170416,.799),
    'basil':('Torn basil',172232,.843),
    'chili':('Chili flakes',170932,.792)
}
AROMATICS=('parsley','basil','chili','parmesan')
COLOURS={
    'tomato':(['4f1106','862107','b1350a','dc500b'],.27,1.123),
    'mince':(['371506','70412a','ad7756','daaa6b'],.284,.653),
    'onion':(['a64d09','d58531','e7bf79','ffdda1'],.218,1.91),
    'parmesan':(['9e703c','dfbf82','f1ddac','fff5dc'],.482,.62),
    'basil':(['0a1c07','14390e','28600b','588d1c'],.367,.323),
    'parsley':(['0d1902','153309','346519','73a731'],.37,.171),
    'chili':(['460700','751400','b32303','e66711'],.423,.16)
}


def material(kind):
    colors,roughness,scatter=COLOURS[kind]
    s=Surface(kind,colors[1],roughness,scatter=scatter,coat=.018 if kind in AROMATICS else .229)
    m=s.math
    structure=s.noise(3.7,4,.63)
    flecks=s.noise(.91,4,.74)
    region=s.node('ObjectInfo').outputs['Random']
    field=s.mix(structure,region,.279)
    base=s.ramp(field,list(zip((.16,.397,.61,.794),colors)))
    grain=s.ramp(flecks,[(.632,0.),(.782,.461)])
    if kind=='mince':
        sear=s.ramp(s.noise(2.26,6,.546),[(.252,.834),(.415,.102),(.561,0.)])
        base=s.mix(base,'371907',sear)
        s.bump(sear,.337,.68)
    s.set('Base Color',s.mix(base,colors[-1],grain))
    s.set('Roughness',s.ramp(flecks,[(.181,.53*roughness),(.834,1.479*roughness)]))
    s.set('Coat IOR',1.36)
    s.bump(structure,.258 if kind in ('mince','tomato') else .077,.562)
    s.bump(flecks,.17 if kind=='mince' else .057,.52)
    if kind in ('basil','parsley'): s.transmit_shadows((.057,.107,.016),translucent=.22)
    if kind=='onion': s.transmit_shadows((.375,.13,.015),translucent=.163)
    return s.mat


def fragment(kind,r):
    """Radial distortion preserves topology. A vertical shear curls shavings
    without changing the cross section of a vertical column.
    """
    params={
        'tomato':((5.54,4.69,1.796),.817,.182),
        'mince':((4.57,4.,3.63),.91,.246),
        'onion':((4.87,2.56,1.42),.527,.082),
        'basil':((4.65,2.27,.182),.679,.182),
        'parsley':((2.74,1.48,.177),.82,.264),
        'chili':((1.91,1.33,.22),.735,.167),
        'parmesan':((5.62,.781,.471),.638,.137)
    }
    axes,exponent,ragged=params[kind]
    aromatic=kind in AROMATICS
    n=16 if aromatic else 24
    p,q=ellipsoid((1.,1.,1.),n)
    p=np.asarray(p)
    points=np.sign(p)*np.power(abs(p),exponent)
    spread=r.uniform(.441,1.226) if not aromatic else r.uniform(.711,1.31)
    basis=np.asarray(axes)*spread*r.uniform(.75,1.279,3)
    points*=basis
    v=value_noise(points,2.62*spread,r)
    c=value_noise(points,.881*spread,r)
    distortion=np.clip(1.+ragged*(v+.629*c),.561,1.441)
    points*=distortion[:,None]
    u=points[:,0]/basis[0]
    if aromatic or kind=='onion':
        # The blade or grater leaves a shallow curl and a ragged outline.
        points[:,2]+=r.uniform(-.44,1.31)*u**2+r.uniform(-.24,.26)*points[:,1]*u
        points[:,1]+=r.uniform(-.301,.301)*basis[1]*u**2
    elif kind=='mince':
        points[:,2]+=r.uniform(-.8,.8)*points[:,0]/basis[0]
    body=solid((points,q))
    v,f,_=body
    a,b,c=v[f].transpose(1,0,2)
    grams=np.einsum('ij,ij->',a,np.cross(b,c))*INGREDIENTS[kind][2]/6000.
    return body,grams


def ingredients(r,style):
    # Per-serving amounts are masses in grams. Vary a batch independently
    # of the diner, the recipe's base liquid and the backdrop.
    doses={}
    if style=='ragu':
        doses['mince']=r.uniform(18.,39.)
        doses['onion']=r.uniform(3.,8.)
        doses['tomato']=r.uniform(3.,9.)
    if style=='marinara':
        doses['tomato']=r.uniform(8.,22.)
        if r.random()<.52: doses['onion']=r.uniform(4.,8.)
    if style in ('pesto','marinara') and r.random()<.79: doses['basil']=r.uniform(.159,.49)
    elif style!='cheese' and r.random()<.542: doses['parsley']=r.uniform(.073,.241)
    if style!='cheese' and r.random()<.69: doses['parmesan']=r.uniform(.618,1.961)
    if style not in ('cheese','cream') and r.random()<.367: doses['chili']=r.uniform(.039,.112)
    return doses


def batch(seed,style,count):
    r=np.random.default_rng([seed,45627])
    doses=ingredients(r,style)
    catalog={name:[fragment(name,r) for _ in range(23)] for name in doses}
    items=[]
    for portion in range(1,count+1):
        for k,x in doses.items():
            left=x*r.uniform(.767,1.22)
            for j in range(960):
                shape=int(r.integers(len(catalog[k])))
                grams=catalog[k][shape][1]
                if left<grams*.5 and j>0: break
                left-=grams
                items.append(dict(id=len(items)+1,portion=portion,kind=k,shape=shape))
            else: raise ValueError('Unexpected amount of garnish')
    return catalog,items


def point(r,radius,herb):
    distance=r.uniform(.004,.943)**.5 if not herb else min(.99,abs(r.normal(.467,.279)))
    theta=r.uniform(-pi,pi)
    return np.array([np.cos(theta),np.sin(theta)])*distance*radius


def drop(body,bed,r,kind,herb,centers,grams):
    from mathutils import Euler
    from gravity import place
    length={'plate':93.,'bowl':69.,'skillet':102.}[kind]
    center=point(r,length,herb)
    if herb and r.random()<.343: center=centers[int(r.integers(len(centers)))]
    axis=(r.normal(0.,.41),r.normal(0.,.37),r.uniform(-pi,pi))
    basis=np.asarray(Euler(axis).to_matrix())
    # Prefer the nearest local pocket along the downhill direction.
    # Small fragments can stick to a wet surface where they land.
    offsets=r.normal(0.,8.55 if herb else 15.26,(12 if herb else 32,2))
    xy=np.vstack([center,center+offsets,[0.,0.]])
    loss=np.linalg.norm(xy-center,axis=1)*(.842 if herb else .389)
    if grams>=.124:
        pos,axis,_=place(bed,body,basis,xy,loss)
    else:
        stamp=raster(body,basis,bed.step)
        pos=bed.drop(stamp,xy,loss,patch=True,stable_center=(basis@body[2])[:2],
                     embed=.066 if herb else .038)
        if pos is None: raise ValueError('Outside vessel')
    return pos,axis


class Toppings:
    def __init__(self,scene,bed,count,kind,plan):
        self.s,self.bed,self.kind=scene,bed,kind
        self.library,self.stock=batch(scene.seed,scene.menu,count)
        self.keys={k:scene.ingredient(*INGREDIENTS[k]) for k in self.library}
        self.mats={k:material(k) for k in self.library}
        self.labels=[]
        self.r=np.random.default_rng([scene.seed,6758])
        self.items=defaultdict(list)
        # Thread wet ingredients through the pasta as it is served. Grated
        # cheese and torn leaves are added towards the end of each ladle.
        placements=defaultdict(list)
        for unit in reversed(plan): placements[unit['portion']].append(unit['id'])
        for row in self.stock:
            possible=placements[row['portion']]
            herb=row['kind'] in AROMATICS
            t=1. if herb else self.r.uniform(.027,1.167)
            k=min(int(t*len(possible)),len(possible)-1)
            self.items[possible[k]].append(row)
        limit={'plate':93.,'bowl':67.,'skillet':94.}[self.kind]
        self.centers=np.array([point(self.r,limit,True) for _ in range(4)])

    def toss(self,tube):
        sections=self.items[tube].copy()
        self.r.shuffle(sections)
        sections.sort(key=lambda row:row['kind'] in AROMATICS)
        for row in sections:
            k,j=row['kind'],row['shape']
            body,grams=self.library[k][j]
            pos,angle=drop(body,self.bed,self.r,self.kind,k in AROMATICS,self.centers,grams)
            part=self.s.mesh(k+' cut',(body[0],body[1].tolist()),self.mats[k],pos,angle,
                             self.keys[k],cache=('cutting',k,j))
            self.labels.append(dict(row,part=part.pass_index))
