"""Procedural timber, veined stone and reactive glazes in local metric coordinates."""
from shaders import Surface


def wood(dark, rng):
    s=Surface('walnut' if dark else 'oak','99512d',.47,coat=.11)
    m=s.math
    # A board intersecting warped cylinders through the tree's heart.
    # Grain curls around the occasional local knot. Distances in millimetres.
    x,y,z=[m('MULTIPLY',s.axis(axis),1000) for axis in 'XYZ']
    tilt=rng.uniform(-.151,.163)
    u=m('MULTIPLY_ADD',x,tilt,y)
    across=m('ADD',u,rng.uniform(-90,90))
    wave=s.noise(41,detail=3,stretch=(6,1,1),warp=.17)
    warp=m('MULTIPLY_ADD',wave,7.,across)
    off=m('ADD',z,rng.uniform(32,100))
    dx=m('SUBTRACT',x,rng.uniform(-225,225))
    dy=m('SUBTRACT',u,rng.uniform(-175,175))
    knot=m('SQRT',m('ADD',m('MULTIPLY',dx,m('MULTIPLY',dx,.29)),m('MULTIPLY',dy,dy)))
    burl=m('DIVIDE',160,m('ADD',knot,4.8))
    radius=m('SQRT',m('ADD',m('MULTIPLY',warp,warp),m('MULTIPLY',off,off)))
    annual=m('MULTIPLY',m('ADD',radius,burl),rng.uniform(.39,.68))
    band=m('FRACT',m('MULTIPLY_ADD',s.noise(9,stretch=(11,1,1)),.57,annual))
    latewood=s.ramp(band,[(0,.48),(.16,.60),(.56,.52),(.84,.41),(.935,.14),(1,.45)])
    fiber=s.noise(1.54,detail=3,stretch=(26,1,1),warp=.27)
    annual_cloud=s.noise(43.,detail=4,stretch=(3.3,1.16,1),warp=.79)
    grain=s.mix(s.mix(fiber,wave,.39),latewood,.174)
    # The cut orientation and stain change subtly between joined planks.
    span=m('MULTIPLY_ADD',y,.01061,.276)
    part=m('FLOOR',span)
    t=m('FRACT',span)
    join=s.ramp(t,[(0.,.825),(.0016,.138),(.004,0.),(.996,0.),(.999,.26),(1.,.79)])
    shade=m('FRACT',m('MULTIPLY',m('SINE',m('MULTIPLY_ADD',part,45.5,26.41)),4567.87))
    grain=s.mix(s.mix(grain,annual_cloud,.22),shade,.053)
    palette=('27160f','42291f','613c2a','7f543e','976445') if dark else (
             '79512c','ab7748','c09261','dfb683','efcb9f')
    natural=s.ramp(grain,list(zip((.235,.35,.47,.58,.7),palette)))
    pores=s.noise(.33,detail=2,stretch=(15,1,1))
    vessels=s.ramp(pores,[(.33,.22),(.51,.01),(.8,.005)])
    stain=s.ramp(m("MULTIPLY",knot,.08),[(0,.68),(.7,.3),(.98,.0)])
    curl=s.ramp(burl,[(.03,0.),(.98,.14)])
    wood=s.mix(s.mix(natural,'2b1408',vessels),'361909',m('ADD',stain,curl))
    s.set('Base Color',s.mix(wood,'341a09',join))
    # Wiped areas dry differently. A glossy reflection changes across
    # the field instead of forming a hard disk over all the wood fibers.
    wipe=s.noise(35.,3.7,.381,stretch=(3.2,.49,1.))
    s.set('Roughness',s.ramp(s.mix(fiber,wipe,.49),[(.2,.674),(.46,.459),(.75,.282)]))
    s.set('Coat Roughness',s.ramp(annual_cloud,[(.19,.135),(.72,.429)]))
    s.bump(m('SUBTRACT',1.,join),.216,.59).bump(annual_cloud,.153,.261)
    return s.bump(latewood,.023).bump(vessels,.086).bump(fiber,.032).mat


def stone(palette,rng):
    light=palette[0][0]!='3'
    s=Surface('marble' if light else 'soapstone',palette[1],.3,coat=.16)
    matrix=s.noise(66.,detail=9,stretch=(.61,1.5,1),warp=1.03)
    flecks=s.noise(.98,detail=2,warp=.91)
    cloud=s.noise(23.,detail=6,stretch=(.37,1,1),warp=1.46)
    base=s.ramp(s.mix(matrix,cloud,.44),[(.20,palette[0]),(.44,palette[1]),(.83,palette[2])])
    calcite=s.noise(rng.uniform(217,303),detail=5,warp=.46,stretch=(.64,1.66,1))
    field=s.mix(calcite,cloud,.047)
    vein=s.ramp(field,[(.40,0),(.46,.07),(.476,.18),(.479,.62),(.482,.05),(.52,0)])
    fine=s.ramp(calcite,[(.52,0.),(.536,.03),(.538,.24),(.541,.02),(.56,0.)])
    opacity=s.ramp(matrix,[(.24,.087),(.49,.271),(.78,.86)])
    col=s.mix(base,'575c5a' if light else 'a69b86',s.math('MULTIPLY',vein,opacity))
    col=s.mix(col,'ae9e84' if light else '97918e',s.math('MULTIPLY',fine,opacity))
    col=s.mix(col,flecks,.16,'MULTIPLY')
    s.set('Base Color',col)
    s.set('Roughness',s.ramp(cloud,[(.25,.23),(.68,.36)]))
    s.set('Coat Roughness',s.ramp(matrix,[(.21,.069),(.67,.265)]))
    return s.bump(flecks,.027).bump(vein,.012).mat


def pottery(palette, kind, rng):
    # Radial slip bands are evaluated on the lathed body, including the rim.
    typ=rng.choice(['plain','rim','brush','speckled'],p=[.27,.29,.2,.24])
    if typ=='brush':
        palette=['b2b7b0','e2e7db','f9fbf7']
    s=Surface('ceramic '+typ,palette[1],.23,coat=rng.uniform(.09,.42))
    glaze=s.noise(14.,detail=5,warp=.4)
    pigment=s.ramp(glaze,[(.17,palette[0]),(.47,palette[1]),(.85,palette[2])])
    pigment=s.mix(pigment,str(palette[1]),.43)
    m=s.math
    x,y=[m('MULTIPLY',s.axis(axis),1000.) for axis in 'XY']
    dist=m('SQRT',m('ADD',m('MULTIPLY',x,x),m('MULTIPLY',y,y)))
    ridges=m('SINE',m('MULTIPLY_ADD',dist,3.7,glaze))
    pores=s.noise(.56,detail=2)
    dots=s.cells(rng.uniform(2.1,4.7))
    size=.145 if typ=='speckled' else .076
    freckles=s.ramp(dots,[(.001,.9),(size*.7,.68),(size,.03),(size*1.16,0.)])
    scale=.05 if typ=='plain' else .85
    pigment=s.mix(pigment,'442713',m('MULTIPLY',freckles,scale))
    # Hand-applied edge oxide pools at the lip.
    outer=102 if kind=='bowl' else 136
    radial=m('DIVIDE',m('MULTIPLY_ADD',glaze,1.32,dist),outer+1)
    if typ in ('rim','brush','speckled'):
        brush='274464' if typ=='brush' else rng.choice(['472916','7b4323','213d41','5c432b'])
        factor=s.ramp(radial,[(.956,0.),(.971,.05),(.979,.68),(.991,.98),(1.,.41)])
        pigment=s.mix(pigment,brush,factor)
        if typ=='brush':
            position=m('ARCTAN2',y,x)
            marks=m('SINE',m('MULTIPLY_ADD',position,rng.integers(58,103).item(),glaze))
            strokes=s.ramp(radial,[(.792,0),(.805,.88),(.81,0),(.818,.87),(.825,.09),
                                   (.858,.99),(.933,1.),(.937,.05),(.948,1.),(.959,.06)])
            faded=s.ramp(marks,[(0,0.),(.54,.93),(.98,1.)])
            pigment=s.mix(pigment,brush,m('MULTIPLY',strokes,faded))
    s.set('Base Color',pigment)
    s.set('Roughness',s.ramp(glaze,[(.29,.16),(.62,.235),(.89,.37)]))
    return s.bump(ridges,.018,.34).bump(pores,.021).bump(glaze,.092).mat
