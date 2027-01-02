"""Unit tests of cuts, crust partitioning and excluded servings."""
import unittest
import numpy as np
from pizza import sector
from liquid import contour
from validate import check_slices
from rice import volume_mm3


class PizzaTests(unittest.TestCase):
    def test_whole_pie_volume_and_crust_partition(self):
        radius=102.
        n=107
        cut=85
        radius0=radius*cut/n
        height=6.
        total=0.
        rim=0.
        for a in range(7):
            lo,hi=np.arange(a,a+2)*np.pi*2/7
            q,t,f=sector(lo,hi,n)
            xy=np.column_stack((np.cos(t),np.sin(t)))*q[:,None]*radius
            nodes=np.column_stack((xy,np.zeros(len(q)),np.full(len(q),height)))
            outer_start=cut*(cut+1)//2
            core_end=(cut+1)*(cut+2)//2
            v=volume_mm3(contour(nodes,f,.001))
            inner=volume_mm3(contour(nodes[:core_end],f[:cut*cut],.001))
            outer=volume_mm3(contour(nodes[outer_start:],f[cut*cut:]-outer_start,.001))
            self.assertAlmostEqual(v,inner+outer,places=8)
            total+=v
            rim+=outer
        self.assertAlmostEqual(total/(np.pi*radius**2*height),1.,delta=.0001)
        self.assertAlmostEqual(rim/(np.pi*(radius**2-radius0**2)*height),1.,delta=.0001)

    def test_slice_inventory(self):
        label=dict(ingredients={'1':dict(target=True,density_g_cc=.5),'2':dict(target=False,density_g_cc=1.)},
            parts={'1':dict(ingredient=1,mesh='baked dough',volume_cc=100),
                   '2':dict(ingredient=1,mesh='outer crust',volume_cc=12),
                   '3':dict(ingredient=2,mesh='orange',volume_cc=90)},
            solver=dict(whole_count=8,served_count=1,slices=[
                dict(id=1,rim=2,pieces=[1,2],grams=56.,rim_g=6.,angle_rad=.75)]))
        check_slices(label)
        unit=label['solver']['slices'][0]
        for bad in [[1,2,1],[2],[1,2,3],[1]]:
            unit['pieces']=bad
            with self.assertRaises((ValueError,AssertionError)): check_slices(label)
