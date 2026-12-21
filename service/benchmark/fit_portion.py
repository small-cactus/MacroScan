"""Regenerate the phone coefficients locally after the benchmark fixture and Vision steps."""

import json
import subprocess
import tempfile
from pathlib import Path

import cv2
import numpy as np
from sklearn.linear_model import Ridge
from sklearn.model_selection import KFold

from depth_units import camera_samples


# Use the actual phone geometry implementation. The camera rig has an
# effective focal length of about 465 px at 640x480 (Nutrition5k, section 4.4).
def geometry(rows):
    source = Path(__file__).resolve().parents[2] / "MacroScan/Services"
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        main = work / "main.swift"
        main.write_text("""
import Foundation
while let key = readLine() {
    let data = try Data(contentsOf: URL(fileURLWithPath: key))
    let z = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    if let features = PortionMeter(distances: z, horizontalSpan: 640/465).features() {
        print(key, features.map { String($0) }.joined(separator:" "))
    }
}
""")
        subprocess.run(
            [
                "swiftc",
                "-O",
                main,
                source / "PortionMeter.swift",
                source / "MealMass.swift",
                "-o",
                work / "sample",
            ],
            check=True,
        )
        for r in rows:
            k = r["k"]
            if not (k.startswith("dish_") and k[5:].isdigit()):
                raise ValueError("Invalid public fixture ID")
            depth = cv2.imread(f"depth/{k}.png", cv2.IMREAD_UNCHANGED)
            if depth is None or depth.shape != (480, 640) or depth.dtype != np.uint16:
                raise ValueError(k)
            camera_samples(depth).tofile(work / k)
        output = subprocess.run(
            [work / "sample"],
            cwd=work,
            text=True,
            check=True,
            capture_output=True,
            input="".join(r["k"] + "\n" for r in rows),
        ).stdout
        return {
            key: np.array(data, dtype=float)
            for key, *data in map(str.split, output.splitlines())
        }


def coefficients(x, target, weight, alpha):
    mean = x.mean(0)
    scale = np.maximum(x.std(0), 0.00001)
    scale[:52] *= np.sqrt(52 / 768) / weight
    model = Ridge(alpha=alpha).fit((x - mean) / scale, np.sqrt(target))
    w = model.coef_ / scale
    return w, model.intercept_ - mean @ w


def render(field, values):
    lines = [f"    static let {field}: [Float] = ["]
    for start in range(0, len(values), 8):
        lines.append("        " + ", ".join(map(str, values[start : start + 8])) + ",")
    return "\n".join([*lines, "    ]"])


if __name__ == "__main__":
    rows = json.loads(Path("train.json").read_text())
    expected = json.loads(Path(__file__).with_name("split.json").read_text())["train"]
    if [r["k"] for r in rows] != expected:
        raise ValueError("Use the fixed training split")
    geom = geometry(rows)
    vision = {k: np.fromfile(f"features/{k}.vision", "<f4") for k in expected}
    reference = np.stack(list(vision.values())).mean(0)
    reference /= np.linalg.norm(reference)
    training = [r for r in rows if r["k"] in geom]
    x = np.stack([np.r_[geom[r["k"]], vision[r["k"]]] for r in training])
    y = np.array([r["mass"] for r in training])
    if x.shape[1] != 820 or not np.isfinite(x).all():
        raise ValueError("Invalid training features")
    trials = []
    for alpha in [60, 200, 600, 1500, 4000]:
        for weight in [0.5, 1, 2, 4]:
            out = np.zeros(len(y))
            for train, test in KFold(5, shuffle=True, random_state=216).split(x):
                w, b = coefficients(x[train], y[train], weight, alpha)
                out[test] = (x[test] @ w + b) ** 2
            trials.append((np.mean(abs(out - y)), weight, alpha))
    error, weight, alpha = min(trials)
    w, b = coefficients(x, y, weight, alpha)
    print(
        len(y),
        "training rows, cross-validation MAE (g)",
        error,
        "weight",
        weight,
        "alpha",
        alpha,
    )
    dest = Path("MealMass.swift")
    with dest.open("x") as output:
        output.write("""// Derived from Nutrition5k (Thames et al., Google Research, CVPR 2021), CC BY 4.0.
// https://github.com/google-research-datasets/Nutrition5k
// Generated regression parameters. See service/benchmark for the split and fit.
enum MealMass {
""")
        output.write(render("coefficients", np.r_[b, w].astype("float32")) + "\n\n")
        output.write(render("reference", reference) + "\n}\n")
