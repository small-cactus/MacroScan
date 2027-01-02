"""A ridged pressure-dispensed cream and a sieve pass over a plated breakfast."""
from math import pi
import numpy as np
import cv2
from shapes import heights,disk
from shaders import Surface
from liquid import sheet


def whip(s,bed,center):
    """Trace an expanding strand of aerated cream around a soft filled center.
    Unequal ridges from the fluted tip wind around a tapering final curl.
    """
    r=s.rng
    m=Surface('Cream','fff3d6',.384,scatter=3.1)
    bubble=m.cells(.58)
    fine=m.noise(.261,2)
    pore=m.ramp(bubble,[(.135,.98),(.26,.08),(.38,0.)])
    m.set('Base Color',m.mix('fff9e3','baa777',m.math('MULTIPLY',pore,.13)))
    m.bump(m.math('SUBTRACT',1.,pore),.189,.7).bump(fine,.118).bump(m.noise(3.8,3),.29)
    tip=int(r.integers(5,9))
    radius=r.uniform(24.8,30.8)
    height=radius*r.uniform(.83,1.07)
    # A parameter disk with enough vertical rings to resolve the tip.
    q,t,angle,faces=disk(168,28,98)
    bottom=angle<1.e-6
    cap=angle>pi-1.e-6
    u=np.where(cap,1.-.099*q,np.where(bottom,.087*q,.087+.814*angle/pi))
    helix=u*r.uniform(13.3,17.8)+t+r.uniform(-pi,pi)
    ripples=np.abs(np.sin(helix*.5))
    grooves=np.abs(np.sin(t*tip*.5-u*6.1+.61*np.sin(helix)))
    fold=.824+.164*grooves+.14*ripples
    width=radius*(1.-.08*np.sqrt(u)-.843*u**1.73)*fold
    width*=np.where(bottom,q**.81,np.where(cap,q,1.))
    # Curl over only in the narrow upper portion. Keep a broad attachment.
    dx=radius*(.305*u**8+.045*np.cos(helix-t))
    dy=radius*(.131*u**4+.075*np.sin(helix-t))
    x=center[0]+dx+width*np.cos(t)
    y=center[1]+dy+width*np.sin(t)
    below=heights(bed,x,y)
    # The bed is an exposed pancake. The lowest rings conform to its actual
    # griddle face. The nozzle first flares, then produces an isolated tip.
    plane=np.percentile(below,98)+.41
    z=np.where(bottom,below-.01,below+np.maximum(0.,plane-below)*np.minimum(1.,(u-.087)*14)+(u-.087)*height)
    z+=.014
    geo=(np.column_stack((x,y,z)),faces)
    whipped=s.ingredient('Whipped cream',170860,r.uniform(.201,.274))
    s.mesh('whipped cream',geo,m.mat,food=whipped)
    bed.cast(geo)


def dust(s,bed,center,radius):
    """Drop clumps of sugar through a sieve. Excess on steep slopes falls
    through. Individual crystals below the surface spacing are represented
    by an effective-density solid and surface roughness.
    """
    r=s.rng
    coords=bed.coords
    z=bed.z.copy()
    z[~np.isfinite(z)]=0.
    y,x=np.meshgrid(coords-center[1],coords-center[0],indexing='ij')
    d=np.hypot(x,y)
    support=cv2.dilate(z,np.ones((3,3),'uint8'))-cv2.erode(z,np.ones((3,3),'uint8'))
    def band(size):
        noise=r.standard_normal(z.shape,dtype='f')
        smoothed=cv2.GaussianBlur(noise,(0,0),size/bed.step)
        return smoothed/max(float(smoothed.std()),1.e-7)
    # Larger clumps form along the sweep, with sparse trails at the edges.
    patch=band(4.3)
    fine=band(.258)
    larger=band(.842)
    height=.263*(.88*fine+.431*larger+.288*patch)+.057
    height+=.087*np.sin(.14*x+.11*y)
    height*=np.clip((1.327*radius-d)/(radius*.538),0.,1.)
    height*=np.clip((1.57-support)/.97,0.,1.)
    # For each micro deposit the vertical thickness integrates the
    # sub-resolution packing of dry confectioners sugar.
    height=np.where(d<114.,np.maximum(height,0.),0.)
    geo=sheet(coords,z.astype(float)+.012,height.astype(float),.158)
    surface=Surface('Icing sugar','f7f3e8',.719,scatter=.37,transmission=.09)
    surface.set("Sheen Weight",.17)
    surface.bump(surface.noise(.227,2),.119,.74).bump(surface.noise(.53,4),.122)
    food=s.ingredient('Powdered sugar',169656,.584)
    s.mesh('powdered sugar',geo,surface.mat,food=food)
