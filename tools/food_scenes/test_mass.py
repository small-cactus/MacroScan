"""Analytic volume checks independent of Blender and of the meal generator."""
import unittest
import numpy as np

from mass import project


def box(z0,z1):
    v=np.array([(x,y,z) for z in (z0,z1) for x,y in ((-1,-1),(1,-1),(1,1),(-1,1))],float)
    f=[(2,1,0),(3,2,0),(4,5,6),(4,6,7)]
    for k in range(4):
        u=(k+1)%4
        f.extend([(k,u,u+4),(k,u+4,k+4)])
    return v,f


class ProjectionTests(unittest.TestCase):
    def test_half_crop(self):
        v,f=box(3,5)
        K=[[15,0,0],[0,15,10],[0,0,1]]
        g=np.zeros((20,20))
        project(v,f,K,g)
        self.assertAlmostEqual(g.sum(),4)
        self.assertGreaterEqual(g.min(),-1e-10)
        # A center pixel inside the cube subtends a square of side z/15.
        self.assertAlmostEqual(g[10,0],(5**3-3**3)/(3*15*15))
        self.assertEqual(np.count_nonzero(g[:,5:]),0)

    def test_resolution_and_pose(self):
        v,f=box(4,6)
        a=.61
        q=np.array([[np.cos(a),0,-np.sin(a)],[0,1,0],[np.sin(a),0,np.cos(a)]])
        v=(v-[0,0,5])@q+[1.1,-.8,6.]
        K=np.array([[21.,0,14.23],[0,20,13.13],[0,0,1]])
        low=np.zeros((28,28))
        high=np.zeros((112,112))
        project(v,f,K,low)
        project(v,f,np.diag([4,4,1])@K,high)
        self.assertAlmostEqual(low.sum(),8)
        np.testing.assert_allclose(high.reshape(28,4,28,4).sum((1,3)),low,atol=1e-10)
        # Equal rays through another object behind it add volume.
        project(v*2,f,K,low)
        self.assertAlmostEqual(low.sum(),72)

    def test_behind_lens_and_subpixel(self):
        K=np.array([[21.,0,14.23],[0,20.,13.13],[0,0,1.]])
        v,f=box(-8,-5)
        g=np.zeros((28,28))
        project(v,f,K,g)
        self.assertEqual(g.sum(),0)
        v,f=box(500.,500.005)
        project(v,f,K,g)
        self.assertAlmostEqual(g.sum(),.02,places=7)
        self.assertEqual(np.sum(g>1.e-9),1)

    def test_frustum(self):
        # Camera inside the solid. At positive z the four pixels have a
        # total square cross section z^2. Integrate over 0 to 1.
        v,f=box(-1,1)
        g=np.zeros((2,2))
        project(v,f,[[2,0,1],[0,2,1],[0,0,1]],g)
        np.testing.assert_allclose(g,1./12.,atol=1e-12)

    def test_bad_faces(self):
        with self.assertRaises(ValueError):
            project(np.ones((3,3)),[[0,1,3]],np.eye(3),np.zeros((1,1)))


if __name__=='__main__':
    unittest.main()
