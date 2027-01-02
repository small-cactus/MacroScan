"""Procedural timber, veined stone and reactive glazes in local metric coordinates."""
from shaders import Surface


def wood(dark, rng):
    s=Surface('walnut' if dark else 'oak','99512d',.47,coat=.11)
    m=s.math
    # A board intersecting warped cylinders through the tree's heart.
    # Grain curls around the occasional local knot. Distances in millimetres.
    x,y,z=[m('MULTIPLY',s.axis(axis),1000) for axis in 'XYZ']
    tilt=rng.uniform(-.23,.23)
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
    grain=s.mix(s.mix(fiber,wave,.37),latewood,.34)
    palette=('21150e','442a21','654032','885d44','a77850') if dark else (
             '5f381d','966338','b98652','d7ab74','e4c492')
    natural=s.ramp(grain,list(zip((.235,.35,.47,.58,.7),palette)))
    pores=s.noise(.33,detail=2,stretch=(15,1,1))
    vessels=s.ramp(pores,[(.33,.22),(.51,.01),(.8,.005)])
    stain=s.ramp(m("MULTIPLY",knot,.08),[(0,.68),(.7,.3),(.98,.0)])
    curl=s.ramp(burl,[(.03,0.),(.98,.14)])
    wood=s.mix(s.mix(natural,'2b1408',vessels),'361909',m('ADD',stain,curl))
    s.set('Base Color',wood)
    s.set('Roughness',s.ramp(fiber,[(.28,.59),(.6,.39),(.73,.33)]))
    return s.bump(latewood,.055).bump(vessels,.13).bump(fiber,.028).mat


def stone(palette,rng):
    light=palette[0][0]!='3'
    s=Surface('marble' if light else 'soapstone',palette[1],.3,coat=.16)
    matrix=s.noise(66.,detail=9,stretch=(.61,1.5,1),warp=1.03)
    flecks=s.noise(.98,detail=2,warp=.91)
    cloud=s.noise(23.,detail=6,stretch=(.37,1,1),warp=1.46)
    base=s.ramp(s.mix(matrix,cloud,.44),[(.20,palette[0]),(.44,palette[1]),(.83,palette[2])])
    calcite=s.noise(rng.uniform(158,270),detail=7,warp=.64,stretch=(.74,1.34,1))
    field=s.mix(calcite,cloud,.082)
    vein=s.ramp(field,[(.40,0),(.46,.07),(.476,.18),(.479,.62),(.482,.05),(.52,0)])
    fine=s.ramp(calcite,[(.52,0.),(.536,.03),(.538,.24),(.541,.02),(.56,0.)])
    col=s.mix(base,'63625e' if light else 'b8b3ac',vein)
    col=s.mix(col,'a0907e' if light else 'aba394',fine)
    col=s.mix(col,flecks,.16,'MULTIPLY')
    s.set('Base Color',col)
    s.set('Roughness',s.ramp(cloud,[(.25,.23),(.68,.36)]))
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
