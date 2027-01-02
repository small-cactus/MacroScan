"""Layer contact, suspension and wet-edge regression checks."""
import unittest
import numpy as np


class LayerTests(unittest.TestCase):
    def test_yolk_follows_white(self):
        import bpy
        from mathutils.bvhtree import BVHTree
        from geometry import Scene
        from render import setup
        from contact import Bed
        from skillet import fried
        scene=setup(311,96,1,None)
        s=Scene(311)
        bed=Bed(99.,step=.52)
        x,y=np.meshgrid(bed.coords,bed.coords)
        bed.z[:]=26.+.058*x+1.78*np.cos(y*.27+x*.17)
        summary=fried(s,bed,[0.,0.],.3)
        white=scene.objects['albumen'].data
        yolk=scene.objects['yolk'].data
        self.assertGreater(summary['yolk_cc'],5.)
        self.assertEqual(summary['albumen_cc'],s.entries[summary['albumen']]['volume_cc'])
        self.assertEqual(summary['yolk_cc'],s.entries[summary['yolk']]['volume_cc'])
        self.assertGreater(s.entries[summary['yolk']]['per_100g']['fat_g'],
                           s.entries[summary['albumen']]['per_100g']['fat_g'])
        tree=BVHTree.FromPolygons([v.co*1000 for v in white.vertices],
                                 [tuple(p.vertices) for p in white.polygons])
        for i in range(0,len(yolk.vertices)//2,19):
            point=yolk.vertices[i].co*1000
            ground=tree.ray_cast((point.x,point.y,99.),(0,0,-1))[0]
            self.assertIsNotNone(ground)
            self.assertAlmostEqual(point.z-ground.z,.005,delta=.0009)

    def test_wet_wedge(self):
        from liquid import film_on_triangles
        xy=np.asarray([(0.,0.),(2.,0.),(3.,1.),(4.,2.),(-.1,3.)])
        f=np.array([[0,1,2],[0,2,3],[0,3,4]])
        # Use triangles with unequal areas. An unweighted height sum
        # would create or lose fluid on this grid.
        z=np.array([0.,1.,2.,3.,.2])
        initial=np.array([.01,.143,.23,.416,.071])
        h,m=film_on_triangles(xy,f,z,initial,60)
        self.assertAlmostEqual(initial@m,h@m,places=11)
        self.assertGreater(h[0],initial[0])
        self.assertLess(h[3],initial[3])
        self.assertTrue(np.all(h>=0.))
        with self.assertRaises(ValueError):
            film_on_triangles(xy,f[:,::-1],z,initial,1)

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

    def test_implicit_bending(self):
        from implicit import Solid
        from layers import drape_implicit
        from contact import Bed
        from topology import self_intersections
        b=Bed(29.,step=.351)
        u,v=np.meshgrid(b.coords,b.coords)
        b.z[:]=3.+np.sin(u*.79)*.91+.84*np.cos(v*.36)+10.*(u-v>3.)
        field=Solid(((-17.,-17.,-12.),(17.,17.,12.)),1.119)
        field.add((-6.,5.,0.),(5.,-5.,0.),8.23,7.41)
        p,f=field.extract()
        bent=p.copy()
        bent[:,2]+=drape_implicit(b,field,p,(1.4,3.2),slope=1.31,bend=.63)
        def volume(vertices):
            a,b,c=vertices[f].transpose(1,0,2)
            return np.sum(a*np.cross(b,c))/6.
        self.assertGreater(np.ptp(bent[:,2]-p[:,2]),5.)
        self.assertAlmostEqual(volume(bent),volume(p),places=8)
        self.assertFalse(len(self_intersections(bent,f)))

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
