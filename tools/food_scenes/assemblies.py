"""Small-food assemblies with gravity, friction and contact on supporting surfaces."""
from math import pi, tau, sin, cos
from geometry import ellipsoid, rings
from settle import settle
from shaders import Surface, mottled
import numpy as np
from mathutils import Euler, Vector
from mathutils.bvhtree import BVHTree


# FDC, density g/cc, approximate radii (mm), colour stops, roughness, scattering scale
MARKET={
    'grape':(174683,1.07,(9,9,11),('291428','603441','913f48'),.37,1.9),
    'green grape':(174683,1.07,(9,9,11),('818b31','b4b450','d0d46a'),.35,3.1),
    'cheddar':(173414,1.09,(10,9,8),('d58022','f3ac42','ffcb73'),.41,.97),
    'almond':(170567,1.03,(10.7,5.5,4),('65321a','a06031','d8a371'),.62,.33),
    'tomato':(170457,.97,(11.5,11.5,12.4),('881009','c01e0d','e64309'),.20,2.6),
    'mozzarella':(170845,1.05,(11.,11.,10.),('ebd9af','faf1d9','fffff5'),.27,1.75),
    'olive':(169094,1.02,(8.1,8.1,10.7),('151110','302528','4a3125'),.23,.54),
    'chickpea':(173757,1.08,(4.6,4.4,4.4),('bb8037','ecc17d','f4e0ab'),.43,.56),
    'feta':(173420,1.04,(8.,8.,8.),('e0d5be','f4f0df','fffdef'),.56,.82),
    'edamame':(168411,1.04,(7.5,5.6,4.3),('457719','91b833','cbe865'),.28,.89),
    'corn':(169999,1.05,(4.6,3.7,3.9),('e1840b','ffb607','ffe088'),.24,1.1),
    'black bean':(173735,1.07,(6.,4.1,3.8),('130d12','28161a','4c2320'),.28,.4),
}
RECIPES={
    'snack':(('cheddar',7,15),('grape',22,37),('almond',21,42)),
    'caprese':(('tomato',18,33),('mozzarella',12,20),('olive',8,15)),
    'mediterranean':(('tomato',6,13),('feta',7,15),('chickpea',80,190),('olive',8,16)),
    'beans':(('black bean',110,230),('corn',95,210),('edamame',38,75),('tomato',5,13)),
}


def surface(name,colors,rough,sss):
    if name=='almond':
        return mottled('almond',colors,.57,.34,.124,rough,stretch=(22,1,1),scatter=sss)
    s=Surface(name,colors[1],rough,scatter=sss)
    n=s.noise(9.,4,.6)
    dust=s.noise(.45,3.)
    size=.18 if name in ('mozzarella','feta','chickpea') else .026
    pigment=s.ramp(n,[(.24,colors[0]),(.5,colors[1]),(.79,colors[2])])
    pole=s.axis('Z',True)
    if name in ('grape','green grape','tomato'):
        mark=s.ramp(pole,[(.949,0),(.966,.06),(.981,.49),(.997,1)])
        pigment=s.mix(pigment,'998348',mark)
        if name!='tomato':
            bloom=s.ramp(s.noise(11,4,.58),[(.35,.02),(.56,.15),(.78,.36)])
            pigment=s.mix(pigment,'918194' if name=='grape' else 'e0dda8',bloom)
    s.set("Base Color",pigment)
    s.set("Roughness",s.ramp(n,[(.28,rough-.1),(.75,rough+.095)]))
    return s.bump(dust,size).bump(n,size*1.4).mat


def rounded(size,exponent,phase):
    def deform(x,y,z,t):
        u=(x/size[0],y/size[1],z/size[2])
        return [r*np.sign(v)*abs(v)**exponent*(1+.017*sin(3*t+phase+i)) for i,(r,v) in enumerate(zip(size,u))]
    return ellipsoid(size,36,deform)


def shape(name,size,phase):
    if name in ('cheddar','feta','corn'):
        return rounded(size,.21 if name=='cheddar' else .35 if name=='feta' else .58,phase)
    if name=='olive':
        # Pitted fruit with an actual through-hole.
        p=[(.3,-.933),(.49,-.87),(.79,-.59),(.95,-.35),(1,0),(.95,.35),(.79,.59),
           (.53,.855),(.33,.93),(.245,.914),(.28,.69),(.4,0),(.29,-.62),(.23,-.9)]
        n=28
        vs,fs=rings(p,n)
        j=len(vs)-n
        fs.extend((j+i,j+(i+1)%n,(i+1)%n,i) for i in range(n))
        return np.array(vs)*size,fs
    def warp(x,y,z,t):
        a,b,c=size
        scale=1+.039*sin(t*3+phase+z/c)+.017*cos(5*t+phase)
        if name=='almond': return x,y*(1+.29*x/a),z*(1+.19*x/a)
        if name in ('edamame','black bean'): return x,y+.023*x*x,z*(1+.09*sin(3*t))
        if name=='chickpea': scale+=.069*sin(4*t+z/c)
        return (x*scale,y*scale,z-.111*c*max(z/c,0)**21)
    verts,faces=ellipsoid(size,32,warp)
    if name in ('grape','green grape','tomato','mozzarella'):
        verts[-1]=(0,0,size[2]*.85)
    return verts,faces


def add_cluster(s,kind,base,recipe):
    r=s.rng
    group=RECIPES[recipe]
    hulls=[]
    rotation=r.uniform(-pi,pi)
    rad=79 if kind=='plate' else 102
    for i,(name,lo,hi) in enumerate(group):
        if name=='grape' and r.random()<.44: name='green grape'
        fdc,density,axes,colors,rough,sss=MARKET[name]
        food=s.ingredient(name,fdc,density*r.uniform(.96,1.04))
        mat=surface(name,colors,rough,sss)
        angle=rotation+i*tau/len(group)
        ctr=np.array([cos(angle),sin(angle)])*rad*.58
        for j in range(int(r.integers(lo,hi))):
            size=np.array(axes)*r.uniform(.85,1.15)
            spin=tuple(r.uniform(-pi,pi,3))
            if name in ('almond','feta','cheddar'):
                spin=(r.normal(0,.085),r.normal(0,.09),spin[2])
            v,f=shape(name,size,r.uniform(0,tau))
            verts=np.array(v)@np.array(Euler(spin).to_matrix()).T
            z0=base-verts[:,2].min()
            # A cheap contact proxy chooses a candidate drop. Vertical
            # settling below then uses the actual triangles and gravity.
            q=r.normal(ctr,rad*.30,(48,2))
            if recipe!='snack': q[:23]=r.uniform(-rad,rad,(23,2))
            q=q[np.linalg.norm(q,axis=1)<rad-max(size)]
            if kind=='board': q=q[abs(q[:,1])<85]
            if not len(q): q=np.zeros((1,2))
            score=np.full(len(q),z0)
            a=max(size)
            for x,y,z,b,_ in hulls:
                d2=(q[:,0]-x)**2+(q[:,1]-y)**2
                score=np.maximum(score,np.where(d2<(a+b)**2,z+np.sqrt(np.maximum((a+b)**2-d2,0)),z0))
            best=int(np.argmin(score+r.exponential(5,len(score))))
            x,y=q[best]
            obstacles=[tree for u,v,_,b,tree in hulls if (u-x)**2+(v-y)**2<(a+b+1)**2]
            def place(z):
                return BVHTree.FromPolygons(verts+np.array([x,y,z]),f)
            z=z0
            if obstacles:
                h=max(p[2]+p[3] for p in hulls)+a+2
                step=min(size)*.66
                def touches(z):
                    surface=place(z)
                    return any(surface.overlap(t) for t in obstacles)
                while h>z0:
                    down=max(h-step,z0)
                    if touches(down):
                        for _ in range(9):
                            mid=.5*(h+down)
                            if touches(mid): down=mid
                            else: h=mid
                        z=h
                        break
                    h=down
            s.mesh(name,(v,f),mat,(x,y,z),spin,food)
            hulls.append((x,y,z,a,place(z)))
    hulls=settle(s,kind)
    if recipe in ('caprese','mediterranean'):
        # Leaf lamina has a closed, thin physical volume, with a folded
        # midrib, curved blade, veins and crinkled margin.
        leaves=s.ingredient("Sweet basil",172232,.78)
        herb=mottled("basil",['133815','32621b','659325'],5,.35,.046,.37,scatter=.17)
        for _ in range(int(r.integers(9,17))):
            x,y,z,a,tree=hulls[int(r.integers(len(hulls)))]
            length,width=r.uniform(13,21),r.uniform(6,12)
            t=r.uniform(-pi,pi)
            def bend(u,v,w,az):
                q=v/width
                edge=1.+.054*sin(14*az)
                return (u,v*edge,w+abs(q)*2.7-.013*u*u+.58*cos(6*az)+.19*cos(31*az))
            v,f=ellipsoid((length,width,.205),44,bend)
            rot=(r.uniform(-.29,.29),r.uniform(-.21,.21),t)
            vv=np.asarray(v)@np.asarray(Euler(rot).to_matrix()).T
            need=[]
            for dx,dy,dz in vv[::6]:
                u,vv0=x+dx,y+dy
                for X,Y,Z,A,other in hulls:
                    if abs(u-X)<A+1 and abs(vv0-Y)<A+1:
                        hit=other.ray_cast(Vector((u,vv0,150)),Vector((0,0,-1)))[0]
                        if hit is not None: need.append(hit.z-dz)
            z=max(need,default=z+a)+.15
            s.mesh('leaf',(v,f),herb,(x,y,z),rot,leaves)
    return float(np.percentile([z+a for x,y,z,a,_ in hulls],75))


def assembly(recipe):
    return lambda s,z,k: add_cluster(s,k,z,recipe)
