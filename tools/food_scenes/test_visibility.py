"""Analytic ray cases including occluders, near clipping, shared faces and misses."""
import unittest
import numpy as np
from test_mass import box
from visibility import Geometry


class Rays(unittest.TestCase):
    def test_depth(self):
        v,f=box(2.,2.5)
        b,g=box(4.,5.)
        vertices=np.vstack((v,b*[5.,5.,1.]))
        tris=np.vstack((f,np.array(g)+len(v)))
        obj=[3]*len(f)+[4]*len(g)
        p=np.array([[0.,0.,4.],[.23,1.,4.],[4.5,1.,4.],[8.,0.,4.],
                    [0.,0.,1.],[0.,.2,2.4999],[1.,1.,4.]])
        with Geometry(vertices,tris,obj) as s:
            hit,ids=s.first([0.,0.,0.],p,np.zeros(len(p)))
            np.testing.assert_allclose(hit,[.5,.5,1.,0.,0.,2./2.4999,.5])
            np.testing.assert_array_equal(ids,[3,3,4,0,0,3,3])
            data=s.first([0.,0.,0.],p[:1],[.79])
            self.assertAlmostEqual(data[0][0],1.)
        with self.assertRaises(ValueError): s.first([0.,0.,0.],p,np.zeros(len(p)))

    def test_flow(self):
        from flow import CODES,trace
        # A rear wall at 4 m, with the right half screened by a panel
        # at 2 m. A 1 m rightward step moves the wall two pixels left.
        v,f=box(2.,2.01)
        w,g=box(4.,4.01)
        vertices=np.vstack((v*[2.,4.,1.]+[2.,0.,0.],w*[9.,9.,1.]))
        tris=np.vstack((f,np.array(g)+len(v)))
        keys=[1]*len(f)+[2]*len(g)
        start=dict(K=[[8.,0.,4.],[0.,8.,3.],[0.,0.,1.]],width=8,height=6,
                   cv_camera_to_world_m=np.eye(4).tolist())
        finish=dict(start,cv_camera_to_world_m=np.eye(4).tolist())
        finish['cv_camera_to_world_m'][0][3]=1.
        z=np.full((6,8),4000.,'f')
        z[:,4:]=2000.
        with Geometry(vertices,tris,keys) as tree:
            data=trace(start,finish,z,tree)
            np.testing.assert_array_equal(data['status'][:,:2],CODES['outside'])
            np.testing.assert_array_equal(data['status'][:,2:4],CODES['occluded'])
            np.testing.assert_array_equal(data['status'][:,4:],CODES['visible'])
            np.testing.assert_allclose(data['delta_px'][:,2:4,0],-2.)
            np.testing.assert_allclose(data['delta_px'][:,4:,0],-4.)
            np.testing.assert_allclose(data['first_z_mm'][:,2:4],2000.)
            np.testing.assert_allclose(data['point_z_mm'][:,2:4],4000.)

    def test_invalid(self):
        v,f=box(2.,2.5)
        with self.assertRaises(ValueError): Geometry(v,f,[0]*len(f))
        with self.assertRaises(ValueError): Geometry(v,f+[(-1,1,2)],[1]*(len(f)+1))
        with self.assertRaises(ValueError): Geometry(v,f,[1]*(len(f)-1))
