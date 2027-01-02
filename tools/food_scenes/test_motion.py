"""Sequence motion, exposure timing and correlated depth residuals."""
import unittest
import numpy as np
from motion import sequence_camera
from depth_response import temporal


class Motion(unittest.TestCase):
    def test_sample_time(self):
        for seed in range(40):
            def sample(fps,index):
                return sequence_camera(seed,fps,index,'plate',207.,'evening')
            for fps in [1,10,30,60]:
                previous=-1.
                for i in [0,1,2,4]:
                    cam,poses=sample(fps,i)
                    seq=cam['sequence']
                    self.assertLess(previous,seq['first_open_s'])
                    self.assertLess(seq['last_close_s'],(i+.5)/fps)
                    previous=seq['last_close_s']
                    self.assertTrue(27.<np.rad2deg(cam['angle'])<73.)
                    self.assertGreater(cam['exposure_s'],0.)
                    self.assertAlmostEqual(seq['timestamp_s'],i/fps)
                    self.assertAlmostEqual(cam['distance_m'],np.linalg.norm(
                        np.array(poses[1]['position_m'])-np.r_[cam['aim_xy_m'],0.]),delta=.001)
            # The same time, reached by sampling two different frame rates.
            a,p=sample(30,11)
            b,q=sample(60,22)
            self.assertEqual(p,q)
            self.assertEqual(a['focus_m'],b['focus_m'])
            self.assertEqual(sample(30,11),(a,p))

    def test_pose_keys(self):
        for i in range(1,20):
            def point(t):
                return sequence_camera(12,24,t,'bowl',196.,'window')[1]
            for a,b in zip(point(i)[1:],point(i+1)[:2]):
                for key in a: np.testing.assert_allclose(a[key],b[key],atol=1.e-10)

    def test_depth_knots(self):
        def field(t): return temporal(321,t,1,(192,256),3.1)
        a=field(.48)
        np.testing.assert_array_equal(a,field(.48))
        self.assertGreater(np.corrcoef(a.ravel(),field(.51).ravel())[0,1],.9)
        self.assertLess(abs(np.corrcoef(a.ravel(),field(2.).ravel())[0,1]),.036)
        self.assertAlmostEqual(a.std(),1.,delta=.03)
