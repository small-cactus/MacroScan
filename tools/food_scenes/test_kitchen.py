"""Clearance, placement and coverage of generated counter fixtures."""
from collections import Counter
import unittest
import numpy as np


class Household(unittest.TestCase):
    def test_cable_sections(self):
        import bpy
        from hardware import cubic,sweep
        path=cubic((1.,2.,3.),(33.,19.,2.),(18.,51.,120.),(-21.,140.,133.))
        v,f=sweep(path,2.83,24)
        p=v.reshape(len(path),24,3)
        np.testing.assert_allclose(p.mean(axis=1),path,atol=1.e-10)
        np.testing.assert_allclose(np.linalg.norm(p-path[:,None,:],axis=2),2.83,atol=1.e-8)
        pairs=Counter(pair for face in f for pair in zip(face,face[1:]+face[:1]))
        self.assertTrue(all(n==1 and pairs[b,a]==1 for (a,b),n in pairs.items()))
        with self.assertRaises(ValueError): sweep(np.zeros((2,3)),3.)

    def test_staging(self):
        import bpy
        from tabletop import CONTEXTS,Footprint,layout
        from kitchen_props import arrange,BOUNDS
        counts=Counter()
        for i in range(240):
            r=np.random.default_rng(i)
            density=CONTEXTS[i%4]
            slots=layout(r,('plate','bowl','board')[i%3],density)
            wall=r.choice([453.,2190.])
            stove=r.choice([-1.,1.])*r.uniform(785.,925.)
            group=arrange(r,wall,stove,slots,density)
            if density=='clear' and wall<1000: self.assertFalse(group)
            seen=[Footprint(stove,wall-320.,305.,245.,0.),Footprint(0.,0.,185.,142.,0.),*slots.values()]
            for name,box in group.items():
                counts[name]+=1
                dx,dy=box.extent(np.eye(2))
                self.assertLess(abs(box.x)+dx,1290.)
                self.assertLess(box.y+dy,wall-23.)
                self.assertGreater(box.y-dy,wall-630.)
                self.assertFalse(any(box.overlaps(other) for other in seen))
                seen.append(box)
        self.assertEqual(set(counts),set(BOUNDS))
        self.assertGreater(min(counts.values()),40)

    def test_physical_bounds(self):
        import bpy
        from geometry import Scene
        from hardware import finish,Fixture
        import kitchen_props
        from tabletop import Footprint
        from render import setup
        for seed in (90,181,305):
            sc=setup(seed,99,1,None)
            s=Scene(seed)
            mats=finish(s.rng)
            for i,(name,xy) in enumerate(kitchen_props.BOUNDS.items()):
                box=Footprint(i*480.,101.,*xy,-.17)
                getattr(kitchen_props,name)(Fixture(s,box,name),s.rng,mats)
            bpy.context.view_layer.update()
            for obj in sc.objects:
                key=obj.name.split()[0]
                i=list(kitchen_props.BOUNDS).index(key)
                size=kitchen_props.BOUNDS[key]
                local=np.empty(len(obj.data.vertices)*3,dtype='f')
                obj.data.vertices.foreach_get('co',local)
                world=local.reshape(-1,3)@np.asarray(obj.matrix_world.to_3x3()).T+np.asarray(obj.location)
                mm=world*1000.
                xy=(mm[:,:2]-[i*480.,101.])@box.axes().T
                self.assertTrue((abs(xy).max(0)<=np.asarray(size)+.1).all(),(obj.name,abs(xy).max(0)))
                self.assertGreaterEqual(mm[:,2].min(),-.01,obj.name)
                self.assertLess(mm[:,2].max(),555.,obj.name)
                self.assertGreaterEqual(obj.pass_index,30000)
            self.assertEqual(s.entries,{})
