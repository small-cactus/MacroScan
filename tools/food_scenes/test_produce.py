"""Geometry and field invariants for loose salad toppings."""
import unittest
import numpy as np


class Produce(unittest.TestCase):
    def test_catalog(self):
        import bpy
        from produce import PRODUCE,make,material
        from topology import self_intersections
        from validate import TABLE
        for kind,(name,fdc,density) in PRODUCE.items():
            self.assertTrue(TABLE[fdc][1]>0)
            self.assertIsNotNone(material(kind))
            for seed in range(5):
                r=np.random.default_rng([seed,3491])
                (v,f,com),fields=make(r,kind)
                # Every directed edge has one reverse and no duplicates.
                d=f[:,[[0,1],[1,2],[2,0]]].reshape(-1,2)
                codes=d@[len(v),1]
                self.assertEqual(len(np.unique(codes)),len(codes))
                np.testing.assert_array_equal(np.sort(codes),np.sort(d@[1,len(v)]))
                self.assertEqual(len(self_intersections(v,f)),0)
                expected=0 if kind=='olive' else 2
                self.assertEqual(len(v)-len(d)//2+len(f),expected)
                a,b,c=v[f].transpose(1,0,2)
                grams=np.einsum('ij,ij->',a,np.cross(b,c))*density/6000.
                self.assertTrue(.02<grams<16.)
                self.assertTrue(((com>v.min(0)) & (com<v.max(0))).all())
                for x in fields.values():
                    self.assertEqual(x.shape,(len(v),))
                    self.assertTrue(((x>=0.) & (x<=1.00001)).all())
                if kind=='olive':
                    self.assertGreater(np.min(np.linalg.norm(v[:,:2],axis=1)),1.)
                if kind in ('cucumber','tomato'):
                    self.assertGreater(fields['pip'].max(),.7)
                    self.assertLess(np.max(fields['pip'][fields['pericarp']>.6]),.01)
                if kind=='onion':
                    self.assertGreater(np.ptp(fields['purple']),.93)

    def test_same_cut(self):
        import bpy
        from produce import make,PRODUCE
        for kind in PRODUCE:
            def draw(): return make(np.random.default_rng(21615),kind)
            a,x=draw()
            b,y=draw()
            for p,q in zip(a,b): np.testing.assert_array_equal(p,q)
            for k in x: np.testing.assert_array_equal(x[k],y[k])
