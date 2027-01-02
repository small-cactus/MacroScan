"""Carve a shaped roast through its crust. Lengths are in millimeters."""
from math import pi,sin,cos
import numpy as np
from implicit import Solid,value_noise
from shaders import Surface
from shapes import attribute,heights,shader_attr


def roast_material(chicken):
    mat=Surface('Roasted chicken' if chicken else 'Grilled steak','914021',.277,scatter=1.66,coat=.16)
    rind=shader_attr(mat,'rind')
    toast=shader_attr(mat,'toast')
    fat=shader_attr(mat,'seam')
    large=mat.noise(15.8,5,.7)
    fiber=mat.noise(2.77,4,.67,stretch=(.57,2.96,.83))
    fine=mat.noise(.63,2,.47,stretch=(.73,1.3,.93))
    heat=mat.math('ADD',toast,mat.mix(large,fiber,.39))
    # Color, roughness and wrinkle depth depend on contact with the pan.
    if chicken:
        shades=[(.17,'efce92'),(.342,'f6bd6c'),(.47,'e99b44'),(.583,'b74e15'),(.708,'712108'),(.804,'3b190e'),(.96,'160f0b')]
        meat=[(.16,'b88550'),(.377,'dbbd93'),(.585,'f2dfbd'),(.736,'fff1d2')]
    else:
        shades=[(.16,'be7135'),(.32,'a5592b'),(.464,'804225'),(.548,'612d19'),(.674,'3a1b0d'),(.808,'21110b'),(.98,'120e0c')]
        meat=[(.17,'7c201f'),(.362,'9f3734'),(.512,'c0574f'),(.64,'d88072'),(.8,'dca58b')]
    skin=mat.ramp(heat,shades)
    rare=mat.ramp(mat.mix(fiber,large,.44),meat)
    # The interior is exposed only along the knife cuts.
    flesh=mat.mix(rare,'e7c69d' if chicken else '9d5c48',mat.ramp(rind,[(.0,0.),(.27,1.)]))
    weight=mat.ramp(rind,[(.24,0.),(.76,.76),(.99,1.)])
    color=mat.mix(flesh,skin,weight)
    color=mat.mix(color,mat.ramp(heat,[(.23,'efd9a5'),(.51,'c68643'),(.71,'8a3d18'),(.884,'4b2605')]),fat)
    char=mat.ramp(mat.cells(2.62),[(.071,.66),(.147,.51),(.167,0.)])
    mat.set('Base Color',mat.mix(color,'23150e',mat.math('MULTIPLY',char,weight)))
    mat.set('Roughness',mat.ramp(mat.mix(fiber,large,.56),[(.26,.127),(.485,.253),(.761,.452)]))
    mat.bump(large,1.28,.682).bump(fiber,.411,.77).bump(char,.36,.51).bump(fine,.15,.78)
    return mat.mat


def rounded_max(a,b,radius):
    h=np.maximum(0.,radius-np.abs(a-b))/radius
    return np.maximum(a,b)+.25*radius*h*h


def roast(s,bed,center,angle,kind):
    """Round off a breast/shoulder, sear the outside, then optionally slice.

    Model a whole piece using one continuous field. Union volume excludes
    cutting gaps. Nutrients apply only to the solid actually served.
    """
    r=s.rng
    chicken=kind=='chicken'
    field=Solid(((-61.,-85.,6.),(61.,85.,65.)),.833)
    x,y,z=np.ix_(*field.coords)
    # Sample the same deposited oil/plate interface as the rest of the meal.
    xx=center[0]+x*cos(angle)-y*sin(angle)
    yy=center[1]+x*sin(angle)+y*cos(angle)
    scale=np.minimum(1.,124./np.maximum(.01,np.hypot(xx,yy)))
    base=heights(bed,xx*scale,yy*scale)+.081
    a,b=r.uniform(30.,35.1),r.uniform(49.,65.)
    thick=r.uniform(25.,36.4) if chicken else r.uniform(20.,33.4)
    power=r.uniform(2.,2.72) if chicken else r.uniform(2.3,3.18)
    curl=r.uniform(-5.4,5.4)
    taper=r.uniform(.294,.425) if chicken else r.uniform(-.156,.17)
    rise=r.uniform(.22,.328) if chicken else r.uniform(-.17,.17)
    bend=r.uniform(.053,.17)
    rimside=r.choice([-1.,1.])
    phase=r.uniform(0,2*pi)

    def coords(x,y):
        v=y/b
        width=a*np.maximum(.324,1.-v*taper)
        u=(x+curl*np.sin(2.47*v+phase)+1.07*np.sin(.128*y+.29))/width
        rad=(np.abs(u)**power+np.abs(v)**power)**(1./power)
        rad+=.055*np.sin(5.*np.arctan2(v,u)+phase)*np.minimum(1.,rad)
        height=thick*(1.-rise*v-(.395 if chicken else .213)*rad**2-.073*u)
        height+=1.9*np.sin(x*.14-y*.052)-1.24*np.cos(y*.275+x*.096+phase)
        return rad,height,u,v

    rad,cap,u,v=coords(x,y)
    side=a*(rad-1.)+np.maximum(0.,z-base-4.)*bend
    # A shallow groove in the fatty edge, dimples in the seared face.
    groove=1.+rimside*u+.073*np.sin(.17*y+.243*z)
    side+=2.2*np.exp(-((groove-.064)/.057)**2)
    f=rounded_max(side,z-base-cap,6.)
    close=np.where(np.abs(f)<7.)
    pts=np.column_stack([c[k] for c,k in zip(field.coords,close)])
    grain=pts*[1.,.52,1.]
    char_scale=r.uniform(10.8,16.3)
    slope=r.uniform(-.74,.74)
    strength=r.choice([0.,r.uniform(.39,.79),r.uniform(.85,1.2)])
    def grille(x,y):
        g=(y+slope*x+1.13*np.sin(.05*x+.03*y))/char_scale
        return np.maximum(0.,np.cos(2*np.pi*g))**2.35
    ridges=grille(*pts.T[:2])
    rough=1.06*value_noise(pts,7.,r)+.62*value_noise(grain,2.42,r)+.238*value_noise(pts,1.23,r)
    f[close]+=np.clip(rough,-4.,4.)+ridges*strength*1.37
    uncut=rounded_max(f,base-z,2.8)
    field.value=uncut
    cuts=[]
    if r.random()<.69:
        spacing=r.uniform(14.8,22.5)
        skew,shear=r.uniform(-.32,.32),r.uniform(-.34,.24)
        knife=np.random.default_rng(int(phase*1.e13))
        for station in np.arange(-b*.71,b*.8,spacing):
            # Adjacent strokes have correlated directions and slightly
            # different widths. The two faces of a slice need not be parallel.
            dx=skew+knife.uniform(-.107,.107)
            dz=shear+knife.uniform(-.148,.148)
            axis=y+dx*x+dz*(z-20.)
            loc=station+r.uniform(-2.18,2.18)
            gap=r.uniform(.993,2.15)
            cut=gap-np.abs(axis-loc)
            field.value=rounded_max(field.value,cut,.69)
            cuts.append(dict(center_mm=loc,half_gap_mm=gap,x_slope=dx,z_slope=dz))
    p,faces=field.extract()
    # Find the surface before the cut by trilinear interpolation. This
    # tracks changes in distance to crust, including near the uneven tip.
    pos=(p-field.lo)/field.step
    indices=np.floor(pos).astype(int)
    frac=pos-indices
    d=np.zeros(len(p))
    for step in np.ndindex(2,2,2):
        d+=uncut[tuple((indices+step).T)]*np.prod(np.where(step,frac,1.-frac),axis=1)
    x,y,z=p.T
    rad,h,u,v=coords(x,y)
    rind=np.clip(1.+d/4.7,0.,1.)
    natural=value_noise(p,10.,r)
    g=grille(x,y)*np.clip(.71+.377*natural,0.,1.26)
    toast=r.uniform(-.058,.035)+strength*.47*g*np.clip((z-13.)/10.,0.,1.)+.048*natural
    seam=np.clip((.22-np.abs(.832+rimside*u+.061*np.cos(.237*y+.09*z)))*6.6+.34*natural,0.,1.)
    seam*=.129 if chicken else .487
    geo=p,faces.tolist()
    rot=0.,0.,angle
    xyz=(*center,0.)
    food=s.ingredient('Roast chicken breast' if chicken else 'Grilled shoulder steak',
                      171477 if chicken else 169479,r.uniform(.975,1.054))
    ob=s.mesh(kind,geo,roast_material(chicken),xyz,rot,food)
    for key,attr in [('rind',rind),('seam',seam),('toast',toast)]: attribute(ob,key,attr)
    bed.cast(geo,rot,xyz)
    return float(z.max()),dict(cuts=cuts,grill_strength=float(strength),grill_pitch_mm=char_scale)
