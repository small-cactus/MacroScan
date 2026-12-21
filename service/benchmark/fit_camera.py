"""Build the quantized camera kernel on public training plates only."""

import csv
import json
import re
import struct
import sys
from pathlib import Path

import cv2
import numpy as np
from scipy.linalg import solve

from depth_units import camera_samples
from fit_portion import geometry
from fixtures import fetch, photo

HERE = Path(__file__).parent


def calibration():
    groups = json.loads((HERE / "calibration.json").read_text())
    split = json.loads((HERE / "split.json").read_text())
    train = groups["train"]
    reserved = split["dev"] + split["hold"] + groups["confirm"]
    if not all(re.fullmatch(r"dish_[0-9]{10}", k) for k in train + reserved):
        raise ValueError("Invalid public plate ID")
    if len(set(train)) != len(train) or len(set(reserved)) != len(reserved):
        raise ValueError("Duplicate plate")
    timestamps = np.array([int(k[5:]) for k in reserved])
    if any(np.min(abs(timestamps - int(k[5:]))) < 120 for k in train):
        raise ValueError("Evaluation plates must be separated from training")
    return train


def encode(features, grams):
    # Separate depth and Vision kernels so 768 image channels do not
    # overwhelm 52 geometry channels. Fit using the shipped precision.
    x = np.asarray(features, dtype=np.float64)
    n = len(grams)
    if x.shape != (n, 820) or not np.isfinite(x).all():
        raise ValueError("Invalid features")
    mean = x.mean(axis=0).astype("<f4")
    scale = (31 / x.std(axis=0).clip(min=0.001)).astype("<f4")
    codes = np.rint((x.astype("<f4") - mean) * scale).clip(-124, 124).astype("i1")

    def similarity(channels):
        normalized = channels.astype(np.float64) / 31
        dots = normalized @ normalized.T
        norms = dots.diagonal()
        return np.exp((dots - (norms[None, :] + norms[:, None]) / 2) / channels.shape[1])

    depth = similarity(codes[:, :52])
    image = similarity(codes[:, 52:])
    kernel = depth + image + depth * image
    y = np.sqrt(grams)
    weights = solve(kernel + 0.03 * np.eye(n), y - y.mean(), assume_a="pos")
    # Header, normalization, fitted weights, then signed byte centers.
    return b"".join([
        struct.pack("<4sIf", b"MSK1", n, y.mean()),
        mean.tobytes(), scale.tobytes(), weights.astype("<f4").tobytes(), codes.tobytes(),
    ])


if __name__ == "__main__":
    keys = calibration()
    confirm = json.loads((HERE / "calibration.json").read_text())["confirm"]
    if sys.argv[1:] == ["--fetch"]:
        for folder in ["img", "depth"]:
            Path(folder).mkdir(exist_ok=True)
        for n in (1, 2):
            name = f"dish_metadata_cafe{n}.csv"
            fetch("metadata/" + name, Path(name))
        for k in keys + confirm:
            photo(k)
            print(k, flush=True)
        sys.exit(0)
    if sys.argv[1:] == ["--samples"]:
        for k in confirm:
            z = cv2.imread(f"depth/{k}.png", cv2.IMREAD_UNCHANGED)
            if z is None or z.shape != (480, 640) or z.dtype != np.uint16:
                raise ValueError(k)
            camera_samples(z).tofile(f"features/{k}.raw")
            print(k)
        sys.exit(0)
    if sys.argv[1:]:
        raise SystemExit("Expected --fetch, --samples or no option")
    masses = {}
    for n in (1, 2):
        with open(f"dish_metadata_cafe{n}.csv") as file:
            for row in csv.reader(file):
                masses[row[0]] = float(row[2])
    geo = geometry([{"k": k} for k in keys])
    rows = [np.r_[geo[k], np.fromfile(f"features/{k}.vision", "<f4")] for k in keys]
    with open("CameraMass.bin", "xb") as file:
        file.write(encode(rows, [masses[k] for k in keys]))
