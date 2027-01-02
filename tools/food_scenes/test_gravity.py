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

    def test_unsafe(self):
        floor=np.full((221,221),-np.inf,dtype='f')
        with self.assertRaises(ValueError): settle(self.body,np.eye(3),[0.,0.],floor,.32)
        with self.assertRaises(ValueError): settle(self.body,np.eye(3),[0.,0.],floor,0.)
        v,f=box(-1.,1.)
        with self.assertRaises(ValueError): solid((v,f+[(0,2,10)]))
