import assert from "node:assert/strict";
import test from "node:test";
import { captureEvidence } from "../camera-geometry.mjs";

const center = { left: 25, right: 75, top: 20, bottom: 80 };
const offAxis = { left: 7, right: 53, top: 40, bottom: 95 };

// Render a flat face at a known slant, using the phone's grid and quantization.
// Compute ground truth from unquantized rays through the requested endpoints.
function plate({ portrait = false, ax = 0.35, ay = 0.79, noise = () => 0 } = {}) {
  const [columns, rows] = portrait ? [12, 16] : [16, 12];
  const fx = 13.57, fy = 13.62;
  const point = (u, v) => {
    const x = ((u / 100 - 0.5) * columns) / fx, y = ((v / 100 - 0.5) * rows) / fy;
    const z = 410 / (1 + ax * x + ay * y);
    return [x * z, y * z, z];
  };
  const zMM = Array.from({ length: 192 }, (_, i) => {
    const u = ((i % columns + 0.5) * 100) / columns, v = ((Math.floor(i / columns) + 0.5) * 100) / rows;
    const z = point(u, v)[2] + noise(u, v, i);
    return z >= 150 && z <= 1200 ? 5 * Math.round(z / 5) : 0;
  });
  const expected = ({ left, right, top, bottom }) => {
    const x = (left + right) / 2, y = (top + bottom) / 2;
    const distance = (p, q) => Math.hypot(...p.map((n, i) => n - q[i]));
    return [distance(point(left, y), point(right, y)), distance(point(x, top), point(x, bottom))];
  };
  return { depth: { columns, rows, fx, fy, zMM }, expected };
}
const read = (depth, mode = "accurate") => captureEvidence({ mode, image: "test", cameraEvidence: { depth } });

test("calibrated oblique boxes measure both axes in 3D across portrait, roll and mirroring", () => {
  for (const portrait of [true, false]) {
    for (const ax of [-0.35, 0.35]) {
      for (const ay of [-0.79, 0.79]) {
        const { depth, expected } = plate({ portrait, ax, ay, noise: (_, __, i) => (i % 5) - 2 });
        for (const box of [center, offAxis]) {
          const scale = read(depth).measure(box);
          assert.deepEqual(scale, read(depth, "search").measure(box));
          assert.ok(scale.surfaceSpansMM, JSON.stringify({ portrait, ax, ay, box }));
          for (const [axis, mm] of expected(box).entries()) {
            assert.ok(Math.abs(scale.surfaceSpansMM[axis] / mm - 1) < 0.025);
          }
          assert.equal(scale.frameWidthHeightAtMedianMM.length, 2);
          assert.doesNotMatch(JSON.stringify(scale), /zMM|columns|serial|focal|location/);
        }
      }
    }
  }
});

test("curved, layered, flat and unsupported surfaces keep the original projected measurement only", () => {
  for (const options of [
    { ax: 0, ay: 0 },
    { noise: (u) => u >= 50 ? 65 : 0 },
    { noise: (u, v) => -70 * Math.max(0, 1 - ((u - 50) ** 2 + (v - 50) ** 2) / 550) },
    { noise: (u, v) => u > 50 && u < 75 && v >= 50 && v <= 80 ? NaN : 0 },
    { noise: (_, __, i) => i % 2 ? -50 : 50 },
  ]) {
    const scale = read(plate(options).depth).measure(center);
    assert.equal(scale.frameWidthHeightAtMedianMM.length, 2);
    assert.equal(scale.surfaceSpansMM, undefined);
    assert.equal(scale.surfaceNote, undefined);
  }
  const { depth } = plate();
  const small = read(depth).measure({ left: 35, right: 50, top: 35, bottom: 55 });
  assert.ok(small.frameWidthHeightAtMedianMM);
  assert.equal(small.surfaceSpansMM, undefined);
  assert.equal(read(depth, "fast"), undefined);
  assert.equal(read({ ...depth, zMM: Array(192).fill(0) }), undefined);
});

test("Small oblique measurements use a consistent border in either orientation", () => {
  for (const portrait of [false, true]) {
    const box = portrait
      ? { left: 25, right: 50, top: 37, bottom: 56 }
      : { left: 37, right: 56, top: 25, bottom: 50 };
    for (const ax of [-0.35, 0.35]) {
      for (const ay of [-0.79, 0.79]) {
        const { depth, expected } = plate({ portrait, ax, ay });
        const scale = read(depth).measure(box);
        assert.deepEqual(scale, read(depth, "search").measure(box));
        assert.deepEqual(scale.regionPercent, [box.left, box.top, box.right, box.bottom]);
        for (const [axis, mm] of expected(box).entries()) {
          assert.ok(Math.abs(scale.surfaceSpansMM[axis] / mm - 1) < 0.03);
        }
        assert.match(scale.surfaceNote, /including gaps/);
        assert.doesNotMatch(JSON.stringify(scale), /zMM|columns|serial|focal|location/);
      }
    }
  }
});

test("The border cannot fill a hole or lend its slope to an unsupported food", () => {
  const box = { left: 37, right: 56, top: 25, bottom: 50 };
  const inside = (u, v) => u >= 37 && u < 56 && v >= 25 && v < 50;
  const options = [
    (u, v, i) => i === 4 * 16 + 7 ? NaN : 0, // one missing central sample
    (u, v) => u > 30 && u < 37 ? NaN : 0, // left border missing
    (u, v) => inside(u, v) ? -20 : 0, // raised above the underlying plane
    (u, v) => inside(u, v) ? (u - 47) * 2 : 0, // a different slope
    (u, v, i) => i === 4 * 16 + 5 ? -55 : 0, // a depth seam just outside
    (u, v, i) => i === 4 * 16 + 7 ? 35 : 0, // a dip within the patch
  ];
  for (const noise of options) {
    const { depth } = plate({ noise });
    const scale = read(depth).measure(box);
    assert.ok(scale.frameWidthHeightAtMedianMM);
    assert.equal(scale.surfaceSpansMM, undefined);
    assert.equal(scale.surfaceNote, undefined);
  }
  const { depth } = plate();
  const edge = read(depth).measure({ ...box, left: 0, right: 19 });
  assert.ok(edge.frameWidthHeightAtMedianMM);
  assert.equal(edge.surfaceSpansMM, undefined);
  assert.equal(read(depth, "fast"), undefined);
});

test("Lengthening a narrow flat region keeps its tilt correction across the 16-sample boundary", () => {
  for (const portrait of [false, true]) {
    for (const sign of [-1, 1]) {
      const { depth, expected } = plate({ portrait, ax: 0.46 * sign, ay: -0.77 * sign });
      // Three rows. Extending the long side from five to six columns
      // increases the sample count from 15 to 18 without changing the plane.
      for (const end of [56, 63, 76]) {
        const box = portrait
          ? { left: 25, right: 50, top: 25, bottom: end }
          : { left: 25, right: end, top: 25, bottom: 50 };
        const result = read(depth).measure(box);
        assert.deepEqual(result, read(depth, "search").measure(box));
        for (const [axis, mm] of expected(box).entries()) {
          assert.ok(Math.abs(result.surfaceSpansMM?.[axis] / mm - 1) < 0.03);
        }
      }
    }
  }
});

test("Long strips still need three rows, a complete interior and an independent matching border", () => {
  const box = { left: 25, right: 75, top: 25, bottom: 50 };
  const inside = (u, v) => u >= 25 && u < 75 && v >= 25 && v < 50;
  const cases = [
    (u, v, i) => i === 4 * 16 + 7 ? NaN : 0,
    (u, v) => inside(u, v) ? -25 : 0,
    (u, v) => v >= 16 && v < 25 ? NaN : 0,
    (u, v) => inside(u, v) ? (v - 38) * 1.8 : 0,
    (u, v, i) => i === 6 * 16 + 8 ? -40 : 0,
  ];
  for (const noise of cases) {
    const { depth } = plate({ noise });
    const result = read(depth).measure(box);
    assert.ok(result.frameWidthHeightAtMedianMM);
    assert.equal(result.surfaceSpansMM, undefined);
    assert.equal(result.surfaceNote, undefined);
  }
  const { depth } = plate();
  for (const b of [{ ...box, bottom: 42 }, { ...box, top: 0, bottom: 25 }]) {
    assert.equal(read(depth).measure(b).surfaceSpansMM, undefined);
  }
});
