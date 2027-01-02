"""Shared food surfaces in mm, with explicit upper and lower faces."""
from math import tau
import numpy as np
from geometry import rings
from contact import Bed


def dish_bed(kind,base,step=.4):
    """Plate, bowl and board interiors sampled on the same grid as small toppings."""
    radius={'plate':128,'bowl':93,'board':101,'skillet':132}[kind]
    bed=Bed(radius,step=step)
    x,y=np.meshgrid(bed.coords,bed.coords)
    distance=np.hypot(x,y)
    if kind=='skillet':
        from cookware import well
        bed.z[:]=well(distance)
    elif kind=='bowl':
        bed.z[:]=np.interp(distance,[0,43,57,69,80,88,94],[11,11,13,18,26,39,55])
    elif kind=='plate':
        bed.z[:]=np.interp(distance,[0,85,93,109,126,134],[9,9,10,13,19,21])
    else:
        bed.z.fill(base)
    bed.z[distance>radius]= -np.inf
    return bed


def heights(bed,x,y,field=None):
    """Bilinear samples in scene coordinates, away from unsupported edges."""
    i,j=x/bed.step+bed.mid,y/bed.step+bed.mid
    return bilinear(bed.z if field is None else field,i,j)


def bilinear(z,i,j):
    a,b=np.floor(i).astype(int),np.floor(j).astype(int)
    if min(a.min(),b.min())<0 or a.max()>=z.shape[1]-1 or b.max()>=z.shape[0]-1:
        raise ValueError('Food exceeds the support surface')
    u,v=i-a,j-b
    result=(1-v)*(z[b,a]*(1-u)+z[b,a+1]*u)+v*(z[b+1,a]*(1-u)+z[b+1,a+1]*u)
    if not np.isfinite(result).all(): raise ValueError('Food over an unsupported area')
    return result


def disk(n=192,radial=64,edge=10,*,paired_faces=False):
    """A closed disk with matched surface vertices. Return radial distance,
    azimuth, edge angle and triangles. Flat faces end at radius 1 and the
    side parameter runs from 0 (bottom) to pi (top) at the rim.
    """
    r=np.arange(1,radial+1)/radial
    sections=[(0.,0.)]+[(q,0.) for q in r]
    sections.extend((1.,a) for a in np.arange(1,edge)*np.pi/edge)
    sections.extend((q,np.pi) for q in r[::-1])
    sections.append((0.,np.pi))
    xyz,f=rings(sections,n)
    x,y,angle=np.array(xyz).T
    radii=np.hypot(x,y)
    if paired_faces:
        # Blender may choose opposite diagonals to tessellate the two
        # sides of a bent sheet. Use identical radial diagonals so the
        # thickness between corners also stays positive.
        faces=[]
        for poly in f:
            if len(poly)==3:
                faces.append(poly)
                continue
            i,j,k,l=poly
            if radii[i]>radii[k]+1.e-7: faces.extend(((i,j,l),(j,k,l)))
            else: faces.extend(((i,j,k),(i,k,l)))
        f=faces
    return radii,np.arctan2(y,x),angle,f


def waves(rng,angles,groups):
    """Stationary roughness bands. Shared phase at the start and end of a ring."""
    value=np.zeros_like(angles)
    for lo,hi,scale in groups:
        for i in range(lo,hi+1):
            value+=rng.normal(0,scale/(hi-lo+1)**.5)*np.sin(i*angles+rng.uniform(0,tau))
    return value


def attribute(obj,key,value):
    channel=obj.data.attributes.new(name=key,type='FLOAT',domain='POINT')
    channel.data.foreach_set('value',np.asarray(value,dtype='f').flatten())


def shader_attr(surface,name):
    node=surface.node('Attribute')
    node.attribute_name=name
    return node.outputs['Fac']
