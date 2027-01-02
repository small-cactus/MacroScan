"""Force balance and label invariance for flexible, non-uniform sheets."""
import unittest
from collections import Counter

import bpy
import numpy as np

from contact import Bed
from gravity import solid
from greens import gravity_sheet, sheet_faces, material_sheet, KINDS
from layers import contact_plane,balance
from topology import self_intersections


def volume(xyz,faces):
    v=xyz[np.asarray(faces)]
    return np.linalg.det(v).sum()/6.


class FlexibleTests(unittest.TestCase):
    def test_polygon_optimum(self):
        # Three non-collinear contacts around the origin. Their common
        # plane solves the lower-bound problem regardless of the other gaps.
        r=np.random.default_rng(253)
        for n in (21,519,1700):
            for _ in range(8):
                xy=r.normal(0.,4.,(n,2))
                xy[:3,:]=np.array([[-4.,.5],[.34,-3.2],[2.9,2.3]])
                plane=np.r_[r.uniform(-.51,.51,2),r.uniform(-5.,3.)]
                z=xy@plane[:2]+plane[2]
                z[3:]-=r.exponential(1.6,n-3)
                a=contact_plane(xy,z)
                np.testing.assert_allclose(a,plane,atol=1.e-8)
        np.testing.assert_allclose(contact_plane(xy,np.full(n,-5.)),[0.,0.,-5.])
        with self.assertRaises(ValueError): contact_plane([],[])

    def test_obstacle_load(self):
        floor=np.zeros((21,31))
        floor[10,15]=12.
        rest=np.zeros_like(floor)
        light=gravity_sheet(floor,rest,.08)
        heavy=gravity_sheet(floor,rest,2.)
        self.assertTrue((heavy>=floor).all())
        self.assertGreater(light.sum(),heavy.sum())
        np.testing.assert_allclose(light,light[::-1,::-1])
        np.testing.assert_allclose(heavy+13.,gravity_sheet(floor+13.,rest,2.),atol=1.e-8)
        with self.assertRaises(ValueError): gravity_sheet(floor,rest,-3.)

    def test_tissue(self):
        r=np.random.default_rng(218)
        bed=Bed(74.,step=.35)
        xx,yy=np.meshgrid(bed.coords,bed.coords)
        bed.z[:]=13.+.081*xx+.132*yy
        trials=[(kind,False) for kind in KINDS]+[(kind,True) for kind in ('cos','green','red')]*3
        for kind,chopped in trials:
            x,y,z,thick,*_=material_sheet(kind,r,50.,chopped=chopped)
            faces=sheet_faces(*x.shape)
            self.assertTrue((thick>0.).all())
            self.assertTrue((np.diff(y,axis=1)>0.).all())
            v=np.column_stack((np.tile(x.ravel(),2),np.tile(y.ravel(),2),
                               np.r_[z.ravel(),(z+thick).ravel()]))
            after=balance(bed,v,faces)
            self.assertTrue(np.isfinite(after).all())
            np.testing.assert_allclose(volume(after,faces),volume(v,faces),rtol=1.e-9)
            old=solid((v,faces))[2]
            new=solid((after,faces))[2]
            np.testing.assert_allclose(old[:2],new[:2],atol=1.e-9)
            self.assertFalse(len(self_intersections(after,faces)))
            pairs=Counter(pair for i,j,k in faces for pair in ((i,j),(j,k),(k,i)))
            self.assertTrue(all(pairs[v,u]==n==1 for (u,v),n in pairs.items()))
