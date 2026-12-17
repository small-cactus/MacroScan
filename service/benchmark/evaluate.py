"""Select regularization only on train via out-of-fold MAE. Keep test locked."""

import json
import sys
from pathlib import Path

import numpy as np
from scipy.linalg import solve
from sklearn.metrics.pairwise import euclidean_distances
from sklearn.model_selection import KFold

metrics = ["mass", "cal", "p", "c", "f"]


def read(rows):
    return np.array([[x[m] for m in metrics] for x in rows])


def features(rows):
    data = {}
    for r in rows:
        with np.load("features/" + r["k"] + ".npz") as vals:
            for k, v in vals.items():
                data.setdefault(k, []).append(v)
    return {k: np.stack(v) for k, v in data.items()}


def kernel(a, n):
    sd = np.maximum(np.std(a[:n], axis=0), 1e-5)
    z = np.clip((a - a[:n].mean(0)) / sd, -4, 4)
    lin = z @ z.T / z.shape[1]
    d = euclidean_distances(z, squared=True) / z.shape[1]
    return lin + np.exp(-0.6 * d)


def predict(k, y, idx, out, alpha):
    mat = k[np.ix_(idx, idx)]
    # square root reduces domination by extremely large meals
    t = np.sqrt(y[idx])
    offset = np.mean(t, axis=0)
    weights = solve(mat + alpha * np.eye(len(idx)), t - offset, assume_a="pos")
    return np.maximum(0, k[np.ix_(out, idx)] @ weights + offset) ** 2


def run(tr, ev):
    """Only training rows need target values. Return predictions in input order."""
    if len({r["k"] for r in tr + ev}) != len(tr) + len(ev):
        raise ValueError("Repeated training or evaluation id")
    n = len(tr)
    target = read(tr)
    arrays = features(tr + ev)
    kernels = {k: kernel(v, n) for k, v in arrays.items()}
    feature_sets = {
        "color": {"rgb": 1},
        "vision": {"vision": 1},
        "mono": {"mono": 1},
        "sensor": {"sensor": 1},
        "rgb": {"vision": 1, "rgb": 0.5},
        "rgb+mono": {"vision": 1, "rgb": 0.5, "mono": 0.5},
        "rgb+sensor": {"vision": 1, "rgb": 0.5, "sensor": 0.5},
        "all": {"vision": 1, "rgb": 0.5, "mono": 0.5, "sensor": 0.5},
    }
    scores = {}
    for name, weights in feature_sets.items():
        kernel_sum = sum(kernels[k] * v for k, v in weights.items()) / sum(
            weights.values()
        )
        alphas = [0.03, 0.1, 0.3, 1.0, 3.0, 10.0]
        cv = np.zeros((len(alphas), *target.shape))
        for i, alpha in enumerate(alphas):
            for idx, out in KFold(5, shuffle=True, random_state=714).split(tr):
                cv[i, out] = predict(kernel_sum, target, idx, out, alpha)
        err = np.mean(np.abs(cv - target), axis=1)
        best = np.argmin(err, axis=0)
        pred = np.stack(
            [
                predict(
                    kernel_sum, target, np.arange(n), np.arange(n, n + len(ev)), alpha
                )
                for alpha in alphas
            ]
        )
        scores[name] = pred[best, :, np.arange(len(metrics))].T
    return scores


if __name__ == "__main__":
    group = sys.argv[1]
    tr = json.loads(Path("train.json").read_text())
    ev = [r for r in json.loads(Path("labels.json").read_text()) if r["group"] == group]
    if group not in ("dev", "hold") or not ev:
        raise ValueError("Choose dev or hold")
    estimates = run(tr, [{"k": r["k"]} for r in ev])
    # Only this evaluation block needs the ground truth for the selected split.
    print("Mean absolute errors", metrics)
    for name, pred in estimates.items():
        print(name, np.round(np.abs(pred - read(ev)).mean(0), 2))
    hints = {
        r["k"]: {
            tag: round(estimates[name][i, 0] / 10) * 10
            for tag, name in [
                ("rgb", "rgb"),
                ("mono", "rgb+mono"),
                ("sensor", "rgb+sensor"),
            ]
        }
        for i, r in enumerate(ev)
    }
    Path(group + "-priors.json").write_text(json.dumps(hints))
    np.savez(group + ".npz", **estimates)
