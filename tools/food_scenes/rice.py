"""Cooked grain geometry, optical response and orientation correlations."""
from math import pi,sin,cos
import numpy as np
from geometry import rings
from shaders import Surface


def starch(brown,moisture):
    # Swollen starch distributes illumination through the kernel. Use diffuse
    # subsurface transport with a separate rough, water-rich surface lobe.
    s=Surface('brown rice' if brown else 'white rice','efe6cb',.34,
              scatter=1.06+.88*moisture,coat=.046+.08*moisture)
    scatter=.58+.28*moisture-(.074 if brown else 0.)
    s.set('Subsurface Weight',scatter)
    s.set('Subsurface Radius',(1.,.956,.87))
    s.set('Transmission Weight',.037+.087*moisture)
    grain=s.noise(2.4,3,.46,stretch=(1.61,.34,.32))
    starch=s.noise(4.76,4,.27)
    palm=s.mix(s.mix(grain,starch,.44),s.node('ObjectInfo').outputs['Random'],.15)
    palette=['ae7548','c9975f','dfb77c','efd098','f9e6be'] if brown else [
             'd2c6ae','e6dbc4','f3edda','f7f5ee','fcfaf7']
    pigment=s.ramp(palm,list(zip((.24,.374,.477,.61,.82),palette)))
    # Hydration exposes pale starch through a patchy outer layer,
    # most visible at the steamed tips of brown rice.
    axis=s.axis('X',True)
    tip=s.math('ABSOLUTE',s.math('SUBTRACT',axis,.5))
    split=s.math('ADD',tip,s.math('MULTIPLY_ADD',grain,.69,-.25))
    pale=s.ramp(split,[(.37,.0),(.56,.086),(.64,.57),(.76,.91)])
    s.set('Base Color',s.mix(pigment,'fcf5ea',pale))
    s.set('Roughness',s.ramp(starch,[(.25,.35),(.51,.245),(.72,.145)]))
    s.set('IOR',1.361).set('Coat IOR',1.333).set('Coat Roughness',.21)
    s.bump(grain,.063 if brown else .036,.45)
    # Straight-through direct-light term approximates forward scattering
    # through one to two thin grains. Indirect paths use the full material.
    # Two shadow interfaces for a roughly 1.8 mm mean chord. The
    # extinction coefficient is an estimate in inverse millimeters.
    mu=(.252 if brown else .177)-.112*moisture
    a=float(np.exp(-mu*.9))
    s.transmit_shadows((a,.988*a,.96*a),translucent=.27+.12*moisture)
    return s.mat


def kernel(r,length,width,height,moisture):
    # The grain lies along x. A monotone spine keeps even the split end
    # sections ordered. Polar exponent controls the rounded, hydrated tips.
    n,m=16,16
    profile=[(0.,-1.)]
    curve=r.uniform(.044,.16)
    shape=r.uniform(.62,.895)-.114*moisture
    for j in range(1,m):
        theta=pi*j/m
        profile.append((sin(theta)**shape,-cos(theta)))
    profile.append((0.,1.))
    taper=r.uniform(-.15,.19)
    crease=r.uniform(.06,.284)
    phase=r.uniform(-pi,pi)
    bend=r.uniform(-.12,.12)
    tip=r.uniform(-.22,.14)
    broken=r.random()<.083
    v,f=rings(profile,n)
    x,y,z=np.asarray(v)[:,(2,0,1)].T
    # Endosperm, one longitudinal seam, two flattened faces. Swollen cores
    # press against each other. Some retain a notched or broken tip.
    t=np.arctan2(z,y)
    bulb=1.+taper*x+tip*x**4
    d=.036*np.sin(3*t+x+phase)+.022*np.sin(5*t-x*2.1+phase)
    phi=t+phase+x*.26
    fold=crease*np.maximum(0.,np.cos(phi))**23
    relief=1.+d-fold
    u=np.abs(np.cos(t))**2.56+np.abs(np.sin(t))**2.56
    y=width*y*bulb*relief*u**(-1/2.56)
    z=height*z*relief*(1.-.052*x)*u**(-1/2.56)
    y+=curve*length*(x*x-.29)
    z+=width*(bend*np.sin(pi*x+phase)+.105*x*x)
    if broken:
        x=np.minimum(x,.352)+.24*np.maximum(x-.352,0.)
    x*=length
    triangles=[(face[0],face[k-1],face[k]) for face in f for k in range(2,len(face))]
    return np.column_stack((x,y,z)),triangles


def volume_mm3(geo):
    # Use the same triangles as the volume calculation on the final Blender mesh.
    v,f=geo
    a,b,c=np.asarray(v)[np.asarray(f)].transpose(1,0,2)
    return float(np.sum(a*np.cross(b,c))/6.)


def portions(r,medium,moisture,grams,density):
    stock=[]
    for _ in range(33):
        a=r.uniform(2.84,3.88) if medium else .5*np.clip(r.normal(9.84,.74),8.2,11.98)
        b=r.uniform(1.254,1.517) if medium else a/np.clip(r.normal(3.99,.37),3.37,4.8)
        c=r.uniform(.973,1.24)
        stock.append(kernel(r,a,b*(.974+.072*moisture),c*(.961+.112*moisture),moisture))
    volumes=np.array([volume_mm3(geo) for geo in stock])
    # Sample until the next grain would be farther from the requested mass.
    n=int(np.ceil(grams*1000./density/volumes.min()))+1
    shapes=r.integers(0,len(stock),n)
    running=volumes[shapes].cumsum()*density*.001
    end=int(np.argmin(np.abs(running-grams)))+1
    return stock,shapes[:end]


def poses(r,stock):
    bank=[]
    for k in range(12):
        for item in range(len(stock)):
            rot=(r.uniform(-1.42,1.42),r.normal(0.,.125 if k%4 else .38),
                 -pi/2.+pi*(k+r.uniform(-.35,.35))/12+(pi if r.random()<.5 else 0.))
            bank.append((item,rot))
    return bank
