"""CPU-only regression tests. No rendering, external calls or retained data."""
from collections import Counter
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

import numpy as np

from sensor import phone
from suite import plan
from validate import check_solids


class SceneTests(unittest.TestCase):
    def test_splits(self):
        plans=[plan(i) for i in range(6000)]
        self.assertEqual(plans,[plan(i) for i in range(6000)])
        self.assertEqual(len({p['seed'] for p in plans}),len(plans))
        self.assertEqual(Counter(p['split'] for p in plans),dict(train=4800,dev=600,lockbox_test=600))
        for split in ('train','dev','lockbox_test'):
            self.assertEqual(len({p['recipe'] for p in plans if p['split']==split}),6)

    def test_neutral_exposure(self):
        # Bright neutral rice used to clip before white balance, turning pink.
        field=np.full((160,120,3),4.,dtype=np.float32)
        cam=dict(K=[[108,0,60],[0,108,80],[0,0,1]],exposure_s=.02,aperture=1.71)
        rgb,mosaic,meta=phone(field,cam,np.random.default_rng(10))
        self.assertLess(meta['clipped_fraction'],.001)
        self.assertLess(np.ptp(rgb.mean((0,1))),8)
        replay,raw,_=phone(field,cam,np.random.default_rng(10))
        np.testing.assert_array_equal(rgb,replay)
        np.testing.assert_array_equal(mosaic,raw)

    def test_response(self):
        from depth_response import response
        z=np.full((256,192),116.,'f')
        unit=np.ones_like(z)
        z[:,96:]=480.
        z[42:57,13:55]=0
        def draw():
            return response(z,unit,unit,unit*0,np.random.default_rng(295))
        a,b=draw(),draw()
        valid=a['valid']
        self.assertGreater(valid.mean(),.98)
        self.assertFalse(valid[z==0].any())
        self.assertEqual(a['confidence'][z==0].max(),0)
        np.testing.assert_array_equal(a['sensor_mm'],b['sensor_mm'])
        self.assertLess(np.nanmedian(abs(a['sensor_mm']-z)),4.)
        self.assertGreater(np.nanmean(a['sensor_mm'][:,99:])-np.nanmean(a['sensor_mm'][:,:93]),350.)

    def test_integrity(self):
        # A tetrahedron of side lengths 10 mm on its three orthogonal axes.
        label={'parts':{'1':{'mesh':'t','center_mm':[0,0,0],'volume_cc':1/6}}}
        v=np.array([[0,0,0],[1,0,0],[0,1,0],[0,0,1]])*.01
        faces=np.array([[2,1,0],[0,1,3],[0,3,2],[1,2,3]])
        with TemporaryDirectory() as tmp:
            path=Path(tmp)/'solids.npz'
            def export(f,pose=np.eye(4)):
                np.savez(path,names=['t'],vertices_m=v,triangles=f,vertex_offsets=[0,4],
                         triangle_offsets=[0,len(f)],part_id=[1],local_to_world_m=[pose])
                check_solids(path,label)
            export(faces)
            for damaged in [faces[:-1],faces[[0,0,2,3]],faces[:,::-1]]:
                with self.assertRaises(ValueError):
                    export(damaged)
            with self.assertRaises(AssertionError):
                export(faces,np.diag([1,1.1,1,1]))
            label['parts']['1']['volume_cc']=1/5
            with self.assertRaises(AssertionError):
                export(faces)


if __name__=='__main__':
    unittest.main()
