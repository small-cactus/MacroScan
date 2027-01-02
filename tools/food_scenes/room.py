"""Physical support profiles shared by all meal generators."""
from math import sin,cos
import numpy as np

from geometry import rings
from tableware import wood,pottery
from interiors import room as kitchen


def vessel(s, kind, recipe):
    if kind=='skillet':
        from cookware import pan
        return pan(s)
    r=s.furnishings
    glaze=r.choice([['b8b3a9','e2dfd7','f8f6f1'],['171b20','2f3538','47504e'],
                    ['668784','758f90','809998'],['ad7f58','ceaa88','ead5bc']])
    ceramic=pottery(glaze,kind,s.furnishings)
    if kind=='board':
        mat=wood(r.random()<.4,s.furnishings)
        a=float(r.uniform(-.16,.16))
        s.support.append(s.block('end grain cutting board',(334,233,24),(0,0,12),mat,8,(0,0,a)))
        for sign in (-1,1):
            for x,y,w,d in [(sign*160,0,10,219),(0,sign*109,314,10)]:
                s.support.append(s.block('board rim',(w,d,14),(x*cos(a)-y*sin(a),x*sin(a)+y*cos(a),27),
                                         mat,3,(0,0,a)))
        return 24.
    if kind=='plate':
        profile=[(0,4),(65,4),(66,0),(70,0),(71,3),(96,6),(116,10),(134,16),
                 (136,18),(135.5,20),(134,21),(126,19),(109,13),(93,10),(85,9),(0,9)]
        h=9.
    else:
        profile=[(0,5),(46,5),(47,0),(52,0),(54,4),(63,8),(75,14),(84,23),(93,38),
                 (99,54),(102,68),(102,70),(101,71.5),(99,72),(97,71),(96,69),
                 (94,55),(88,39),(80,26),(69,18),(57,13),(43,11),(0,11)]
        s.bowl_scale=s.furnishings.uniform(.78,.94) if recipe=='berries' else 1.
        profile=[(r0*s.bowl_scale,z) for r0,z in profile]
        h=11.
    s.support.append(s.mesh(kind,rings(profile,192),ceramic))
    return h
