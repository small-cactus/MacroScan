"""Local checks, no model, keys, or camera required."""

import json
import unittest
from pathlib import Path
from unittest.mock import patch

import numpy as np

import evaluate as ev
import fit_camera
from depth_units import camera_samples, units_per_mm


class BenchmarkTests(unittest.TestCase):
    def test_fixed_rig_units(self):
        mm = np.full((480, 640), 410, dtype=np.uint16)
        mm[:, :100] = 0
        mm[180:300, 260:380] = 345
        expected = mm[4::8, 4::8].astype(np.float32)
        for frame in (mm, mm * 10):
            actual = camera_samples(frame)
            self.assertEqual(actual.dtype, np.float32)
            np.testing.assert_array_equal(actual, expected)
        # Submillimetre precision on standard frames must survive sampling.
        self.assertAlmostEqual(camera_samples(mm * 10 + 2)[0, 40], 410.2, places=4)
        for invalid in [None, mm.T, mm.astype(np.uint8)]:
            with self.assertRaises(ValueError):
                camera_samples(invalid)

    def test_missing_or_mixed_rig_depth_keeps_published_units(self):
        frame = np.zeros((480, 640), dtype=np.uint16)
        self.assertEqual(units_per_mm(frame), 10)
        frame[:50] = 405
        self.assertEqual(units_per_mm(frame), 10)
        frame[:330] = 405
        frame[330:] = 4100
        self.assertEqual(units_per_mm(frame), 10)
        frame[:] = 120
        self.assertEqual(units_per_mm(frame), 10)

    def test_camera_calibration(self):
        train = fit_camera.calibration()
        self.assertEqual(len(train), 1366)
        self.assertEqual(len(set(train)), len(train))
        asset = (Path(__file__).resolve().parents[2] / "MacroScan" / "Images.xcassets"
                 / "CameraMass.dataset" / "CameraMass.bin").read_bytes()
        self.assertEqual(asset[:4], b"MSK1")
        self.assertEqual(int.from_bytes(asset[4:8], "little"), len(train))
        self.assertEqual(len(asset), 12 + 820 * 8 + 824 * len(train))
        with self.assertRaises(ValueError):
            fit_camera.encode([[0] * 819], [100])

    def test_independent_dishes(self):
        split = json.loads(Path(__file__).with_name("split.json").read_text())
        self.assertEqual(
            {g: len(a) for g, a in split.items()},
            {"train": 549, "dev": 60, "hold": 156},
        )
        keys = [k for group in split.values() for k in group]
        for k in keys:
            self.assertRegex(k, r"^dish_[0-9]{10}$")
        self.assertGreaterEqual(np.min(np.diff(sorted(int(k[5:]) for k in keys))), 120)

    def test_no_evaluation_label_or_feature_leakage(self):
        rng = np.random.default_rng(591)
        tr = [dict.fromkeys(ev.metrics, i + 2) | {"k": str(i)} for i in range(15)]
        feat = {
            key: rng.normal(size=(17, 12))
            for key in ("vision", "rgb", "mono", "sensor")
        }
        with patch.object(ev, "features", return_value=feat):
            x = ev.run(tr, [{"k": "a"}, {"k": "b"}])
            for a in feat.values():
                a[-1, :] = 1000
            y = ev.run(tr, [{"k": "a", "mass": 10000}, {"k": "b"}])
            for key in x:
                self.assertTrue(np.isfinite(x[key]).all())
                np.testing.assert_allclose(x[key][0], y[key][0])
            with self.assertRaises(ValueError):
                ev.run(tr, [{"k": "5"}])


if __name__ == "__main__":
    unittest.main()
