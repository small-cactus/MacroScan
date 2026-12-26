import { Buffer } from "node:buffer";
import { buildMetricOverlayPNG } from "./metric-overlay.mjs";

// A virtual path for one scan. No filesystem, URLs, executable commands or
// generative fills. Every operation starts from the original masked JPEG.
const presets = {
  original: {},
  detail: { contrast: 1.2, sharpen: 1 },
  shadows: { brightness: 1.2, gamma: 1.4 },
  highlights: { brightness: 0.8, contrast: 1.1 },
  grayscale: { saturation: 0 },
  color: { saturation: 1.35, contrast: 1.07 },
  label: { saturation: 0, contrast: 1.45, sharpen: 1.25 },
};
const coord = { type: "integer", minimum: 0, maximum: 100 };
const choice = (values) => ({ type: typeof values[0] === "string" ? "string" : "integer", enum: values });
const fields = (properties) => ({
  type: "object",
  properties,
  required: Object.keys(properties),
  additionalProperties: false,
});
const cropBox = fields({ left: coord, top: coord, right: coord, bottom: coord });
const fullBox = { left: 0, top: 0, right: 100, bottom: 100 };
const editOptions = {
  rotate: choice([0, 90, 180, 270]),
  flip: choice(["none", "horizontal", "vertical"]),
  zoom: choice([1, 2, 3]),
  preset: choice(Object.keys(presets)),
};
export function imageTool(canEdit) {
  return {
    name: "view_image",
    type: "function",
    strict: true,
    description:
      "Open the same meal.jpg again. Crop uses original percent coordinates 0–100 from top left, before any edits. Never count a close-up twice. " +
      (canEdit
        ? "Crop or use null for full frame, mirror, rotate clockwise, then magnify. Use label for print, detail for contours, shadows or highlights for lighting. Confirm colors and portion size on original. No new detail is created."
        : "Returns available overlapping phone close-ups for the requested region. Original orientation and lighting only."),
    parameters: fields({
      path: choice(["meal.jpg"]),
      crop: canEdit ? { anyOf: [cropBox, { type: "null" }] } : cropBox,
      ...(canEdit ? editOptions : {}),
    }),
  };
}

function validCrop(box) {
  if (!box || typeof box !== "object" || Object.keys(box).length !== 4) return false;
  return (
    cropBox.required.every((k) => Number.isInteger(box[k]) && box[k] >= 0 && box[k] <= 100) &&
    box.right > box.left &&
    box.bottom > box.top
  );
}

const unchanged = { rotate: 0, flip: "none", zoom: 1, preset: "original" };
export function parseView(args, canEdit) {
  if (!args || args.path !== "meal.jpg" || Object.keys(args).length !== (canEdit ? 6 : 2)) return;
  if (!(canEdit && args.crop === null) && !validCrop(args.crop)) return;
  if (canEdit && !Object.entries(editOptions).every(([key, spec]) => spec.enum.includes(args[key]))) return;
  const { rotate, flip, zoom, preset } = canEdit ? args : unchanged;
  return { ...(args.crop ?? fullBox), rotate, flip, zoom, preset };
}

async function renderView(jpeg, view, images, stopped) {
  const bytes = Buffer.from(jpeg, "base64");
  const source = () => new Response(bytes).body;
  const parsedIn = jpegDimensions(bytes);
  const { width: w, height: h } =
    parsedIn && parsedIn.width >= 32 && parsedIn.height >= 32 ? parsedIn : await images.info(source());
  if (stopped()) return;
  if (![w, h].every((n) => Number.isInteger(n) && n > 0 && n <= 4096) || w * h > 12000000) return;
  const { left, top, right, bottom, rotate, flip, zoom, preset } = view;
  const trim = {
    left: Math.floor((w * left) / 100),
    top: Math.floor((h * top) / 100),
    right: w - Math.ceil((w * right) / 100),
    bottom: h - Math.ceil((h * bottom) / 100),
  };
  let width = w - trim.left - trim.right,
    height = h - trim.top - trim.bottom;
  if (Math.min(width, height) < 16) return;
  let op = images.input(source());
  if (width !== w || height !== h) op = op.transform({ trim });
  if (flip !== "none") op = op.transform({ flip: flip === "horizontal" ? "h" : "v" });
  if (rotate % 180) [width, height] = [height, width];
  const factor = Math.min(zoom, 1536 / Math.max(width, height));
  width = Math.round(width * factor);
  height = Math.round(height * factor);
  op = op.transform({ rotate, ...presets[preset] });
  if (factor !== 1) op = op.transform({ width, height, fit: "contain" });
  const result = await op.output({ format: "image/jpeg", quality: 90 });
  if (stopped()) return;
  const response = result.response();
  if (!response.ok) return;
  const data = Buffer.from(await response.arrayBuffer());
  if (stopped() || data.length > 2100000 || data[0] !== 255 || data[1] !== 216) return;
  // Parse JPEG SOF dimensions directly (~0.005ms) for real JPEGs, falling back to images.info() on stubs.
  const parsedOut = jpegDimensions(data);
  const actual =
    parsedOut && parsedOut.width >= 16 && parsedOut.height >= 16
      ? { format: "image/jpeg", ...parsedOut }
      : await images.info(new Response(data).body);
  if (
    actual.format !== "image/jpeg" ||
    Math.abs(actual.width - width) > 1 ||
    Math.abs(actual.height - height) > 1 ||
    !Number.isFinite(actual.width + actual.height)
  )
    return;
  return data.toString("base64");
}

// Images operations already in flight cannot be recalled. Stop waiting and
// skip any remaining steps (especially a new transform after a slow info).
async function timedView(jpeg, view, images, ms, signal) {
  signal?.throwIfAborted();
  let timer, stop, finished = false;
  const limit = new Promise((resolve) => {
    stop = () => resolve(undefined);
    timer = setTimeout(stop, ms);
    signal?.addEventListener("abort", stop, { once: true });
  });
  try {
    return await Promise.race([renderView(jpeg, view, images, () => finished || signal?.aborted), limit]);
  } catch {
    // Unavailable transforms must not discard the original meal estimate.
    return;
  } finally {
    clearTimeout(timer);
    finished = true;
    signal?.removeEventListener("abort", stop);
    signal?.throwIfAborted();
  }
}

export async function photoView(input, view, images, seen, budget = { views: 1 }, signal) {
  if (!input.image || !view || budget.views <= 0) return [];
  const {
    left,
    top,
    right,
    bottom,
    rotate,
    enhance,
    flip = "none",
    zoom = 1,
    preset = enhance ? "detail" : "original",
  } = view;
  const crop = { left, top, right, bottom };
  const edit = parseView({ path: "meal.jpg", crop, rotate, flip, zoom, preset }, true);
  if (!edit) return [];
  const key = JSON.stringify(edit);
  if (seen.has(key)) return [];
  seen.add(key);
  budget.views--;
  const image = (jpeg) => ({ type: "input_image", image_url: "data:image/jpeg;base64," + jpeg, detail: "high" });
  const label = (text) => ({ type: "input_text", text: "Same meal.jpg, never another serving. " + text });
  if (images) {
    const data = await timedView(input.image, edit, images, 3000, signal);
    if (data) return [label(key), image(data)];
  }
  const result = [];
  for (const [i, tile] of (input.tiles || []).slice(0, 4).entries()) {
    const east = i % 2,
      south = i >= 2;
    if ((east ? right <= 50 : left >= 50) || (south ? bottom <= 50 : top >= 50) || seen.has(i)) continue;
    seen.add(i);
    result.push(
      label("Approximate tile only. No edits applied. " + (south ? "bottom " : "top ") + (east ? "right" : "left")),
      image(tile),
    );
  }
  return result;
}

const zoomBox = { left: 15, top: 12, right: 85, bottom: 88, rotate: 0, flip: "none", zoom: 1, preset: "original" };
export async function centerZoom(jpeg, images, seen = new Set(), mode = "fast", signal) {
  if (!jpeg || !images) return;
  const key = JSON.stringify(zoomBox);
  if (seen.has(key)) return;
  seen.add(key);
  return timedView(jpeg, zoomBox, images, mode === "fast" ? 250 : mode === "accurate" ? 450 : 700, signal);
}

// Parse JPEG SOF0..SOF3 dimensions directly in ~0.005 ms (zero Cloudflare Images IPC round-trip!),
// falling back to images.info() on non-standard or test-fixture buffers.
function jpegDimensions(bytes) {
  if (!bytes || bytes.length < 10 || bytes[0] !== 0xff || bytes[1] !== 0xd8) return null;
  let i = 2;
  while (i + 3 < bytes.length) {
    if (bytes[i] !== 0xff) break;
    while (i < bytes.length && bytes[i] === 0xff) i++;
    if (i >= bytes.length) break;
    const marker = bytes[i++];
    if (marker === 0xd9 || marker === 0xda) break; // EOI / SOS
    if (marker === 0x01 || (marker >= 0xd0 && marker <= 0xd7)) continue;
    if (i + 1 >= bytes.length) break;
    const len = (bytes[i] << 8) | bytes[i + 1];
    if (len < 2 || i + len > bytes.length) break;
    if (
      (marker >= 0xc0 && marker <= 0xc3) ||
      (marker >= 0xc5 && marker <= 0xc7) ||
      (marker >= 0xc9 && marker <= 0xcb) ||
      (marker >= 0xcd && marker <= 0xcf)
    ) {
      if (len >= 7) {
        const height = (bytes[i + 3] << 8) | bytes[i + 4];
        const width = (bytes[i + 5] << 8) | bytes[i + 6];
        if (width > 0 && height > 0) return { width, height };
      }
      break;
    }
    i += len;
  }
  return null;
}

// Render a calibrated 2 cm metric ruler + LiDAR height callout overlay composited onto
// a smart-framed view of the same photo via Cloudflare Images .draw(). Falls back cleanly
// to undefined if the binding lacks .draw() or times out.
export async function metricRulerView(jpeg, depth, plane, subjectRegion, images, mode = "fast", signal, maxSide = 800) {
  if (!jpeg || !depth || !images) return;
  const ms = mode === "fast" ? 1000 : mode === "accurate" ? 1200 : 1500;
  let timer, stop, finished = false;
  const limit = new Promise((resolve) => {
    stop = () => resolve(undefined);
    timer = setTimeout(stop, ms);
    signal?.addEventListener("abort", stop, { once: true });
  });
  const work = async () => {
    const bytes = Buffer.from(jpeg, "base64");
    const source = () => new Response(bytes).body;
    const { width: w, height: h } = jpegDimensions(bytes) ?? (await images.info(source()));
    if (finished || signal?.aborted) return;
    if (![w, h].every((n) => Number.isInteger(n) && n > 0 && n <= 4096) || w * h > 12000000) return;
    let crop = { left: 0, top: 0, right: 100, bottom: 100 };
    if (Array.isArray(subjectRegion) && subjectRegion.length === 4) {
      const [l, t, r, b] = subjectRegion;
      if ((r - l) * (b - t) < 4800 && r > l && b > t) {
        crop = {
          left: Math.max(0, l - 12),
          top: Math.max(0, t - 12),
          right: Math.min(100, r + 12),
          bottom: Math.min(100, b + 12),
        };
      }
    }
    const trim = {
      left: Math.floor((w * crop.left) / 100),
      top: Math.floor((h * crop.top) / 100),
      right: w - Math.ceil((w * crop.right) / 100),
      bottom: h - Math.ceil((h * crop.bottom) / 100),
    };
    const cw = w - trim.left - trim.right;
    const ch = h - trim.top - trim.bottom;
    if (Math.min(cw, ch) < 64) return;
    // Match exact cropped native pixels (capped at maxSide) so overlay aligns 1:1 with zero distortion.
    const scale = Math.min(1, maxSide / Math.max(cw, ch));
    const outW = Math.max(64, Math.round(cw * scale));
    const outH = Math.max(64, Math.round(ch * scale));
    const png = buildMetricOverlayPNG(outW, outH, depth, plane, crop);
    if (!png || finished || signal?.aborted) return;
    let op = images.input(source());
    if (typeof op.draw !== "function") return;
    if (cw !== w || ch !== h) op = op.transform({ trim });
    if (outW !== cw || outH !== ch) op = op.transform({ width: outW, height: outH, fit: "contain" });
    op = op.draw(images.input(new Response(png).body), { top: 0, left: 0 });
    const result = await op.output({ format: "image/jpeg", quality: 88 });
    if (finished || signal?.aborted) return;
    const response = result.response();
    if (!response.ok) return;
    const data = Buffer.from(await response.arrayBuffer());
    if (finished || signal?.aborted || data.length > 2100000 || data[0] !== 255 || data[1] !== 216) return;
    return data.toString("base64");
  };
  try {
    return await Promise.race([work(), limit]);
  } catch {
    return;
  } finally {
    clearTimeout(timer);
    finished = true;
    signal?.removeEventListener("abort", stop);
    signal?.throwIfAborted();
  }
}

// Single-tile 512px resize for cost-cut cross-family peer calls (1 OpenAI vision tile = ~255 tokens
// vs 4 tiles = ~765 tokens at 800px, cutting peer vision input cost by ~67%).
export async function compactPeerPhoto(jpeg, images, maxSide = 512, signal) {
  if (!jpeg || !images) return;
  let timer, stop, finished = false;
  const limit = new Promise((resolve) => {
    stop = () => resolve(undefined);
    timer = setTimeout(stop, 600);
    signal?.addEventListener("abort", stop, { once: true });
  });
  const work = async () => {
    const bytes = Buffer.from(jpeg, "base64");
    const source = () => new Response(bytes).body;
    const { width: w, height: h } = jpegDimensions(bytes) ?? (await images.info(source()));
    if (finished || signal?.aborted) return;
    if (![w, h].every((n) => Number.isInteger(n) && n > 0 && n <= 4096)) return;
    const scale = Math.min(1, maxSide / Math.max(w, h));
    const outW = Math.max(64, Math.round(w * scale));
    const outH = Math.max(64, Math.round(h * scale));
    const op = images.input(source()).transform({ width: outW, height: outH, fit: "contain" });
    const result = await op.output({ format: "image/jpeg", quality: 84 });
    if (finished || signal?.aborted) return;
    const response = result.response();
    if (!response.ok) return;
    const data = Buffer.from(await response.arrayBuffer());
    if (finished || signal?.aborted || data.length > 500000 || data[0] !== 255 || data[1] !== 216) return;
    return data.toString("base64");
  };
  try {
    return await Promise.race([work(), limit]);
  } catch {
    return;
  } finally {
    clearTimeout(timer);
    finished = true;
    signal?.removeEventListener("abort", stop);
    signal?.throwIfAborted();
  }
}
