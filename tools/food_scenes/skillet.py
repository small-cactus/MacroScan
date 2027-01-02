"""Hot oil bubbles, crisp lace and a soft yolk over toast."""
import cv2
from math import sin,cos,tau
import numpy as np
from shaders import Surface
from shapes import disk,waves,heights,attribute,shader_attr
from implicit import value_noise
from supper import place_xy


def fried_mat():
    m=Surface('fried white','faf7ee',.332,scatter=1.91,coat=.08)
    lace=shader_attr(m,'crisp')
    bubble=shader_attr(m,'froth')
    grain=m.noise(1.87,4,.371)
    white=m.ramp(m.noise(11.,4),[(.19,'dbd7ba'),(.46,'f4f3e6'),(.744,'fffdf4')])
    amber=m.ramp(grain,[(.212,'713217'),(.422,'b9580b'),(.525,'de881f'),(.617,'febf4a'),(.78,'fbe9a3')])
    m.set('Base Color',m.mix(white,amber,lace))
    m.set('Roughness',m.ramp(m.mix(grain,bubble,.34),[(.24,.186),(.477,.327),(.75,.47)]))
    cooked=m.math('MULTIPLY',m.math('ADD',lace,bubble),grain)
    m.bump(m.noise(8.4),.35,.41).bump(grain,.148,.45).bump(cooked,.617,.725)
    return m.mat


def yolk_mat(r):
    m=Surface('soft yolk','ff9c0a',.217,scatter=2.23,coat=.09)
    grain=m.noise(8.7,4,.519)
    shades=r.choice([['dc4f02','ef7410','ff9703'],['ee7601','ff9d03','ffb914'],
                     ['f18900','ffaf00','ffca09']])
    color=m.ramp(grain,[(.163,shades[0]),(.48,shades[1]),(.804,shades[2])])
    m.set('Base Color',m.mix(color,'fff3a4',shader_attr(m,'veil')))
    m.set('Roughness',m.ramp(grain,[(.21,.166),(.719,.246)]))
    m.bump(m.noise(16.),.211).bump(m.noise(1.14),.036)
    return m.mat


def fried(s,bed,center,angle,size=1.):
    r=s.rng
    food=s.ingredient('Fried egg',173423,1.015)
    # Thin albumen spreads in the pan. A hot uneven perimeter crisps up.
    q,t,e,f=disk(320,85,9,paired_faces=True)
    top=.5-.5*np.cos(e)
    grain=waves(r,t,[(2,6,.088),(7,16,.038),(19,54,.015),(55,92,.005)])
    rad=(q+.016*np.sin(e))*(1.+grain)*size
    x,y=rad*np.cos(t)*r.uniform(46.,53.),rad*np.sin(t)*r.uniform(34.,38.4)
    px,py=place_xy(x,y,center,angle)
    u,v=r.uniform([-13.,-6.],[13.,6.])
    radius=size*r.uniform(18.8,21.9)
    d=np.hypot(x-u,y-v)
    # Close the smallest holes without injecting mass into the bread.
    # The cooked white can bridge pores but must follow the major contour.
    support=np.maximum(9.,bed.z)
    bridge=cv2.morphologyEx(support,cv2.MORPH_CLOSE,cv2.getStructuringElement(cv2.MORPH_ELLIPSE,(27,27)))
    upper=cv2.dilate(bridge,cv2.getStructuringElement(cv2.MORPH_ELLIPSE,(5,5)))
    # The underside can bend but cannot drop vertically off a crust edge.
    # Grow a conical envelope limiting slope in all eight directions.
    cover=upper
    kernel=np.ones((3,3),'f')
    for _ in range(round(24./bed.step)):
        cover=np.maximum(upper,cv2.dilate(cover,kernel)-bed.step*.93)
    cover=cv2.GaussianBlur(cover,(0,0),1.7/bed.step)
    base=heights(bed,px,py,np.maximum(upper,cover))
    v3=np.column_stack((x,y,np.zeros(len(x))))
    cloud=value_noise(v3,6.38,r)
    micro=value_noise(v3,1.04,r)
    lace=np.clip((q-.842)*6.3,0.,1.)
    # A ring of steam pockets rather than dots painted onto the texture.
    froth=np.zeros_like(x)
    for _ in range(85):
        alpha=r.uniform(0.,tau)
        a,b=r.uniform(.49,.977),r.uniform(.77,4.82)
        d2=(x-a*size*49.*cos(alpha))**2+(y-a*size*37.*sin(alpha))**2
        froth+=np.exp(-d2/b**2)*b*r.uniform(.37,.938)
    thick=5.33+2.13*np.exp(-((d-radius)/9.62)**2)-1.38*q
    thick+=.39*cloud+.138*micro+froth*.64
    thick-=2.34*np.clip((radius-d)*.206,0.,1.)
    thick=np.maximum(.91,thick*(1.-.622*lace)+.59*lace*micro)
    fold=np.maximum(.0,1.19*cloud+1.04)*lace
    z=base+.061+fold+top*thick
    crisp=np.clip(lace+.173*micro+.299*cloud-.26,0.,1.)*np.clip((q-.669)*5.,0.,1.)
    geo=np.column_stack((px,py,z)),f
    white=s.mesh('albumen',geo,fried_mat(),food=food)
    attribute(white,'crisp',crisp)
    attribute(white,'froth',np.clip(froth*.57,0.,1.))
    bed.cast(geo)
    # Flattened yolk on the white, with a thin opaque veil at the base.
    q,t,e,f=disk(163,44,15,paired_faces=True)
    rr=q*(1.+waves(r,t,[(2,3,.024),(4,7,.006)]))+.033*np.sin(e)
    x,y=radius*np.cos(t)*rr,radius*np.sin(t)*rr*.939
    px,py=place_xy(x+u,y+v,center,angle)
    bottom=heights(bed,px,py,cv2.dilate(bed.z,np.ones((3,3),'f')))+.042
    rise=1.66+r.uniform(10.1,13.6)*(1.-np.minimum(1.,q)**2)**.67
    top=np.maximum(bottom+1.36,np.percentile(bottom,68)+rise-.026*x)
    weight=.5-.5*np.cos(e)
    z=bottom*(1.-weight)+top*weight
    geo=np.column_stack((px,py,z)),f
    ob=s.mesh('yolk',geo,yolk_mat(r),food=food)
    veil=np.clip((q-.91)*7.3+(1.-weight)*.34+.13*np.sin(7.*t+q)+.14*np.cos(4.*t+q),0.,1.)
    attribute(ob,'veil',veil)
    bed.cast(geo)
    return dict(ingredient=food,radius_mm=radius,peak_mm=float(z.max()))


def brunch(s,base,kind):
    from shapes import dish_bed
    from bread import toast
    from seasoning import cracked_pepper,sprinkle
    r=s.rng
    angle=r.uniform(0.,tau)
    bed=dish_bed(kind,base,.42)
    center=r.uniform(-6.,6.,2)
    bread=toast(s,bed,center,angle)
    from avocado import fan,smashed
    avo=egg=None
    if s.menu=='avocado':
        avo=fan(s,bed,center,angle)
    else:
        if s.menu=='avocado-egg': avo=smashed(s,bed,center,angle)
        egg=fried(s,bed,center,angle,.914 if avo else 1.)
    cracked_pepper(s,bed,[center],int(r.integers(23,66)))
    if avo or r.random()<.46: sprinkle(s,bed,center,angle)
    s.solver=dict(engine='skillet',bread=bread,egg=egg,avocado=avo,step_mm=bed.step)
    s.frame_width_mm=r.uniform(154.,207.)
    return (egg or avo)['peak_mm']
