// The original capture owns the coordinates. All close-ups are measured in
// that frame before rotation, mirroring or scaling. No free-form metadata.
const bounded = (n, low, high) => Number.isFinite(n) && n >= low && n <= high;
const fieldOfView = (n, f) => Math.round((360 * Math.atan(n / (2 * f))) / Math.PI);
function validDepth(grid) {
  if (!grid) return false;
  const { columns: w, rows: h, fx, fy, zMM: z } = grid;
  return (
    ((w === 16 && h === 12) || (w === 12 && h === 16)) &&
    bounded(fx, 8, 21) &&
    bounded(fy, 8, 21) &&
    Math.abs(fx - fy) < 1 &&
    Array.isArray(z) &&
    z.length === 192 &&
    z.every((v) => v === 0 || (Number.isInteger(v) && bounded(v, 150, 1200) && v % 5 === 0)) &&
    z.filter((v) => v > 0).length >= 135
  );
}

// A plane intersects the camera ray z * [x, y, 1] at 1/z = a*x + b*y + c.
// Fit in ray coordinates so a slanted plane stays planar under perspective.
function fitInverseDepth(points) {
  let mx = 0, my = 0, mz = 0;
  for (const [x, y, z] of points) {
    mx += x;
    my += y;
    mz += 1 / z;
  }
  mx /= points.length;
  my /= points.length;
  mz /= points.length;
  let xx = 0, xy = 0, yy = 0, xz = 0, yz = 0;
  for (const [x, y, z] of points) {
    const dx = x - mx, dy = y - my, dz = 1 / z - mz;
    xx += dx * dx;
    xy += dx * dy;
    yy += dy * dy;
    xz += dx * dz;
    yz += dy * dz;
  }
  const det = xx * yy - xy * xy;
  if (det < 1e-8) return;
  const a = (xz * yy - yz * xy) / det, b = (yz * xx - xz * xy) / det;
  return [a, b, mz - a * mx - b * my];
}

// A small patch by itself can fit the side of a bowl or a single depth step.
// Estimate its plane and a one-cell border independently. Only pool samples
// when they agree in orientation, distance and every measured depth.
function supportedPatch(points, grid, box) {
  if (points.length < 9 ||
      new Set(points.map(([x]) => x)).size < 3 ||
      new Set(points.map(([, y]) => y)).size < 3) return;
  const { columns: w, rows: h, fx, fy, zMM } = grid;
  const left = box.left * w / 100, right = box.right * w / 100;
  const top = box.top * h / 100, bottom = box.bottom * h / 100;
  const border = [], sides = [0, 0, 0, 0];
  for (let y = 0; y < h; y++) {
    const v = y + 0.5;
    if (v < top - 1 || v >= bottom + 1) continue;
    for (let x = 0; x < w; x++) {
      const u = x + 0.5;
      if (u < left - 1 || u >= right + 1 || (u >= left && u < right && v >= top && v < bottom)) continue;
      const z = zMM[y * w + x];
      if (!z) continue;
      border.push([(u - w / 2) / fx, (v - h / 2) / fy, z]);
      if (u < left) sides[0]++;
      if (u >= right) sides[1]++;
      if (v < top) sides[2]++;
      if (v >= bottom) sides[3]++;
    }
  }
  if (border.length < 12 || sides.some((count) => count < 2)) return;
  const inner = fitInverseDepth(points), outer = fitInverseDepth(border);
  if (!inner || !outer) return;
  const [a, b, c] = outer;
  const dot = a * inner[0] + b * inner[1] + c * inner[2];
  if (dot < Math.cos(4 * Math.PI / 180) * Math.hypot(...inner) * Math.hypot(...outer)) return;

  const cx = (left + right - w) / (2 * fx), cy = (top + bottom - h) / (2 * fy);
  const atCenter = ([x, y, z]) => 1 / (x * cx + y * cy + z);
  const miss = ([x, y, z]) => Math.abs(z - 1 / (a * x + b * y + c));
  // The phone rounds to 5 mm. Reject offsets and seams instead of dropping outliers.
  if (!(Math.abs(atCenter(inner) - atCenter(outer)) <= 3.75) ||
      !points.every((p) => miss(p) <= 5.5) || !border.every((p) => miss(p) <= 7)) return;
  return points.concat(border);
}

function surfaceSpans(points, grid, box, projected, count) {
  const { columns: w, rows: h, fx, fy } = grid;
  const { left, right, top, bottom } = box;
  const width = (w * (right - left)) / (100 * fx), height = (h * (bottom - top)) / (100 * fy);
  // A narrow face needs the independent border check even when its long
  // side puts 16 or more samples inside. Extra length cannot replace width.
  const shortSideCells = Math.min(width * fx, height * fy);
  if (shortSideCells < 2.65) return;
  const needsBorder = points.length < 16 || shortSideCells < 3.7;
  if (needsBorder) {
    if (points.length !== count) return;
    points = supportedPatch(points, grid, box);
    if (!points) return;
  }
  const cx = ((left + right - 100) * w) / (200 * fx), cy = ((top + bottom - 100) * h) / (200 * fy);

  // A few bad depth cells are common. Never "find" a surface by throwing out
  // a significant part of the box. The noise floor allows for the 5 mm grid.
  let support = points;
  for (const tolerance of [0.043, 0.026, 0.018]) {
    const fit = fitInverseDepth(support);
    if (!fit) return;
    const [a, b, c] = fit;
    support = points.filter(([x, y, z]) => Math.abs((a * x + b * y + c) * z - 1) <= Math.max(6.5 / z, tolerance));
    if (support.length < 14 || support.length < 0.87 * points.length) return;
  }
  const fit = fitInverseDepth(support);
  if (!fit) return;
  const [a, b, c] = fit;
  const center = a * cx + b * cy + c;
  const slope = Math.hypot(a, b) / c;
  if (!(slope > 0.16 && slope < 1.83 && 1 / center > 170 && 1 / center < 1100)) return;

  // Require support near each corner and reject curved rims, piles and bowls
  // whose outer cells have a systematic offset from the fitted plane.
  const corners = [false, false, false, false];
  let noise = 0, curvature = 0, weights = 0;
  for (const [x, y, z] of support) {
    const dx = (x - cx) / width, dy = (y - cy) / height;
    const residual = ((a * x + b * y + c) * z - 1) / Math.max(0.01, 3.75 / z);
    const weight = dx * dx + dy * dy;
    noise += residual * residual;
    curvature += weight * residual;
    weights += weight;
    if (Math.abs(dx) > 0.17 && Math.abs(dy) > 0.17) corners[(dx > 0 ? 1 : 0) + (dy > 0 ? 2 : 0)] = true;
  }
  if (noise > support.length || corners.includes(false) || Math.abs(curvature) > 0.22 * weights) return;

  // Intersect both endpoint rays with the same plane, then measure in 3D.
  function span(dx, dy) {
    const shift = a * dx + b * dy;
    const u = 1 / (center + shift), v = 1 / (center - shift);
    if (!bounded(u, 150, 1200) || !bounded(v, 150, 1200) || Math.max(u, v) >= 2.35 * Math.min(u, v)) return;
    return Math.round(Math.hypot((cx + dx) * u - (cx - dx) * v, (cy + dy) * u - (cy - dy) * v, u - v));
  }
  const spans = [span(width / 2, 0), span(0, height / 2)];
  const tolerance = needsBorder ? 0.065 : 0.04;
  if (spans.every((v) => bounded(v, 25, 740)) &&
      spans.some((v, i) => Math.abs(v - projected[i]) > Math.max(needsBorder ? 5 : 4, tolerance * projected[i]))) return spans;
}

// Approximate the distribution of depth across a box when it isn't all on
// one plane. A cell on the cut edge can cover half as much area as its
// neighbor. Use only the complete patch of measured centers inside the box.
function footprintDepth(grid, box, low, high, middle) {
  const { columns: w, rows: h, zMM } = grid;
  const left = box.left * w / 100, right = box.right * w / 100;
  const top = box.top * h / 100, bottom = box.bottom * h / 100;
  if ([left, right, top, bottom].every(Number.isInteger)) return middle;
  const firstX = Math.ceil(left - 0.5), lastX = Math.ceil(right - 0.5) - 1;
  const firstY = Math.ceil(top - 0.5), lastY = Math.ceil(bottom - 0.5) - 1;
  if (firstX >= lastX || firstY >= lastY) return middle;

  // Reconstruct reciprocal depth relative to the center of this cell.
  // Flatten peaks and turnarounds. Don't interpolate over a large jump.
  function slope(before, z, after) {
    const a = before ? 1 - z / before : 0, b = after ? z / after - 1 : 0;
    if (Math.max(Math.abs(a), Math.abs(b)) > 0.12) return 0;
    if (!before || !after) return a + b;
    return a * b > 0 ? (a + b) / 2 : 0;
  }
  const cells = [];
  for (let y = firstY; y <= lastY; y++) {
    const y0 = y === firstY ? top : y, y1 = y === lastY ? bottom : y + 1;
    for (let x = firstX; x <= lastX; x++) {
      const x0 = x === firstX ? left : x, x1 = x === lastX ? right : x + 1;
      const i = y * w + x, z = zMM[i];
      const sx = slope(x > firstX && zMM[i - 1], z, x < lastX && zMM[i + 1]);
      const sy = slope(y > firstY && zMM[i - w], z, y < lastY && zMM[i + w]);
      const center = 1 + ((x0 + x1 - 1) / 2 - x) * sx + ((y0 + y1 - 1) / 2 - y) * sy;
      const dx = Math.abs(sx) * (x1 - x0), dy = Math.abs(sy) * (y1 - y0);
      cells.push([z, center, (x1 - x0) * (y1 - y0), Math.max(dx, dy), Math.min(dx, dy)]);
    }
  }

  // At a trial depth the line across each cell cuts off a triangle or
  // trapezoid. Sum the near area and bisect to the nearest millimeter.
  // If the two sides tie, keep the existing estimate.
  const half = (right - left) * (bottom - top) / 2, cap = Math.min(8, Math.floor(0.02 * middle));
  let near = Math.max(low, middle - cap), far = Math.min(high, middle + cap);
  while (near < far) {
    const cut = Math.floor((near + far) / 2);
    let area = 0;
    for (const [z, center, weight, a, b] of cells) {
      const d = center - z / (cut + 0.5);
      const tail = (a + b) / 2 - Math.abs(d);
      if (tail <= 0) area += d > 0 ? weight : 0;
      else if (tail >= b) area += weight * (0.5 + d / a);
      else {
        const fraction = tail * tail / (2 * a * b);
        area += weight * (d < 0 ? fraction : 1 - fraction);
      }
    }
    if (Math.abs(area - half) < 1e-8) return middle;
    if (area > half) far = cut;
    else near = cut + 1;
  }
  return near;
}

// In inverse depth a plane is linear. Its median over the requested
// rectangle is the depth of its center ray. The sampled cell centers can
// be almost half a cell to one side, especially on a small tilted face.
function alignedDepth(points, grid, box, low, high, median, allowFootprint) {
  if (high - low < 15 || new Set(points.map((p) => p[2])).size < 4) return median;
  const fit = fitInverseDepth(points);
  if (!fit) return median;
  const { columns: w, rows: h, fx, fy } = grid;
  const [a, b, c] = fit;
  const cx = ((box.left + box.right - 100) * w) / (200 * fx);
  const cy = ((box.top + box.bottom - 100) * h) / (200 * fy);
  const at = (x, y) => 1 / (a * x + b * y + c);
  const z = Math.round(at(cx, cy));
  if (!bounded(z, low, high) || Math.abs(z - median) > 40 ||
      !points.every(([x, y, d]) => Math.abs(at(x, y) - d) <= 5)) {
    return allowFootprint ? footprintDepth(grid, box, low, high, median) : median;
  }
  // Bound the effect of a short ramp that happens to resemble a plane.
  const limit = Math.min(15, Math.floor(median * 0.04));
  return Math.min(median + limit, Math.max(median - limit, z));
}

function fitSupportPlane(grid) {
  const { columns: w, rows: h, fx, fy, zMM } = grid;
  const cells = [];
  const border = [];
  for (let r = 0; r < h; r++) {
    for (let c = 0; c < w; c++) {
      const z = zMM[r * w + c];
      if (!z) continue;
      const u = (c + 0.5 - w / 2) / fx;
      const v = (r + 0.5 - h / 2) / fy;
      cells.push({ c, r, u, v, z });
      if (r <= 1 || r >= h - 2 || c <= 1 || c >= w - 2) border.push([u, v, z]);
    }
  }
  if (border.length < 24) return null;
  let pts = border.slice();
  let plane = null;
  for (let it = 0; it < 4; it++) {
    plane = fitInverseDepth(pts);
    if (!plane) break;
    const [a, b, c] = plane;
    const norm = Math.hypot(a, b, c);
    const kept = border.filter((p) => {
      const hMM = (1 - (a * p[0] + b * p[1] + c) * p[2]) / norm;
      return hMM <= 8 && hMM >= -18;
    });
    if (kept.length < 24 || kept.length === pts.length) break;
    pts = kept;
  }
  if (!plane) return null;
  const [a, b, c] = plane;
  const norm = Math.hypot(a, b, c);
  const inliers = border.filter((p) => Math.abs((1 - (a * p[0] + b * p[1] + c) * p[2]) / norm) <= 12).length;
  if (inliers < 24 || inliers / border.length < 0.55) return null;
  // Angle between camera optical axis [0,0,1] and plane normal [a,b,c]/norm:
  // 0 deg = straight overhead (perpendicular to table), 48 deg = angled dining shot (~42 deg elevation).
  const tiltDeg = Math.round((Math.acos(Math.min(1, Math.abs(c) / norm)) * 180) / Math.PI);
  const heights = new Float32Array(w * h);
  for (const cell of cells) {
    const denom = a * cell.u + b * cell.v + c;
    if (denom <= 1e-6) continue;
    const hMM = (1 - denom * cell.z) / norm;
    heights[cell.r * w + cell.c] = hMM > 0 ? hMM : 0;
  }
  return { a, b, c, norm, tiltDeg, heights };
}

// Pure-physics 3D tabletop heightfield volume integration from calibrated depth grid.
// Projects raised 3D camera points onto the fitted support plane's orthonormal (u, v) axes
// so volume (cm^3) and footprint area (cm^2) stay tilt-invariant across handheld angles.
function tabletopVolume(grid, plane, box = null) {
  if (!plane) return null;
  const { columns: w, rows: h, fx, fy, zMM } = grid;
  const { a, b, c, norm, heights } = plane;
  const nx = -a / norm, ny = -b / norm, nz = -c / norm;
  const ux0 = 1 - nx * nx, uy0 = -nx * ny, uz0 = -nx * nz;
  const uLen = Math.hypot(ux0, uy0, uz0);
  if (uLen < 1e-6) return null;
  const uVec = [ux0 / uLen, uy0 / uLen, uz0 / uLen];
  const vVec = [
    ny * uVec[2] - nz * uVec[1],
    nz * uVec[0] - nx * uVec[2],
    nx * uVec[1] - ny * uVec[0],
  ];

  const pts = [];
  const zs = [];
  let minU = Infinity, maxU = -Infinity, minV = Infinity, maxV = -Infinity;
  for (let r = 1; r <= h - 2; r++) {
    const vPct = ((r + 0.5) * 100) / h;
    if (box && (vPct < box.top || vPct >= box.bottom)) continue;
    for (let col = 1; col <= w - 2; col++) {
      const uPct = ((col + 0.5) * 100) / w;
      if (box && (uPct < box.left || uPct >= box.right)) continue;
      const hMM = heights[r * w + col];
      const z = zMM[r * w + col];
      if (!(hMM >= 4 && hMM <= 260 && z > 0)) continue;
      const rx = (col + 0.5 - w / 2) / fx;
      const ry = (r + 0.5 - h / 2) / fy;
      const X = rx * z, Y = ry * z, Z = z;
      const u = X * uVec[0] + Y * uVec[1] + Z * uVec[2];
      const v = X * vVec[0] + Y * vVec[1] + Z * vVec[2];
      pts.push([u, v, hMM]);
      zs.push(z);
      if (u < minU) minU = u;
      if (u > maxU) maxU = u;
      if (v < minV) minV = v;
      if (v > maxV) maxV = v;
    }
  }
  if (pts.length < 3) return null;
  zs.sort((x, y) => x - y);
  const medZ = zs[Math.floor(zs.length / 2)];
  const cellMM = Math.max(6, (medZ / fx) * 1.15);
  const gw = Math.min(120, Math.floor((maxU - minU) / cellMM) + 1);
  const gh = Math.min(120, Math.floor((maxV - minV) / cellMM) + 1);
  if (gw <= 0 || gh <= 0) return null;
  const heightMap = new Float32Array(gw * gh);
  for (const [u, v, hMM] of pts) {
    const gx = Math.min(gw - 1, Math.max(0, Math.floor((u - minU) / cellMM)));
    const gy = Math.min(gh - 1, Math.max(0, Math.floor((v - minV) / cellMM)));
    const idx = gy * gw + gx;
    if (hMM > heightMap[idx]) heightMap[idx] = hMM;
  }
  const cellCM2 = (cellMM / 10) * (cellMM / 10);
  let vol0 = 0, vol10 = 0, vol15 = 0, area = 0;
  for (let i = 0; i < heightMap.length; i++) {
    const hm = heightMap[i];
    if (hm >= 4) {
      vol0 += (hm / 10) * cellCM2;
      area += cellCM2;
      if (hm > 10) vol10 += ((hm - 10) / 10) * cellCM2;
      if (hm > 15) vol15 += ((hm - 15) / 10) * cellCM2;
    }
  }
  return {
    areaCM2: Math.round(area),
    volGrossCM3: Math.round(vol0),
    volAbove10mmCM3: Math.round(vol10),
    volAbove15mmCM3: Math.round(vol15),
  };
}

function tableBoxFootprint(grid, box, plane) {
  if (!plane || plane.tiltDeg < 18) return null;
  const { columns: w, rows: h, fx, fy } = grid;
  const { a, b, c } = plane;
  const rayToPlane = (uPct, vPct) => {
    const rx = ((uPct / 100) * w - w / 2) / fx;
    const ry = ((vPct / 100) * h - h / 2) / fy;
    const denom = a * rx + b * ry + c;
    if (denom <= 1e-6) return null;
    const z = 1 / denom;
    if (!bounded(z, 120, 1800)) return null;
    return [rx * z, ry * z, z];
  };
  const midX = (box.left + box.right) / 2;
  const midY = (box.top + box.bottom) / 2;
  const pL = rayToPlane(box.left, midY);
  const pR = rayToPlane(box.right, midY);
  const pT = rayToPlane(midX, box.top);
  const pB = rayToPlane(midX, box.bottom);
  if (!pL || !pR || !pT || !pB) return null;
  const wMM = Math.round(Math.hypot(pR[0] - pL[0], pR[1] - pL[1], pR[2] - pL[2]));
  const dMM = Math.round(Math.hypot(pB[0] - pT[0], pB[1] - pT[1], pB[2] - pT[2]));
  if (!bounded(wMM, 15, 700) || !bounded(dMM, 15, 700)) return null;
  return [wMM, dMM];
}

function regionScale(grid, box, plane = null) {
  const { columns: w, rows: h, fx, fy, zMM } = grid;
  const { left, top, right, bottom } = box;
  if (
    ![left, top, right, bottom].every((x) => Number.isInteger(x) && bounded(x, 0, 100)) ||
    right <= left ||
    bottom <= top
  )
    return;
  const points = [];
  let count = 0;
  for (let y = 0; y < h; y++)
    for (let x = 0; x < w; x++) {
      const u = ((x + 0.5) * 100) / w,
        v = ((y + 0.5) * 100) / h;
      if (u < left || u >= right || v < top || v >= bottom) continue;
      count++;
      const z = zMM[y * w + x];
      if (z) points.push([(x + 0.5 - w / 2) / fx, (y + 0.5 - h / 2) / fy, z]);
    }
  if (points.length < 4 || points.length < 0.7 * count) return;
  const samples = points.map((p) => p[2]).sort((a, b) => a - b);
  const q = (p) => samples[Math.floor(samples.length * p)];
  const low = q(0.1), high = q(0.9), upper = q(0.5);
  const lower = samples[Math.floor((samples.length - 1) / 2)];
  // Even rows on a slope straddle the centre. Taking only the farther
  // reading enlarges the region. Avoid interpolating across a depth step.
  const gap = upper - lower;
  const continuous = gap <= Math.min(30, lower * 0.08) && 2 * gap <= high - low;
  const middle = continuous ? Math.round((lower + upper) / 2) : upper;
  // Two surfaces with a few noisy readings on each can have a small
  // central gap. Avoid weighting the sides of a larger break elsewhere.
  const breakLimit = Math.max(15, (high - low) / 2);
  const unbroken = continuous && samples.every((z, i) => !i || z - samples[i - 1] <= breakLimit);
  const median = count === points.length ? alignedDepth(points, grid, box, low, high, middle, unbroken) : middle;
  const projected = (z) => [
    Math.round((w * (right - left) * z) / (100 * fx)),
    Math.round((h * (bottom - top) * z) / (100 * fy)),
  ];
  const scale = {
    regionPercent: [left, top, right, bottom],
    depthP10MedianP90MM: [low, median, high],
    frameWidthHeightAtMedianMM: projected(median),
  };
  // Keep the existing plane qualification independent of the displayed median.
  const reference = median === upper ? scale.frameWidthHeightAtMedianMM : projected(upper);
  const spans = surfaceSpans(points, grid, box, reference, count);
  if (spans) {
    scale.surfaceSpansMM = spans;
    scale.surfaceNote = "Approximate width and height along a sloping flat face, including gaps. Use only if the box matches that face. Never infer thickness or grams from these spans alone.";
  }
  if (plane) {
    const hs = [];
    for (let y = 0; y < h; y++) {
      const v = ((y + 0.5) * 100) / h;
      if (v < top || v >= bottom) continue;
      for (let x = 0; x < w; x++) {
        const u = ((x + 0.5) * 100) / w;
        if (u < left || u >= right) continue;
        const hm = plane.heights[y * w + x];
        if (hm > 0) hs.push(hm);
      }
    }
    if (hs.length >= 2) {
      hs.sort((x, y) => x - y);
      const p50 = Math.round(hs[Math.floor(hs.length * 0.5)]);
      const p90 = Math.round(hs[Math.floor(hs.length * 0.9)]);
      if (p90 >= 12) {
        scale.heightAboveTableMM = [p50, p90];
        const vol = tabletopVolume(grid, plane, box);
        if (vol && vol.volAbove10mmCM3 >= 10) {
          scale.volumeAbove10mmCM3 = vol.volAbove10mmCM3;
          scale.volumeAbove15mmCM3 = vol.volAbove15mmCM3;
        }
      }
    }
    const tbl = tableBoxFootprint(grid, box, plane);
    if (tbl) scale.tableFootprintMM = tbl;
  }
  return scale;
}

// A saved portrait may encode ordering only. Never treat ranks as metric
// samples or provide the measurement tool for this representation.
function layerRows(rows) {
  if (!Array.isArray(rows) || rows.length !== 4 ||
      !rows.every(row => typeof row === "string" && /^[NMF?]{4}$/.test(row))) return;
  const cells = rows.join("");
  if (cells.replaceAll("?", "").length >= 12 &&
      cells.split("N").length >= 3 && cells.split("F").length >= 3) return rows;
}

// Pure-physics full-frame and support-plane scale summary from the 16x12
// calibrated LiDAR grid. Zero ML or dataset heuristics; works for any scene.
function sceneScale(grid, plane = fitSupportPlane(grid)) {
  const { columns: w, rows: h, fx, fy, zMM } = grid;
  const centerZs = [];
  for (let r = Math.floor(h * 0.25); r < Math.ceil(h * 0.75); r++) {
    for (let c = Math.floor(w * 0.25); c < Math.ceil(w * 0.75); c++) {
      const z = zMM[r * w + c];
      if (z) centerZs.push(z);
    }
  }
  if (!centerZs.length) return {};
  centerZs.sort((a, b) => a - b);
  const centerZ = centerZs[Math.floor(centerZs.length / 2)];
  const out = {
    centerDepthMM: Math.round(centerZ),
    frameWidthHeightMM: [Math.round((w * centerZ) / fx), Math.round((h * centerZ) / fy)],
  };
  if (plane) {
    if (plane.tiltDeg >= 10) out.cameraTiltDeg = plane.tiltDeg;
    const raised = [];
    let minC = w, maxC = -1, minR = h, maxR = -1;
    for (let r = 1; r <= h - 2; r++) {
      for (let c = 1; c <= w - 2; c++) {
        const hMM = plane.heights[r * w + c];
        const z = zMM[r * w + c];
        if (hMM >= 6 && z) {
          raised.push({ c, r, z, hMM });
          if (c < minC) minC = c;
          if (c > maxC) maxC = c;
          if (r < minR) minR = r;
          if (r > maxR) maxR = r;
        }
      }
    }
    if (raised.length >= 4) {
      const hs = raised.map((x) => x.hMM).sort((x, y) => x - y);
      const p90 = Math.round(hs[Math.floor(hs.length * 0.92)]);
      if (p90 >= 14) {
        const zs = raised.map((x) => x.z).sort((x, y) => x - y);
        const medZ = zs[Math.floor(zs.length / 2)];
        const reg = [
          Math.round((minC / w) * 100),
          Math.round((minR / h) * 100),
          Math.round(((maxC + 1) / w) * 100),
          Math.round(((maxR + 1) / h) * 100),
        ];
        out.subjectRegionPercent = reg;
        out.subjectWidthHeightMM = [
          Math.round(((maxC - minC + 1) * medZ) / fx),
          Math.round(((maxR - minR + 1) * medZ) / fy),
        ];
        const tbl = tableBoxFootprint(grid, { left: reg[0], top: reg[1], right: reg[2], bottom: reg[3] }, plane);
        if (tbl) out.subjectTableFootprintMM = tbl;
        out.subjectHeightP50P90MM = [Math.round(hs[Math.floor(hs.length * 0.5)]), p90];
        const vol = tabletopVolume(grid, plane);
        if (vol && vol.volAbove10mmCM3 >= 15) {
          out.subjectFootprintAreaCM2 = vol.areaCM2;
          out.subjectVolumeAbove10mmCM3 = vol.volAbove10mmCM3;
          out.subjectVolumeAbove15mmCM3 = vol.volAbove15mmCM3;
        }
      }
    }
  }
  return out;
}

function validHighResVolume(v) {
  if (!v || typeof v !== "object" || Array.isArray(v)) return null;
  const { areaCM2, volAbove10mmCM3, volAbove15mmCM3, maxHeightMM } = v;
  if (!bounded(areaCM2, 5, 4000) || !bounded(volAbove10mmCM3, 0, 12000) ||
      !bounded(volAbove15mmCM3, 0, 12000) || !bounded(maxHeightMM, 0, 350)) return null;
  if (volAbove15mmCM3 > volAbove10mmCM3 + 10) return null;
  return {
    areaCM2: Math.round(areaCM2),
    volAbove10mmCM3: Math.round(volAbove10mmCM3),
    volAbove15mmCM3: Math.round(volAbove15mmCM3),
    maxHeightMM: Math.round(maxHeightMM),
  };
}

function validNeuralPrior(p) {
  if (!p || typeof p !== "object" || Array.isArray(p)) return null;
  const { grams, calories, sigma, sigmaGrams, source, maskedFoodVolumeCM3, proteinGrams, carbsGrams, fatGrams } = p;
  if (!bounded(grams, 4, 5000) || !bounded(calories, 4, 8000) || !bounded(sigma, 0.05, 2.5)) return null;
  if (source !== "rgbd" && source !== "rgb") return null;
  // Physical plausibility guard: energy density must lie within [0.10, 9.2] kcal/g
  const ed = calories / grams;
  if (ed < 0.10 || ed > 9.2) return null;
  const out = {
    grams: Math.round(grams * 10) / 10,
    calories: Math.round(calories * 10) / 10,
    sigma: Math.round(sigma * 1000) / 1000,
    source,
  };
  if (bounded(sigmaGrams, 0.03, 1.5)) out.sigmaGrams = Math.round(sigmaGrams * 1000) / 1000;
  if (bounded(maskedFoodVolumeCM3, 2, 12000)) out.maskedFoodVolumeCM3 = Math.round(maskedFoodVolumeCM3);
  if (bounded(proteinGrams, 0, 500)) out.proteinGrams = Math.round(proteinGrams * 10) / 10;
  if (bounded(carbsGrams, 0, 1000)) out.carbsGrams = Math.round(carbsGrams * 10) / 10;
  if (bounded(fatGrams, 0, 500)) out.fatGrams = Math.round(fatGrams * 10) / 10;
  return out;
}

export function captureEvidence(input) {
  if (
    !["fast", "accurate", "search"].includes(input.mode) ||
    !input.image ||
    (input.selection ?? "all") !== "all" ||
    input.description ||
    input.hint ||
    input.barcode ||
    !input.cameraEvidence
  )
    return;
  const { optics, depth } = input.cameraEvidence;
  const hasMetric = validDepth(depth);
  const layers = !hasMetric && layerRows(input.cameraEvidence.layers);
  const info = layers ? { relativeDepthRows: layers } : {};
  const plane = hasMetric ? fitSupportPlane(depth) : null;
  const hiVol = hasMetric ? validHighResVolume(input.cameraEvidence.highResVolume) : null;
  const neuralPrior = validNeuralPrior(input.cameraEvidence.neuralPrior);
  const applyScene = () => {
    Object.assign(info, sceneScale(depth, plane));
    if (hiVol && hiVol.volAbove10mmCM3 >= 15) {
      info.subjectFootprintAreaCM2 = hiVol.areaCM2;
      info.subjectVolumeAbove10mmCM3 = hiVol.volAbove10mmCM3;
      info.subjectVolumeAbove15mmCM3 = hiVol.volAbove15mmCM3;
    }
    if (neuralPrior?.maskedFoodVolumeCM3 >= 3) {
      info.maskedFoodVolumeCM3 = neuralPrior.maskedFoodVolumeCM3;
    }
  };
  if (input.mode === "fast") {
    if (hasMetric) {
      applyScene();
      return { info, depth, plane, ...(neuralPrior ? { neuralPrior } : {}) };
    }
    return layers || neuralPrior ? { info, ...(neuralPrior ? { neuralPrior } : {}) } : undefined;
  }
  for (const [key, low, high] of [
    ["focalMM", 0.5, 100],
    ["equivalent35MM", 8, 600],
    ["aperture", 0.5, 32],
    ["iso", 10, 51200],
    ["exposureMS", 0.1, 2000],
  ]) {
    const value = optics?.[key];
    if (bounded(value, low, high)) info[key] = Math.round(value * 10) / 10;
  }
  if (typeof optics?.flash === "boolean") info.flash = optics.flash;
  if (!hasMetric) return Object.keys(info).length || neuralPrior ? { info, ...(neuralPrior ? { neuralPrior } : {}) } : undefined;
  const { columns: w, rows: h, fx, fy } = depth;
  info.fovDegreesXY = [fieldOfView(w, fx), fieldOfView(h, fy)];
  applyScene();
  return { info, depth, plane, ...(neuralPrior ? { neuralPrior } : {}), measure: (box) => regionScale(depth, box, plane) };
}

export const layerGuidance =
  "relativeDepthRows is a coarse 4x4 map from top left, N nearer, M middle, F farther, ? unknown. Use only to distinguish overlapping objects if consistent with the image. Perspective can cause gradients. Never infer dimensions, thickness, weight or which foods to exclude from it. Never mention it.";

export const cameraGuidance =
  "Use camera optics for image quality only. Focal length alone does not give size. Favor visible counts and labels. Never mention camera data.";

export const depthGuidance =
  "Calibrated LiDAR metric geometry is provided in camera (frameWidthHeightMM, optional subjectTableFootprintMM, subjectHeightP50P90MM, and exact 3D integrated subjectVolumeAbove10mmCM3 / subjectVolumeAbove15mmCM3 above the plate/bowl base) and visually on the 2 cm cyan grid overlay (each cyan square = 2 cm x 2 cm on the plate/table, major lines every 4 cm, yellow +X.Xcm badges = height above the table including plate/bowl base). For EACH food item: (1) measure its exact cm width and length directly on the 2 cm grid (or per-item tableFootprintMM and volumeAbove10mmCM3 / volumeAbove15mmCM3); (2) estimate its true net edible thickness H carefully from visible vertical cut walls, shadows, and elevation badges minus ~1.0–2.0 cm dish rim/base — thin flat items (toast, crackers, flat bars, thin slices, fries) are ~0.8–1.5 cm thick, whereas thick cuts, patties, stacked sandwiches, and deep bowls are 2.5–6 cm tall; (3) cross-check your total summed food cm³ against subjectVolumeAbove15mmCM3 (for thick ceramic plates/bowls) or subjectVolumeAbove10mmCM3 (for thin plates), accounting for empty plate rim and air voids (~0.40–0.50 small bone-in pieces/wings/ribs, ~0.55–0.65 irregular mounds/salads/stews, ~0.75–0.85 solid boneless cuts/patties/blocks/loaves/dense rice bowls); (4) multiply edible cm³ by true prepared density (~1.0 g/cm³ dense meats/stews/rice/tofu, ~0.7–0.85 cooked veg/potato/pasta/sushi, ~0.35–0.50 dry bread/toast/bars/sandwiches, ~0.15–0.30 leafy greens). Do not shrink large heavy dishes or stacked plates below their measured cm³ × density, and never invent unseen cheese, fillings, batter or sauces. Never mention camera, grid, ruler, or depth data.";

export const measureTool = {
  name: "measure_region",
  type: "function",
  strict: true,
  description:
    "Only when uncertain about scale, measure a tight bounding box around a specific food in the ORIGINAL photo, percent from top left. Returns rough projected box dimensions at median distance in mm, including gaps. Use as a scale check only. Perspective and tilt matter. The depth range is not thickness. Never convert a box directly to grams.",
  parameters: {
    type: "object",
    properties: Object.fromEntries(
      ["left", "top", "right", "bottom"].map((k) => [k, { type: "integer", minimum: 0, maximum: 100 }]),
    ),
    required: ["left", "top", "right", "bottom"],
    additionalProperties: false,
  },
};
