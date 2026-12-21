"""Offline features. No labels, meal names or nutritional values are inputs."""

import json
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import cv2
import numpy as np

from depth_units import units_per_mm


def summary(x):
    return [np.mean(x), np.std(x), *np.percentile(x, [5, 20, 50, 80, 95])]


def extract(k):
    dest = Path("features", k + ".npz")
    if dest.exists():
        return
    photo = cv2.imread("img/" + k + ".jpg")
    measured = cv2.imread("depth/" + k + ".png", cv2.IMREAD_UNCHANGED)
    if (
        photo is None
        or measured is None
        or measured.dtype != np.uint16
        or measured.shape != photo.shape[:2]
    ):
        raise ValueError(f"Bad RGB or depth data for {k}")
    relative = (
        np.fromfile("features/" + k + ".depth", dtype="<f2")
        .reshape(392, 518)
        .astype(np.float32)
    )
    vision = np.fromfile("features/" + k + ".vision", dtype="<f4")
    assert vision.shape == (768,) and np.isfinite(vision).all()

    def shrink(x):
        return cv2.resize(x, (160, 120), interpolation=cv2.INTER_AREA)

    hsv = cv2.cvtColor(shrink(photo), cv2.COLOR_BGR2HSV).astype(float) / 255
    # Take median before reducing resolution to avoid mixing invalid zero depths.
    z = (
        cv2.resize(
            cv2.medianBlur(measured, 5), (160, 120), interpolation=cv2.INTER_NEAREST
        ).astype(float)
        / units_per_mm(measured)
    )
    rel = shrink(relative)
    y, x = np.mgrid[-60:60, -80:80]
    rad = np.hypot(x, y)
    valid = (z >= 150) & (z <= 500)
    sat = hsv[:, :, 1]
    val = hsv[:, :, 2]
    edges = np.abs(cv2.Laplacian(val, cv2.CV_64F))
    rgb = []
    mono = []
    sensor = []
    for roi in [
        rad < 25,
        rad < 48,
        (rad >= 25) & (rad < 48),
        (rad >= 48) & (rad < 60),
        rad >= 60,
    ]:
        colored = (sat > 0.22) & (val > 0.18)
        rgb += summary(sat[roi]) + summary(val[roi]) + summary(edges[roi])
        rgb += [np.mean(colored[roi]), np.mean(edges[roi] > 0.13)]
        mono += summary(rel[roi]) + [
            np.mean(rel[roi] > t) for t in (0.45, 0.60, 0.75, 0.9)
        ]
        sel = z[roi & valid]
        sensor += [np.mean(valid[roi])]
        sensor += summary(sel if len(sel) else [0])
        sensor += [np.mean((valid & (z < t))[roi]) for t in range(270, 410, 10)]
    for a in [rgb, mono, sensor]:
        assert np.isfinite(a).all()
    np.savez(dest, vision=vision, rgb=rgb, mono=mono, sensor=sensor)


if __name__ == "__main__":
    ids = [
        x["k"]
        for f in ["train.json", "labels.json"]
        for x in json.loads(Path(f).read_text())
    ]
    with ThreadPoolExecutor(max_workers=5) as pool:
        list(pool.map(extract, ids))
