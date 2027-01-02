"""Leaf, fluid and gravity must agree before any image exists."""
import copy
from tempfile import TemporaryDirectory
from pathlib import Path
import unittest
import json
import numpy as np
import bpy

from contact import Bed
from geometry import Scene,save_solids
from greens import material_sheet,sheet_faces,toss
from salad_coat import coat,rest,volume_mm3,Tossed
from topology import self_intersections
from validate import check_solids


class SaladFilm(unittest.TestCase):
    def test_measured_doses(self):
        r=np.random.default_rng(2457)
        for green in ['green','cos','red','spinach','rocket']:
            x,y,z,h,*_=material_sheet(green,r,54.)
            v=np.column_stack([np.tile(x.ravel(),2),np.tile(y.ravel(),2),
                               np.r_[z.ravel(),(z+h).ravel()]])
            f=sheet_faces(*x.shape)
            p,g,amount=coat(r,v,f,.17)
            self.assertTrue(0.<amount<900.)
            self.assertAlmostEqual(volume_mm3(p,g),amount,places=8)
            self.assertEqual(len(self_intersections(p,g)),0)
            b=Bed(83.,.39)
            b.z.fill(5.)
            u,q=rest(b,(v,f),(p,g),(.942,1.04))
            self.assertAlmostEqual(volume_mm3(q,g),amount,places=8)
            self.assertAlmostEqual(volume_mm3(u,np.array(f)),volume_mm3(v,np.array(f)),places=8)
            self.assertTrue((q[len(q)//2:,2]>q[:len(q)//2,2]).all())
            with self.assertRaises(ValueError): coat(r,v,f,-.13)

    def test_roasted_slices(self):
        from garden import poultry_batch
        for i in range(4):
            total=0.
            batch=list(poultry_batch(np.random.default_rng(i)))
            for (v,f,c),fields in batch:
                self.assertFalse(len(self_intersections(v,f)))
                self.assertTrue(all(len(x)==len(v) for x in fields.values()))
                self.assertGreater(np.ptp(fields['rind']),.97)
                total+=volume_mm3(v,f)
            self.assertTrue(40000<total<193000)

    def test_front_surface(self):
        from render import setup
        from shaders import material_passes
        from salad_coat import dressing_material
        scene=setup(369,96,2,None)
        mat=dressing_material('caesar')
        output=mat.node_tree.nodes.get('Material Output')
        def closure(): return output.inputs['Surface'].links[0].from_node.type
        self.assertEqual(closure(),'MIX_SHADER')
        material_passes(scene.view_layers[0])
        self.assertEqual(closure(),'BSDF_PRINCIPLED')

    def test_bond(self):
        from render import setup
        from room import kitchen,vessel
        from shapes import dish_bed
        setup(6739,96,2,None)
        scene=Scene(6739)
        kitchen(scene,scene.seed,None,None)
        bed=dish_bed('bowl',vessel(scene,'bowl','salad'),.352)
        mix=Tossed(scene,'caesar')
        for _ in range(2):
            toss(scene,bed,(0.,0.),0.,count=5,kinds=('cos',),dressing=mix)
        self.assertEqual(len(scene.entries),2)
        self.assertEqual(scene.entries[mix.leaves['cos']]['count'],10)
        with TemporaryDirectory() as tmp:
            path=Path(tmp)
            save_solids(scene,path)
            label=json.loads(json.dumps(dict(scene.labels(),recipe='salad',solver=dict(dressing=mix.describe()))))
            check_solids(path/'solids.npz',label)
            def corrupt(key,value):
                bad=copy.deepcopy(label)
                bad['solver']['dressing']['patches'][0][key]=value
                with self.assertRaises((AssertionError,ValueError)):
                    check_solids(path/'solids.npz',bad)
            corrupt('dose_cc',.0)
            corrupt('leaf',mix.records[1]['leaf'])
