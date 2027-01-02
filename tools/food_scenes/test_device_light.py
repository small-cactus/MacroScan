"""Shared row intervals, deterministic flash and ambient/LED separation."""
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
import numpy as np
from device_light import configure
from motion import sequence_camera
from sensor import radiance
from validate import check_device


class Illumination(unittest.TestCase):
    def test_device_timing(self):
        with TemporaryDirectory() as folder:
            root=Path(folder)
            (root/'flash.exr').touch()
            for seed in range(36):
                for fps in [1,24,30,60]:
                    cam,_=sequence_camera(seed,fps,2,'bowl',207.,'evening')
                    rig=configure(cam,seed,2,'evening','flash')
                    label=dict(camera=cam,isp=dict(registered_exposures=1))
                    check_device(root,label)
                    seq=cam['sequence']
                    self.assertLess(seq['last_close_s']-seq['first_open_s'],1/fps)
                    center=(np.arange(4032)+.5)/4032-.5
                    self.assertTrue(np.all(np.abs(center*cam['readout_s'])+rig['pulse_s']/2<cam['exposure_s']/2))
                    rig['pulse_s']+=.004
                    with self.assertRaisesRegex(ValueError,'row banding'):
                        check_device(root,label)
            (root/'flash.exr').unlink()
            with self.assertRaisesRegex(ValueError,'missing'): check_device(root,label)

    def test_sequence(self):
        values=set()
        for seed in range(200):
            for i in [0,16]:
                camera,_=sequence_camera(seed,25,i,'bowl',200.,'evening')
                rig=configure(camera,seed,i,'evening','auto')
                if i==0: first=rig
                else: self.assertEqual(first,rig)
                values.add(rig['mode'])
        self.assertEqual(values,{'off','torch'})

    def test_summed_energy(self):
        with patch('sensor.OpenEXR.File'),patch('sensor.channel') as read:
            read.side_effect=[np.full((2,2,3),.5),np.full((2,2,3),5.)]
            measured=radiance(Path('.'),dict(rig=dict(mode='flash',duty=.35)))
            np.testing.assert_allclose(measured,2.25)
            self.assertEqual(read.call_count,2)
            read.side_effect=[np.full((2,2,3),.5)]
            np.testing.assert_allclose(radiance(Path('.'),dict(rig=dict(mode='torch',duty=1.))),.5)
            self.assertEqual(read.call_count,3)
