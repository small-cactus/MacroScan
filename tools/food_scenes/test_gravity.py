"""Tilted blocks on known supports, in millimeters."""
import unittest
import numpy as np
from gravity import solid,tilts,settle
from test_mass import box


class GravityTests(unittest.TestCase):
    def setUp(self):
        v,f=box(-1.,1.)
        self.body=solid((v*[18.,9.,4.],f))
        self.step=.32
        self.grid=np.arange(-110,111)*self.step

    def test_envelopes(self):
        import bpy
        from contact import footprint
        from gravity import raster
        from mathutils import Matrix,Euler
        from geometry import ellipsoid
        for shape in (self.body,solid(ellipsoid((8.4,6.68,3.48),32))):
            for tilt in tilts(.294,5):
                e=Matrix(tilt).to_euler()
                R=np.asarray(Euler(e).to_matrix())
                current=raster(shape,R,self.step)
                ref=footprint(shape[:2],e,self.step)
                self.assertEqual(len(current.x),len(ref.x))
                def ordered(s):
                    i=np.lexsort([s.y,s.x])
                    return np.column_stack((s.x,s.y,s.bottom,s.top))[i]
                np.testing.assert_allclose(ordered(current),ordered(ref),atol=.00027)
        with self.assertRaises(ValueError): raster(self.body,np.eye(3),0.)

    def test_plate(self):
        rotation=tilts(.278)[3]
        floor=np.full((221,221),11.,'f')
        R,pos,delta=settle(self.body,rotation,[0.,0.],floor,self.step)
        self.assertGreater(delta,4.)
        np.testing.assert_allclose(pos,[0.,0.,15.],atol=.04)
        self.assertAlmostEqual(R[2,2],1.,places=5)
        np.testing.assert_allclose(R.T@R,np.eye(3),atol=1.e-8)

    def test_slope(self):
        floor=np.ascontiguousarray(8.+np.full((221,1),1.)*(self.grid*.18),dtype='f')
        R,pos,delta=settle(self.body,np.eye(3),[0.,0.],floor,self.step)
        self.assertGreater(delta,2.8)
        np.testing.assert_allclose(pos[2],8.+4.*np.hypot(1.,.18),atol=.044)
        self.assertAlmostEqual(R[2,0],.18/np.hypot(1.,.18),places=2)

    def test_slip(self):
        # Small shear should not disturb the lateral position. A steep
        # slope should carry the block towards the lower edge.
        for slope in (.13,.54):
            floor=np.ascontiguousarray(22.+np.full((221,1),1.)*(self.grid*slope),dtype='f')
            _,pos,_=settle(self.body,np.eye(3),[0.,0.],floor,self.step)
            if slope==.13: self.assertAlmostEqual(pos[0],0.)
            else: self.assertLess(pos[0],-2.)

    def test_small_piece_lands_on_ridges(self):
        import bpy
        from contact import Bed,footprint
        from mathutils import Euler
        from gravity import repose
        step=.34
        bed=Bed(42.,step)
        x,y=np.meshgrid(bed.coords,bed.coords)
        bed.z[:]=8.+.21*x+.76*np.sin(x*2.)+.23*np.sin(y*3.2)
        piece=box(-1.,1.)
        shape=(piece[0]*[6.,4.,3.],piece[1])
        stamp=footprint(shape,(.37,.3,.9),step)
        before=bed.z.copy()
        at,rotation,record=repose(bed,stamp,[(0.,0.),(-12.,8.),(13.,-9.)],[0.,6.,5.],.16)
        self.assertGreater(record['drop_mm'],0.)
        self.assertGreater(record['support_mm2'],.6)
        self.assertGreaterEqual(record['margin_mm'],-.25)
        self.assertFalse(np.array_equal(bed.z,before))
        final=footprint(shape,rotation,step)
        i,j=np.rint(np.asarray(at[:2])/step).astype(int)+bed.mid
        ys,xs=final.y+j,final.x+i
        self.assertAlmostEqual(np.min(at[2]+final.bottom-before[ys,xs]),-.16)
        np.testing.assert_allclose(bed.z[ys,xs],np.maximum(before[ys,xs],final.top+at[2]))
        R=np.asarray(Euler(rotation).to_matrix())
        self.assertAlmostEqual(np.linalg.det(R),1.,places=6)

    def test_unsafe(self):
        floor=np.full((221,221),-np.inf,dtype='f')
        with self.assertRaises(ValueError): settle(self.body,np.eye(3),[0.,0.],floor,.32)
        with self.assertRaises(ValueError): settle(self.body,np.eye(3),[0.,0.],floor,0.)
        v,f=box(-1.,1.)
        with self.assertRaises(ValueError): solid((v,f+[(0,2,10)]))
