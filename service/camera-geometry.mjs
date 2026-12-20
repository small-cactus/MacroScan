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

function regionScale(grid, box) {
  const { columns: w, rows: h, fx, fy, zMM } = grid;
  const { left, top, right, bottom } = box;
  if (
    ![left, top, right, bottom].every((x) => Number.isInteger(x) && bounded(x, 0, 100)) ||
    right <= left ||
    bottom <= top
  )
    return;
  const samples = [];
  let count = 0;
  for (let y = 0; y < h; y++)
    for (let x = 0; x < w; x++) {
      const u = ((x + 0.5) * 100) / w,
        v = ((y + 0.5) * 100) / h;
      if (u < left || u >= right || v < top || v >= bottom) continue;
      count++;
      if (zMM[y * w + x]) samples.push(zMM[y * w + x]);
    }
  if (samples.length < 4 || samples.length < 0.7 * count) return;
  samples.sort((a, b) => a - b);
  const q = (p) => samples[Math.floor(samples.length * p)],
    median = q(0.5);
  return {
    regionPercent: [left, top, right, bottom],
    depthP10MedianP90MM: [q(0.1), median, q(0.9)],
    frameWidthHeightAtMedianMM: [
      Math.round((w * (right - left) * median) / (100 * fx)),
      Math.round((h * (bottom - top) * median) / (100 * fy)),
    ],
  };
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
  const layers = !depth && input.portionGrams == null && layerRows(input.cameraEvidence.layers);
  const info = layers ? { relativeDepthRows: layers } : {};
  if (input.mode === "fast") return layers ? { info } : undefined;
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
  if (!validDepth(depth)) return Object.keys(info).length ? { info } : undefined;
  const { columns: w, rows: h, fx, fy } = depth;
  info.fovDegreesXY = [fieldOfView(w, fx), fieldOfView(h, fy)];
  return { info, measure: (box) => regionScale(depth, box) };
}

export const layerGuidance =
  "relativeDepthRows is a coarse 4x4 map from top left, N nearer, M middle, F farther, ? unknown. Use only to distinguish overlapping objects if consistent with the image. Perspective can cause gradients. Never infer dimensions, thickness, weight or which foods to exclude from it. Never mention it.";

export const cameraGuidance =
  "Use camera optics for image quality only. Focal length alone does not give size. Favor visible counts and labels. Never mention camera data.";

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
