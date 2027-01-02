"""Layer contact, suspension and wet-edge regression checks."""
import unittest
import numpy as np


class LayerTests(unittest.TestCase):
    def test_drape_over_step(self):
        from contact import Bed,footprint
        from layers import drape, lower
        from shapes import disk
        bed=Bed(51,step=.375)
        bed.z.fill(5.)
        bed.z[:,bed.coords<=-6.]=22.
        z0=bed.z.copy()
        q,t,e,f=disk(212,53,6,paired_faces=True)
        x=q*np.cos(t)*28
        y=q*np.sin(t)*17
        soft=drape(bed,x,y,slope=.97,bend=1.8)
        firm=drape(bed,x,y,slope=.293,bend=1.8)
        self.assertGreater(firm[x>22].mean(),soft[x>22].mean()+5.)
        self.assertGreaterEqual(float(np.min(firm[x<=-6.])),22.)
        bent=np.column_stack((x,y,soft+6.+1.-np.cos(e)))
        landed=lower(bed,bent,f)
        # A coarse triangle can slightly bridge the interpolated envelope.
        # Check contact on the actual mesh with independent BVH raycasts.
        stamp=footprint((landed,f),(0.,0.,0.),bed.step)
        gap=stamp.bottom-bed.z[stamp.y+bed.mid,stamp.x+bed.mid]
        self.assertAlmostEqual(gap.min(),.032,places=5)
        self.assertTrue(5.9<(bent-landed)[0,2]<6.2)
        np.testing.assert_allclose(np.ptp(bent-landed,axis=0),0.,atol=1.e-9)
        np.testing.assert_array_equal(bed.z,z0)
        with self.assertRaises(ValueError):
            drape(bed,x+86.,y)
        with self.assertRaises(ValueError):
            lower(bed,bent,[(0,1,231095)])
        bed.z[bed.mid,bed.mid]=-np.inf
        with self.assertRaises(ValueError):
            drape(bed,x,y)

    def test_edge_pour(self):
        from liquid import drain_edges
        h=np.zeros((101,101),'f')
        h[50,50]=20.
        support=np.zeros_like(h)
        support[:,:50]=32.
        wet=drain_edges(support,h,1.)
        self.assertTrue(np.isfinite(wet).all())
        self.assertAlmostEqual(float(h.sum()),float(wet.sum()),places=4)
        self.assertEqual(wet[:,:51].max(),0.)
        self.assertGreaterEqual(wet.min(),0.)
        self.assertLess(wet.max(),2.)
        with self.assertRaises(ValueError):
            drain_edges(support+200.,h,1.)


if __name__=='__main__':
    unittest.main()
