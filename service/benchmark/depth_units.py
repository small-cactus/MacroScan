"""Millimetres for the fixed Nutrition5k capture rig, never for phone captures."""

import numpy as np


def units_per_mm(frame):
    if frame is None or frame.shape != (480, 640) or frame.dtype != np.uint16:
        raise ValueError("Expected a 640 x 480 16-bit Nutrition5k depth image")
    # The publisher specifies 10,000 units/m. Some frames encode the same
    # roughly 40 cm table in millimetres. Require broad support at that range
    # before overriding the default. Ignore holes and isolated near returns.
    sample = frame[4::8, 4::8]
    near = np.count_nonzero((sample >= 250) & (sample <= 500))
    if near >= 0.5 * sample.size and near >= 0.9 * np.count_nonzero(sample):
        return 1
    return 10


def camera_samples(frame):
    scale = units_per_mm(frame)
    return frame[4::8, 4::8].astype("float32") / scale
