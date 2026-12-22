import assert from "node:assert/strict";
import test from "node:test";
import { captureEvidence } from "../camera-geometry.mjs";
import { buildMetricOverlayPNG } from "../metric-overlay.mjs";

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
  assert.equal(read(depth, "fast")?.measure, undefined);
  assert.ok(read(depth, "fast")?.info?.frameWidthHeightMM);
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
  assert.equal(read(depth, "fast")?.measure, undefined);
  assert.ok(read(depth, "fast")?.info?.frameWidthHeightMM);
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

test("an even number of depth rows keeps a tilted region centered between the two middle rays", () => {
  const box = { left: 25, top: 25, right: 75, bottom: 75 };
  for (const mode of ["accurate", "search"]) {
    for (const portrait of [false, true]) {
      for (const sign of [-1, 1]) {
        const [columns, rows] = portrait ? [12, 16] : [16, 12];
        const zMM = Array.from({ length: 192 }, (_, i) => {
          const row = portrait ? i % columns : Math.floor(i / columns);
          return 5 * Math.round(420 / (1 + sign * 0.6 * (row - 5.5) / 14) / 5);
        });
        const depth = { columns, rows, fx: 14, fy: 14, zMM };
        const scale = read(depth, mode).measure(box);
        assert.deepEqual(scale.depthP10MedianP90MM, [380, 420, 470]);
        assert.deepEqual(scale.frameWidthHeightAtMedianMM, portrait ? [180, 240] : [240, 180]);
        assert.deepEqual(scale.surfaceSpansMM, portrait ? [213, 240] : [240, 213]);
        assert.equal(read(depth, "fast")?.measure, undefined);
  assert.ok(read(depth, "fast")?.info?.frameWidthHeightMM);
      }
    }
  }
});

test("the midpoint avoids foreground steps, large gaps, missing samples and changes to odd medians", () => {
  const box = { left: 25, top: 25, right: 50, bottom: 50 };
  const scan = (values) => {
    const depth = { columns: 16, rows: 12, fx: 12, fy: 12, zMM: Array(192).fill(400) };
    values.forEach((z, i) => { depth.zMM[(3 + Math.floor(i / 4)) * 16 + 4 + i % 4] = z; });
    return read(depth).measure(box);
  };
  const rows = (...groups) => groups.flatMap((n) => Array(3).fill(n));
  assert.deepEqual(scan(rows(390, 390, 415, 415)).depthP10MedianP90MM, [390, 415, 415]);
  assert.deepEqual(scan(rows(300, 390, 425, 500)).depthP10MedianP90MM, [300, 425, 500]);
  assert.deepEqual(scan(rows(150, 200, 220, 260)).depthP10MedianP90MM, [150, 220, 260]);
  assert.deepEqual(scan(rows(350, 385, 410, 435)).depthP10MedianP90MM, [350, 398, 435]);
  assert.deepEqual(scan(rows(0, 360, 405, 455)).depthP10MedianP90MM, [360, 405, 455]);
  assert.equal(scan(rows(0, 0, 405, 455)), undefined);
});

test("a tilted region tracks the requested center when a small shift keeps the same grid cells", () => {
  for (const mode of ["accurate", "search"]) {
    for (const portrait of [false, true]) {
      for (const sign of [-1, 1]) {
        const [columns, rows] = portrait ? [12, 16] : [16, 12];
        const zMM = Array.from({ length: 192 }, (_, i) => {
          const axis = portrait ? i % columns : Math.floor(i / columns);
          return 5 * Math.round(420 / (1 + sign * 0.86 * (axis - 5.5) / 14) / 5);
        });
        const camera = read({ columns, rows, fx: 14, fy: 14, zMM }, mode);
        for (const delta of [-4, 0, 4]) {
          const offset = delta * sign;
          const box = { left: 25, top: 25, right: 75, bottom: 75 };
          for (const edge of portrait ? ["left", "right"] : ["top", "bottom"]) box[edge] += offset;
          const scale = camera.measure(box);
          const expected = 420 / (1 + 0.86 * 12 * delta / 1400);
          const [near, z, far] = scale.depthP10MedianP90MM;
          assert.deepEqual([near, far], [365, 495]);
          assert.ok(Math.abs(z - expected) <= 1);
          const xy = [Math.round(8 * z / 14), Math.round(6 * z / 14)];
          assert.deepEqual(scale.frameWidthHeightAtMedianMM, portrait ? xy.reverse() : xy);
          assert.ok(scale.surfaceSpansMM);
        }
      }
    }
  }
});

test("the center ray needs continuous depth, full support and at least two axes", () => {
  const box = { left: 25, right: 75, top: 29, bottom: 79 };
  const readRows = (values, region = box) => {
    const zMM = Array.from({ length: 192 }, (_, i) => values[Math.floor(i / 16) - 3] ?? 420);
    return read({ columns: 16, rows: 12, fx: 14, fy: 14, zMM }).measure(region);
  };
  const middle = (values, region) => readRows(values, region).depthP10MedianP90MM[1];
  assert.equal(middle([470, 455, 420, 420, 395, 380]), 420); // seam
  assert.equal(middle([470, 450, 430, 410, 395, 0]), 430); // missing row
  assert.equal(middle([440, 440, 420, 420, 400, 400]), 420); // steps
  assert.equal(middle([470, 450, 430, 410, 395, 380], { ...box, right: 31 }), 420); // one column
});

test("quantization and steep tilts cannot move the regional depth beyond 15 mm or 4 percent", () => {
  for (const distance of [280, 420]) {
    const zMM = Array.from({ length: 192 }, (_, i) =>
      5 * Math.round(distance / (1 + 1.22 * (Math.floor(i / 16) - 5.5) / 14) / 5));
    const depth = { columns: 16, rows: 12, fx: 14, fy: 14, zMM };
    const result = read(depth).measure({ left: 25, right: 75, top: 29, bottom: 79 });
    const middle = zMM[5 * 16], next = zMM[6 * 16];
    const before = middle - next > Math.min(30, next * 0.08) ? middle : Math.round((middle + next) / 2);
    assert.equal(result.depthP10MedianP90MM[1], before - Math.min(15, Math.floor(before * 0.04)));
  }
});

const curvedGrid = () => ({
  columns: 16, rows: 12, fx: 13, fy: 13,
  zMM: Array.from({ length: 192 }, (_, i) => {
    const x = i % 16 + 0.5, y = Math.floor(i / 16) + 0.5;
    return Math.round((395 + 3 * (y - 6.3) ** 2 + 4 * x + 2 * y) / 5) * 5;
  }),
});

test("curved food follows the fraction of the edge cells inside each box", () => {
  // The same shallow curve sampled densely, before the phone rounds or
  // compresses it. Sliding the box can change the median between grid rows.
  for (let top = 7; top <= 12; top++) {
    const samples = [];
    for (let i = 0; i < 121; i++) {
      for (let j = 0; j < 121; j++) {
        const x = (23 + 36 * (i + 0.5) / 121) * 0.16;
        const y = (top + 36 * (j + 0.5) / 121) * 0.12;
        samples.push(395 + 3 * (y - 6.3) ** 2 + 4 * x + 2 * y);
      }
    }
    const dense = samples.sort((a, b) => a - b)[Math.floor(samples.length / 2)];
    for (const mode of ["accurate", "search"]) {
      const grid = curvedGrid(), box = { left: 23, top, right: 59, bottom: top + 36 };
      const scale = read(grid, mode).measure(box);
      const depth = scale.depthP10MedianP90MM[1];
      assert.ok(Math.abs(depth - dense) < 1.25);
      // The separate flat-face test must keep its original inputs and decisions.
      assert.deepEqual(scale.surfaceSpansMM, [[204, 188], [203, 187], [202, 185]][top - 7]);
      const portrait = {
        ...grid, columns: 12, rows: 16,
        zMM: grid.zMM.map((_, i) => grid.zMM[(11 - i % 12) * 16 + Math.floor(i / 12)]),
      };
      const rotated = read(portrait, mode).measure({ left: 64 - top, top: 23, right: 100 - top, bottom: 59 });
      assert.deepEqual(rotated.depthP10MedianP90MM, scale.depthP10MedianP90MM);
      assert.deepEqual(rotated.frameWidthHeightAtMedianMM, [...scale.frameWidthHeightAtMedianMM].reverse());
    }
  }
});

test("edge weights use only a complete patch and respect gaps between objects", () => {
  const grid = curvedGrid(), box = { left: 23, right: 59, top: 9, bottom: 45 };
  const check = (map) => read({ ...grid, zMM: grid.zMM.map(map) }).measure(box).depthP10MedianP90MM;
  assert.deepEqual(check(z => z), [440, 456, 495]);
  assert.deepEqual(check((z, i) => i % 16 < 4 || i % 16 >= 9 || i < 16 || i >= 80 ? 900 : z), [440, 456, 495]);
  assert.deepEqual(check((z, i) => i === 20 ? 0 : z), [435, 460, 495]);
  assert.deepEqual(check((z, i) => i % 16 >= 8 ? z + 130 : z), [440, 468, 605]);
  assert.equal(read(grid, "fast")?.measure, undefined);
  assert.ok(read(grid, "fast")?.info?.frameWidthHeightMM);
});

test("metric ruler overlay renders valid PNG for both angled support planes and flat overhead scenes", () => {
  const zTilted = [];
  for (let r = 0; r < 12; r++) {
    const v = (r + 0.5 - 6) / 12.6;
    const base = Math.round((1 / (1 / 320 + 0.0028 * v)) / 5) * 5;
    for (let c = 0; c < 16; c++) {
      const raised = r >= 4 && r <= 7 && c >= 5 && c <= 10;
      zTilted.push(raised ? base - 45 : base);
    }
  }
  const angled = read({ columns: 16, rows: 12, fx: 12.6, fy: 12.6, zMM: zTilted }, "accurate");
  assert.ok(angled.plane && angled.plane.tiltDeg >= 15);
  assert.ok(angled.info.subjectTableFootprintMM?.length === 2);
  const measured = angled.measure({ left: 30, top: 30, right: 70, bottom: 70 });
  assert.ok(measured.heightAboveTableMM?.[1] >= 12);
  assert.ok(measured.tableFootprintMM?.length === 2);
  const pngAngled = buildMetricOverlayPNG(400, 300, angled.depth, angled.plane);
  assert.ok(Buffer.isBuffer(pngAngled) && pngAngled.length > 500);
  assert.deepEqual([...pngAngled.subarray(0, 8)], [137, 80, 78, 71, 13, 10, 26, 10]);
  assert.equal(pngAngled.readUInt32BE(16), 400);
  assert.equal(pngAngled.readUInt32BE(20), 300);

  const flat = read({ columns: 16, rows: 12, fx: 14, fy: 14, zMM: Array(192).fill(300) }, "fast");
  const pngFlat = buildMetricOverlayPNG(320, 240, flat.depth, flat.plane);
  assert.ok(Buffer.isBuffer(pngFlat) && pngFlat.length > 500);
  assert.equal(pngFlat.readUInt32BE(16), 320);
  assert.equal(pngFlat.readUInt32BE(20), 240);
});
