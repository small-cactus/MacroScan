"""Local checks, no model, keys, or camera required."""

import json
import unittest
from pathlib import Path
from unittest.mock import patch

import numpy as np

import evaluate as ev
import fit_camera


class BenchmarkTests(unittest.TestCase):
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
