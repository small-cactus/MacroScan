"""Rebuild the fixed public split. Run from a private scratch directory."""

import csv
import json
import subprocess
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from PIL import Image

ROOT = "https://storage.googleapis.com/nutrition5k_dataset/nutrition5k_dataset/"


def fetch(key, dest):
    if dest.exists() and dest.stat().st_size:
        return
    temp = dest.with_suffix(".part")
    subprocess.run(
        [
            "curl",
            "-fsS",
            "--retry",
            "2",
            "--max-time",
            "30",
            "-A",
            "Benchmark/1.0",
            ROOT + key,
            "-o",
            temp,
        ],
        check=True,
    )
    if temp.stat().st_size == 0:
        raise ValueError(f"Empty file for {key}")
    temp.replace(dest)


def photo(k):
    base = "imagery/realsense_overhead/" + k + "/"
    fetch(base + "depth_raw.png", Path("depth", k + ".png"))
    file = Path("img", k + ".png")
    fetch(base + "rgb.png", file)
    with Image.open(file) as raw:
        im = raw.convert("RGB")
        im.save(file.with_suffix(".jpg"), quality=80)
        w, h = im.size
        for i in range(4):
            x = w // 2 - int(w * 0.08) if i % 2 else 0
            y = h // 2 - int(h * 0.08) if i >= 2 else 0
            im.crop(
                (
                    x,
                    y,
                    w if x else w // 2 + int(w * 0.08),
                    h if y else h // 2 + int(h * 0.08),
                )
            ).save(Path("img", k + "-" + str(i) + ".jpg"), quality=72)


if __name__ == "__main__":
    if any(
        Path(x).exists()
        for x in ("train.json", "labels.json", "features", "img", "depth")
    ):
        raise SystemExit("Start in a new directory.")
    for folder in ["depth", "img"]:
        Path(folder).mkdir()
    split = json.loads(Path(__file__).with_name("split.json").read_text())
    records = {}
    for n in (1, 2):
        name = "dish_metadata_cafe" + str(n) + ".csv"
        fetch("metadata/" + name, Path(name))
        with open(name) as file:
            for k, cal, mass, f, c, p, *_ in csv.reader(file):
                records[k] = {
                    "k": k,
                    "cal": float(cal),
                    "mass": float(mass),
                    "p": float(p),
                    "c": float(c),
                    "f": float(f),
                }
    keys = [k for group in ["train", "dev", "hold"] for k in split[group]]
    if len(set(keys)) != len(keys):
        raise ValueError("Repeated dish")
    with ThreadPoolExecutor(max_workers=5) as pool:
        list(pool.map(photo, keys))
    for filename, groups in [
        ("train.json", ["train"]),
        ("labels.json", ["dev", "hold"]),
    ]:
        Path(filename).write_text(
            json.dumps([dict(records[k], group=g) for g in groups for k in split[g]])
        )
