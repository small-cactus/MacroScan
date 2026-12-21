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
