"""Analytic volume checks independent of Blender and of the meal generator."""
import unittest
import numpy as np

import json
from pathlib import Path
from tempfile import TemporaryDirectory

from mass import dense_mass, project, project_window
from validate import check_mass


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

    def test_windows_match_full_sensor(self):
        K=np.array([[31.,0,24.5],[0,24.,18.2],[0,0,1.]])
        for x,y,z in [(0,0,0),(18,0,21),(-50,0,7),(4,4,-1),(5,6,-4),
                      (3,-1,25),(5,0,2000),(1,1,1),(2,-4,6)]:
            v,f=box(-1,1)
            a=np.radians(37)
            v=v@[[np.cos(a),np.sin(a),0],[-np.sin(a),np.cos(a),0],[0,0,1]]+[x,y,z]
            whole=np.zeros((37,51))
            project(v,f,K,whole)
            left,top,out=project_window(v,f,K,*whole.shape)
            assembled=np.zeros_like(whole)
            assembled[top:top+len(out),left:left+out.shape[1]]=out
            np.testing.assert_allclose(assembled,whole,atol=1.e-10)

    def test_hidden_cropped_and_missing_instances(self):
        v,f=box(-1,1)
        with TemporaryDirectory() as path:
            root=Path(path)
            poses=np.tile(np.eye(4),(4,1,1))
            poses[:,:3,3]=np.array([[0,0,6],[0,0,12],[20,0,20],[41,0,10]])*.001
            label=dict(camera=dict(width=32,height=32,K=[[16,0,16],[0,16,16],[0,0,1]],
                    cv_camera_to_world_m=np.eye(4).tolist()),
                       ingredients={'1':dict(density_g_cc=1.,nutrition={'grams':.024}),
                                    '2':dict(density_g_cc=.5,nutrition={'grams':.004})},
                       parts={str(i):dict(mesh='cube',ingredient=1+(i==2),volume_cc=.008)
                              for i in range(1,5)})
            (root/'scene.json').write_text(json.dumps(label))
            # Also exercise nonsequential archive ordering.
            shuffled=np.array([2,0,3,1])
            np.savez(root/'solids.npz',vertices_m=v*.001,triangles=f,names=['cube'],
                vertex_offsets=[0,len(v)],triangle_offsets=[0,len(f)],part_id=shuffled+1,
                local_to_world_m=poses[shuffled])
            visible=np.zeros((32,32),'u2')
            visible[13:19,13:19]=1
            visible[15:17,-1:]=3
            ing=np.minimum(1,visible)
            np.savez(root/'ground_truth.npz',ingredient_id=ing,object_id=visible)
            label['mass']=dense_mass(root)
            check_mass(root,label,ing,visible)
            with np.load(root/'mass.npz') as data:
                np.testing.assert_allclose(data['part_in_frame_g'],[.008,.004,.004,0],atol=1e-9)
                np.testing.assert_allclose(data['part_outside_g'],[0,0,.004,.008],atol=1e-9)
                np.testing.assert_array_equal(data['part_visible_pixels'],[36,0,2,0])
                self.assertAlmostEqual(data['behind_other_food_center_g'][1],.004)
                broken=dict(data)
            broken['part_pixels'][1]=broken['part_pixels'][0]
            np.savez(root/'mass.npz',**broken)
            with self.assertRaisesRegex(ValueError,'duplicated'):
                check_mass(root,label,ing,visible)

    def test_bad_faces(self):
        with self.assertRaises(ValueError):
            project(np.ones((3,3)),[[0,1,3]],np.eye(3),np.zeros((1,1)))


if __name__=='__main__':
    unittest.main()
