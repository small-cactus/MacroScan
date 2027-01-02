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
    m=Surface('soft yolk','ff9c0a',.217,scatter=2.89,coat=.072)
    grain=m.noise(8.7,4,.519)
    shades=r.choice([['dc4f02','ef7410','ff9703'],['ee7601','ff9d03','ffb914'],
                     ['f18900','ffaf00','ffca09']])
    color=m.ramp(grain,[(.163,shades[0]),(.48,shades[1]),(.804,shades[2])])
    m.set('Base Color',m.mix(color,'ffefc9',shader_attr(m,'veil')))
    m.set('Roughness',m.ramp(grain,[(.21,.166),(.719,.246)]))
    m.bump(m.noise(13.),.309).bump(m.noise(2.14),.052)
    return m.mat


def fried(s,bed,center,angle,size=1.):
    r=s.rng
    # Thin albumen spreads in the pan. A hot uneven perimeter crisps up.
    q,t,e,f=disk(320,85,9,paired_faces=True)
    top=.5-.5*np.cos(e)
    grain=waves(r,t,[(2,6,.088),(7,16,.038),(19,54,.015),(55,92,.005)])
    rad=(q+.012*np.sin(e))*(1.+grain)*size
    x,y=rad*np.cos(t)*r.uniform(50.,57.),rad*np.sin(t)*r.uniform(38.,45.)
    px,py=place_xy(x,y,center,angle)
    u,v=r.uniform([-13.,-6.],[13.,6.])
    radius=size*r.uniform(20.49,23.39)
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
        cover=np.maximum(upper,cv2.dilate(cover,kernel)-bed.step*.688)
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
    thick=5.56+2.07*np.exp(-((d-radius)/8.7)**2)-2.27*q
    thick+=.39*cloud+.128*micro+froth*.68
    thick-=2.36*np.clip((radius+1.9-d)*.208,0.,1.)
    thick=np.maximum(.91,thick*(1.-.622*lace)+.59*lace*micro)
    fold=np.maximum(.0,1.11*cloud+.98)*lace
    z=base+.061+fold+top*thick
    crisp=np.clip(lace+.173*micro+.299*cloud-.26,0.,1.)*np.clip((q-.669)*5.,0.,1.)
    geo=np.column_stack((px,py,z)),f
    # Only retained pan fat is present in the serving. The thin crisp
    # edges share the white's nutrient vector. The yolk can be left behind.
    mixture={172183:31.,171413:r.uniform(.63,3.51)}
    if r.random()<.76: mixture[173468]=r.uniform(.035,.158)
    food=s.mixture('Egg white fried in olive oil',mixture,.969)
    white=s.mesh('albumen',geo,fried_mat(),food=food)
    attribute(white,'crisp',crisp)
    attribute(white,'froth',np.clip(froth*.57,0.,1.))
    bed.cast(geo)
    # The underside of the yolk shares the white's actual piecewise-linear
    # surface. Cutting this layer on an independent grid leaves a conspicuous
    # dark contact ring or forces a yolk through a ridge in the cooked white.
    from liquid import contour,deposit
    tris=np.asarray(f,dtype=np.int32)
    tris=tris[np.all(e[tris]>np.pi-.0001,axis=1)]
    polar=np.arctan2(y-v,x-u)
    rr=np.hypot(x-u,(y-v)*1.055)/(radius*(1.+waves(r,polar,[(2,3,.036),(4,8,.016),(9,15,.0076)])))
    u0=np.median(z[(rr<.89)&(e>np.pi-.001)])
    curve=np.clip(1.-rr*rr,0.,1.)
    # High surface tension smooths the exposed top. Approach the actual
    # contact line continuously through the thin cooked edge.
    fall=np.clip(curve*4.5,0.,1.)
    fall=fall*fall*(3.-2.*fall)
    cap=curve*(1.+.57*(1.-curve))*r.uniform(14.55,17.84)
    cap*=1.-.28*(1.-fall)
    h=cap+fall*np.clip(u0-z-.034*(x-u),-cap*.49,cap*.51)
    geo=contour(np.column_stack((px,py,z+.005,h)),tris,.046)
    yolk=s.ingredient('Soft egg yolk',172184,1.029)
    ob=deposit(s,'yolk',geo,yolk_mat(r),yolk)
    n=len(geo[0])//2
    depth=geo[0][n:,2]-geo[0][:n,2]
    rim=value_noise(geo[0][n:],5.32,r)
    veil=np.clip(1.-depth/(6.9+2.87*np.clip(rim,-1.,1.)),0.,1.)**1.32
    attribute(ob,'veil',np.tile(veil,2))
    bed.cast(geo)
    return dict(albumen=food,yolk=yolk,radius_mm=radius,peak_mm=float(geo[0][:,2].max()),
                albumen_cc=s.entries[food]['volume_cc'],yolk_cc=s.entries[yolk]['volume_cc'])


def brunch(s,base,kind):
    from shapes import dish_bed
    from bread import toast
    from seasoning import cracked_pepper,sprinkle
    r=s.rng
    angle=r.uniform(0.,tau)
    bed=dish_bed(kind,base,.42)
    center=r.uniform(-6.,6.,2)
    if s.menu=='brunch':
        side=np.array((-sin(angle),cos(angle)))
        center=center*.31-side*(30. if kind=='plate' else 21.)
    bread=toast(s,bed,center,angle)
    from avocado import fan,smashed
    avo=egg=None
    if s.menu=='avocado':
        avo=fan(s,bed,center,angle)
    else:
        if s.menu in ('avocado-egg','brunch'): avo=smashed(s,bed,center,angle)
        offset=r.uniform([-9.,-5.],[9.,5.])
        where=center+np.array((cos(angle)*offset[0]-sin(angle)*offset[1],
                               sin(angle)*offset[0]+cos(angle)*offset[1]))
        egg=fried(s,bed,where,angle+r.uniform(-.45,.45),r.uniform(.988,1.062))
    cracked_pepper(s,bed,[center],int(r.integers(23,66)))
    if avo or r.random()<.46: sprinkle(s,bed,center,angle)
    s.solver=dict(engine='skillet',bread=bread,egg=egg,avocado=avo,step_mm=bed.step)
    s.frame_width_mm=r.uniform(154.,207.)
    if s.menu=='brunch':
        from greens import toss
        salad_center=side*(57. if kind=='plate' else 48.)
        s.solver['greens']=toss(s,bed,salad_center,angle,radius=(58.,28.),
                                count=int(r.integers(20,35)),kinds=('red','green','rocket','spinach','spinach'),wet=True)
        s.frame_width_mm=r.uniform(221.,267.)
    return (egg or avo)['peak_mm']
