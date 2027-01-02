"""Contact controls with exact clearances, silhouettes and intersections."""
import unittest
import numpy as np
from packing import sample,gate
from test_mass import box


class ColumnTests(unittest.TestCase):
    def test_intersections(self):
        base,f=box(-2,0)
        a,_=box(-.25,2)
        b,_=box(1.25,3)
        c,_=box(4.4,5.)
        data=[(0,0,base,f),(1,1,a,f),(2,1,b,f),(3,2,c,f)]
        for step in (.125,.25,.5,1.):
            rows,pairs,stats=sample(data,step)
            np.testing.assert_allclose(rows[1:,0],[9.,7.,2.4])
            np.testing.assert_allclose(rows[1:,1],[0,0,1.4],atol=1.e-10)
            np.testing.assert_allclose(rows[1:,2],[3,3,0])
            np.testing.assert_allclose(rows[1:,3],[1,0,0])
            np.testing.assert_allclose(stats,[15.4,1])
            self.assertAlmostEqual(pairs[1,1],3.)
            self.assertAlmostEqual(pairs.sum(),3.)

    def test_triple(self):
        base,f=box(-1.,0.)
        a,_=box(0.,2.)
        data=[(0,0,base,f)]+[(i,i,a,f) for i in (1,2,3)]
        rows,pairs,stats=sample(data,.25)
        np.testing.assert_allclose(stats,[8.,0.])
        self.assertAlmostEqual(pairs.sum(),24.)
        self.assertAlmostEqual(rows[1:,2].sum(),24.)
        self.assertAlmostEqual(rows[1:,1].sum(),0.)

    def test_coatings_cannot_support_their_own_core(self):
        base,f=box(-2.,0.)
        v,_=box(0.,1.)
        top,_=box(1.,1.3)
        top[:,:2]*=5.
        solids=[(0,0,base,f),(1,1,v,f),(2,2,top+[3,0,0],f)]
        def bonded():
            return sample(solids,.125,balance=True,bonded={2:1},density={1:1.,2:2.})
        rows,_,_,margin,_=bonded()
        np.testing.assert_allclose(rows[1:,0],[4.,30.])
        np.testing.assert_allclose(margin[1:],1.-180./64.,atol=.08)
        for k,i in [(1,2.),(2,2.)]:
            a,b,c,d=solids[k]
            solids[k]=a,b,c+[0.,0.,i],d
        np.testing.assert_allclose(bonded()[0][1:,1],2.)
        for bad in ({1:2,2:1},{0:1},{2:3}):
            with self.assertRaisesRegex(ValueError,'bond'): sample(solids,bonded=bad)

    def test_gate(self):
        label={'ingredients':{'7':dict(volume_cc=20.,count=4,target=True),
                              '9':dict(volume_cc=439.,count=1,target=False)}}
        ok=dict(parts=4,method='orthographic_columns_v1',step_mm=.32,exact_cc=20.,
                sampled_cc=20.,union_cc=19.98,shared_fraction=.001,
                relative_volume_error=0.,inside_vessel_fraction=.0001,gap_cc=.038)
        gate(label,ok)
        for k,v in [('parts',5),('inside_vessel_fraction',.002),('shared_fraction',.2),
                    ('gap_cc',1.),('sampled_cc',np.nan),('step_mm',1.)]:
            with self.assertRaises(ValueError): gate(label,{**ok,k:v})

    def test_single_point_contact_does_not_imply_balance(self):
        base,f=box(-2.,0.)
        top,_=box(0.,1.)
        top[:,:2]*=6.
        for dx,expected in ((4.,-3.),(0.,1.)):
            # A corner perched on another object has zero vertical gap
            # but would still tip in the absence of a second contact.
            rows,_,_,margin,area=sample([(0,0,base+[dx,0,0],f),(1,1,top,f)],.125,balance=True)
            self.assertAlmostEqual(rows[1,1],0.)
            self.assertAlmostEqual(area[1],4.)
            self.assertAlmostEqual(margin[1],expected,delta=.13)
        # A bridge is supported on two edges with open space in between.
        pedestal,_=box(-2,0)
        base*= [10.,10.,.2]
        _,_,_,margin,_=sample([(0,0,base-[0,0,2],f),(1,1,pedestal+[4,0,0],f),
                               (2,1,pedestal-[4,0,0],f),(3,2,top,f)],.125,balance=True)
        self.assertGreater(margin[3],.8)

    def test_contact_boundaries(self):
        # A nearly invisible ledge provides the second load-bearing
        # patch. A fixed raster can pass entirely between its edges.
        foot,f=box(-2.,0.)
        sheet,_=box(.1,1.)
        sheet[:,:2]*=6.
        ledge=foot*[.002,1.,1.]+[4.055,0.,0.]
        base=foot+[0.,0.,-3.]
        base[:,:2]*=12.
        for dx in (0.,2.013,8.111):
            data=[(i,i,q+[dx,0.,0.],f) for i,q in enumerate((base,foot-[4.,0.,0.],ledge,sheet))]
            for step in (.144,.21,.32):
                *_,contacts=sample(data,step,balance=True,contact_ids=[3])
                x,y,n,margin=contacts[3]
                np.testing.assert_allclose([x,y,margin],[dx,0.,1.],atol=.00001)
                self.assertEqual(n,4.)
            *_,contacts=sample(data[:2]+[data[3]],.32,balance=True,contact_ids=[3])
            self.assertAlmostEqual(contacts[3,3],-3.,places=5)

    def test_slanted_patch(self):
        # Top face slopes up to the right. A clearance of 0.8 mm
        # clips the footprint to the interval [-0.35, 1] along X.
        ramp,f=box(-3.,-.625)
        ramp[:,2]+=.5*ramp[:,0]
        sheet,_=box(0.,1.)
        data=[(0,0,ramp,f),(1,1,sheet,f)]
        *_,contacts=sample(data,.28,balance=True,contact_ids=[1])
        np.testing.assert_allclose(contacts[1],[0.,0.,4.,.35],atol=.00001)
        coat,_=box(1.,1.2)
        coat[:,0]+=.5
        *_,contacts=sample(data+[(2,2,coat,f)],.25,balance=True,contact_ids=[1],
                           bonded={2:1},density={1:1.,2:2.})
        np.testing.assert_allclose(contacts[1],[1./7.,0.,4.,.35+1./7.],atol=.00001)
        with self.assertRaises(ValueError): sample(data,.25,balance=True,contact_ids=[3])

    def test_invalid(self):
        v,f=box(2,3)
        for a in ([],[(0,0,v,f)],[(0,0,v,f),(1,2,v,[[0,1,4],[1,3,99]])],
                  [(0,0,v,f),(1,1,v,f[:-10])],[(0,0,v,f),(0,2,v,f)]):
            with self.assertRaises(ValueError): sample(a)
