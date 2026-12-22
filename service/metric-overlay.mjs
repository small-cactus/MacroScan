import { Buffer } from "node:buffer";
import { deflateSync } from "node:zlib";

// Crisp 5x7 bitmap font for metric ruler digits and unit markers.
const FONT = {
  "0": [0x0e, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0e],
  "1": [0x04, 0x0c, 0x04, 0x04, 0x04, 0x04, 0x0e],
  "2": [0x0e, 0x11, 0x01, 0x06, 0x08, 0x10, 0x1f],
  "3": [0x0e, 0x11, 0x01, 0x06, 0x01, 0x11, 0x0e],
  "4": [0x02, 0x06, 0x0a, 0x12, 0x1f, 0x02, 0x02],
  "5": [0x1f, 0x10, 0x1e, 0x01, 0x01, 0x11, 0x0e],
  "6": [0x06, 0x08, 0x10, 0x1e, 0x11, 0x11, 0x0e],
  "7": [0x1f, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08],
  "8": [0x0e, 0x11, 0x11, 0x0e, 0x11, 0x11, 0x0e],
  "9": [0x0e, 0x11, 0x11, 0x0f, 0x01, 0x02, 0x0c],
  ".": [0x00, 0x00, 0x00, 0x00, 0x00, 0x0c, 0x0c],
  "+": [0x00, 0x04, 0x04, 0x1f, 0x04, 0x04, 0x00],
  "c": [0x00, 0x00, 0x0e, 0x10, 0x10, 0x11, 0x0e],
  "m": [0x00, 0x00, 0x1a, 0x15, 0x15, 0x15, 0x15],
  "h": [0x10, 0x10, 0x16, 0x19, 0x11, 0x11, 0x11],
  "=": [0x00, 0x00, 0x1f, 0x00, 0x1f, 0x00, 0x00],
  " ": [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
};

const CRC_TABLE = (() => {
  const t = new Uint32Array(256);
  for (let i = 0; i < 256; i++) {
    let c = i;
    for (let k = 0; k < 8; k++) c = (c & 1) ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
    t[i] = c >>> 0;
  }
  return t;
})();

function crc32(buf) {
  let c = 0xffffffff;
  for (let i = 0; i < buf.length; i++) c = CRC_TABLE[(c ^ buf[i]) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}

function pngChunk(type, data) {
  const len = Buffer.alloc(4);
  len.writeUInt32BE(data.length, 0);
  const t = Buffer.from(type, "ascii");
  const body = Buffer.concat([t, data]);
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(crc32(body), 0);
  return Buffer.concat([len, body, crc]);
}

export function encodeRGBA(width, height, rgba) {
  const stride = width * 4;
  const raw = Buffer.allocUnsafe(height * (stride + 1));
  for (let y = 0; y < height; y++) {
    const rowOff = y * (stride + 1);
    raw[rowOff] = 0; // filter None
    rgba.copy(raw, rowOff + 1, y * stride, (y + 1) * stride);
  }
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(width, 0);
  ihdr.writeUInt32BE(height, 4);
  ihdr[8] = 8; // bit depth
  ihdr[9] = 6; // RGBA
  const idat = deflateSync(raw, { level: 1 });
  return Buffer.concat([
    Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]),
    pngChunk("IHDR", ihdr),
    pngChunk("IDAT", idat),
    pngChunk("IEND", Buffer.alloc(0)),
  ]);
}

function createCanvas(w, h) {
  const buf = Buffer.alloc(w * h * 4);
  const blend = (x, y, r, g, b, a) => {
    const ix = Math.round(x), iy = Math.round(y);
    if (ix < 0 || ix >= w || iy < 0 || iy >= h || a <= 0) return;
    const idx = (iy * w + ix) * 4;
    const sa = a / 255;
    const da = buf[idx + 3] / 255;
    const outA = sa + da * (1 - sa);
    if (outA <= 0) return;
    buf[idx] = Math.round((r * sa + buf[idx] * da * (1 - sa)) / outA);
    buf[idx + 1] = Math.round((g * sa + buf[idx + 1] * da * (1 - sa)) / outA);
    buf[idx + 2] = Math.round((b * sa + buf[idx + 2] * da * (1 - sa)) / outA);
    buf[idx + 3] = Math.round(outA * 255);
  };
  const rect = (x0, y0, rw, rh, r, g, b, a) => {
    const ix0 = Math.max(0, Math.floor(x0)), iy0 = Math.max(0, Math.floor(y0));
    const ix1 = Math.min(w, Math.ceil(x0 + rw)), iy1 = Math.min(h, Math.ceil(y0 + rh));
    for (let y = iy0; y < iy1; y++) for (let x = ix0; x < ix1; x++) blend(x, y, r, g, b, a);
  };
  const line = (x0, y0, x1, y1, r, g, b, a, thick = 1) => {
    const dx = x1 - x0, dy = y1 - y0;
    const steps = Math.max(Math.abs(dx), Math.abs(dy), 1);
    const half = (thick - 1) / 2;
    for (let i = 0; i <= steps; i++) {
      const cx = x0 + (dx * i) / steps;
      const cy = y0 + (dy * i) / steps;
      if (thick <= 1) {
        blend(cx, cy, r, g, b, a);
      } else {
        for (let oy = -half; oy <= half; oy++) {
          for (let ox = -half; ox <= half; ox++) blend(cx + ox, cy + oy, r, g, b, a);
        }
      }
    }
  };
  const text = (str, x0, y0, scale, r, g, b, a) => {
    let cx = Math.round(x0);
    for (const ch of str) {
      const glyph = FONT[ch];
      if (glyph) {
        for (let row = 0; row < 7; row++) {
          const bits = glyph[row];
          for (let col = 0; col < 5; col++) {
            if (bits & (1 << (4 - col))) {
              rect(cx + col * scale, y0 + row * scale, scale, scale, r, g, b, a);
            }
          }
        }
      }
      cx += 6 * scale;
    }
  };
  const pill = (str, cx, cy, scale, fg, bg) => {
    const tw = str.length * 6 * scale - scale;
    const th = 7 * scale;
    const padX = Math.max(3, scale * 2);
    const padY = Math.max(2, scale);
    const bx = Math.max(2, Math.min(w - tw - padX * 2 - 2, Math.round(cx - tw / 2 - padX)));
    const by = Math.max(2, Math.min(h - th - padY * 2 - 2, Math.round(cy - th / 2 - padY)));
    rect(bx, by, tw + padX * 2, th + padY * 2, bg[0], bg[1], bg[2], bg[3]);
    text(str, bx + padX, by + padY, scale, fg[0], fg[1], fg[2], fg[3]);
    return { x0: bx, y0: by, x1: bx + tw + padX * 2, y1: by + th + padY * 2 };
  };
  return { buf, blend, rect, line, text, pill };
}

// Render a transparent RGBA PNG metric ruler + 2 cm grid + LiDAR height callout overlay
// aligned 1:1 with the given full or cropped photo rectangle (percent 0..100).
export function buildMetricOverlayPNG(width, height, depthGrid, planeInfo, crop = { left: 0, top: 0, right: 100, bottom: 100 }) {
  if (!depthGrid || width < 64 || height < 64) return null;
  const { columns: gw, rows: gh, fx, fy, zMM } = depthGrid;
  const canvas = createCanvas(width, height);
  const scale = Math.max(1, Math.min(2, Math.round(Math.min(width, height) / 360)));

  // Map normalized original image coords (uPct 0..100, vPct 0..100) -> overlay pixel coords
  const cropW = crop.right - crop.left;
  const cropH = crop.bottom - crop.top;
  if (cropW <= 0 || cropH <= 0) return null;
  const pctToPx = (uPct, vPct) => [
    ((uPct - crop.left) / cropW) * width,
    ((vPct - crop.top) / cropH) * height,
  ];
  const rayToPx = (rx, ry) => {
    const uPct = ((rx * fx + gw / 2) / gw) * 100;
    const vPct = ((ry * fy + gh / 2) / gh) * 100;
    return pctToPx(uPct, vPct);
  };

  // Compute center depth inside the cropped region
  const zs = [];
  for (let r = 0; r < gh; r++) {
    const vp = ((r + 0.5) / gh) * 100;
    if (vp < crop.top || vp > crop.bottom) continue;
    for (let c = 0; c < gw; c++) {
      const up = ((c + 0.5) / gw) * 100;
      if (up < crop.left || up > crop.right) continue;
      const z = zMM[r * gw + c];
      if (z > 0) zs.push(z);
    }
  }
  if (!zs.length) return null;
  zs.sort((a, b) => a - b);
  const centerZ = zs[Math.floor(zs.length / 2)];

  const rulerH = 7 * scale + 6;
  const rulerW = 18 * scale + 6;
  // Semi-transparent top & left ruler strips
  canvas.rect(0, 0, width, rulerH, 0, 0, 0, 140);
  canvas.rect(0, rulerH, rulerW, height - rulerH, 0, 0, 0, 140);

  if (planeInfo && planeInfo.tiltDeg >= 12) {
    // Perspective-calibrated 2 cm x 2 cm grid projected directly onto the fitted table plane!
    const { a, b, c, norm } = planeInfo;
    const nx = a / norm, ny = b / norm, nz = c / norm;
    // Build orthonormal basis (ex roughly +X right, ey roughly +Y down on table)
    const ex0 = [1 - nx * nx, -nx * ny, -nx * nz];
    const exL = Math.hypot(...ex0) || 1;
    const ex = ex0.map((v) => v / exL);
    const ey = [ny * ex[2] - nz * ex[1], nz * ex[0] - nx * ex[2], nx * ex[1] - ny * ex[0]];
    // Ensure ey points downwards (+Y in camera image)
    if (ey[1] < 0) { ey[0] = -ey[0]; ey[1] = -ey[1]; ey[2] = -ey[2]; }

    // Anchor origin on the table plane at the center of the crop
    const crx = (((crop.left + crop.right) / 200) * gw - gw / 2) / fx;
    const cry = (((crop.top + crop.bottom) / 200) * gh - gh / 2) / fy;
    const denom0 = a * crx + b * cry + c;
    if (denom0 > 1e-6) {
      const z0 = 1 / denom0;
      const P0 = [crx * z0, cry * z0, z0];
      const project3D = (uMM, vMM) => {
        const X = P0[0] + uMM * ex[0] + vMM * ey[0];
        const Y = P0[1] + uMM * ex[1] + vMM * ey[1];
        const Z = P0[2] + uMM * ex[2] + vMM * ey[2];
        if (Z < 80) return null;
        return rayToPx(X / Z, Y / Z);
      };
      // Draw 2 cm grid lines spanning +/- 26 cm around center on table plane
      const maxCM = 26;
      const stepCM = 2;
      for (let uCM = -maxCM; uCM <= maxCM; uCM += stepCM) {
        const major = uCM % 4 === 0;
        const alpha = major ? 95 : 42;
        let prev = null;
        for (let vCM = -maxCM; vCM <= maxCM; vCM += 2) {
          const pt = project3D(uCM * 10, vCM * 10);
          if (pt && prev &&
              Math.max(pt[0], prev[0]) >= rulerW && Math.min(pt[0], prev[0]) <= width &&
              Math.max(pt[1], prev[1]) >= rulerH && Math.min(pt[1], prev[1]) <= height) {
            if (major) canvas.line(prev[0] + 1, prev[1] + 1, pt[0] + 1, pt[1] + 1, 0, 0, 0, 55, 1);
            canvas.line(prev[0], prev[1], pt[0], pt[1], 0, 245, 255, alpha, 1);
          }
          prev = pt;
        }
      }
      for (let vCM = -maxCM; vCM <= maxCM; vCM += stepCM) {
        const major = vCM % 4 === 0;
        const alpha = major ? 95 : 42;
        let prev = null;
        for (let uCM = -maxCM; uCM <= maxCM; uCM += 2) {
          const pt = project3D(uCM * 10, vCM * 10);
          if (pt && prev &&
              Math.max(pt[0], prev[0]) >= rulerW && Math.min(pt[0], prev[0]) <= width &&
              Math.max(pt[1], prev[1]) >= rulerH && Math.min(pt[1], prev[1]) <= height) {
            if (major) canvas.line(prev[0] + 1, prev[1] + 1, pt[0] + 1, pt[1] + 1, 0, 0, 0, 55, 1);
            canvas.line(prev[0], prev[1], pt[0], pt[1], 0, 245, 255, alpha, 1);
          }
          prev = pt;
        }
      }
      // Label top & left ruler ticks at the table center-row / center-col intersections
      // Top ruler: measure distance across center horizontal line (vCM = 0)
      let zeroU = null;
      const topTicks = [];
      for (let uCM = -maxCM; uCM <= maxCM; uCM += 2) {
        const pt = project3D(uCM * 10, 0);
        if (pt && pt[0] >= rulerW + 6 && pt[0] <= width - 14) {
          if (zeroU === null) zeroU = uCM;
          topTicks.push({ x: pt[0], cm: uCM - zeroU });
        }
      }
      for (const t of topTicks) {
        const major = t.cm % 4 === 0;
        canvas.line(t.x, rulerH - (major ? 6 : 3), t.x, rulerH, 0, 255, 255, 220, 1);
        if (major) canvas.text(String(t.cm), t.x - (t.cm >= 10 ? 5 * scale : 2 * scale), 3, scale, 255, 255, 255, 240);
      }
      // Left ruler: measure distance along center vertical line (uCM = 0)
      let zeroV = null;
      const leftTicks = [];
      for (let vCM = -maxCM; vCM <= maxCM; vCM += 2) {
        const pt = project3D(0, vCM * 10);
        if (pt && pt[1] >= rulerH + 6 && pt[1] <= height - 10) {
          if (zeroV === null) zeroV = vCM;
          leftTicks.push({ y: pt[1], cm: vCM - zeroV });
        }
      }
      for (const t of leftTicks) {
        const major = t.cm % 4 === 0;
        canvas.line(rulerW - (major ? 6 : 3), t.y, rulerW, t.y, 0, 255, 255, 220, 1);
        if (major) canvas.text(String(t.cm), 3, t.y - 3 * scale, scale, 255, 255, 255, 240);
      }
    }
  } else {
    // Orthographic 2 cm x 2 cm grid calibrated at centerZ (overhead / flat table scenes)
    const cropWidthMM = ((cropW / 100) * gw * centerZ) / fx;
    const cropHeightMM = ((cropH / 100) * gh * centerZ) / fy;
    const pxPerCMX = (width * 10) / cropWidthMM;
    const pxPerCMY = (height * 10) / cropHeightMM;
    const maxCMX = Math.floor(cropWidthMM / 10);
    const maxCMY = Math.floor(cropHeightMM / 10);
    for (let cm = 2; cm <= maxCMX; cm += 2) {
      const x = Math.round(cm * pxPerCMX);
      if (x < rulerW || x >= width) continue;
      const major = cm % 4 === 0;
      if (major) canvas.line(x + 1, rulerH, x + 1, height, 0, 0, 0, 50, 1);
      canvas.line(x, rulerH, x, height, 0, 245, 255, major ? 95 : 42, 1);
      canvas.line(x, rulerH - (major ? 6 : 3), x, rulerH, 0, 255, 255, 220, 1);
      if (major && x < width - 16) canvas.text(String(cm), x - (cm >= 10 ? 5 * scale : 2 * scale), 3, scale, 255, 255, 255, 240);
    }
    for (let cm = 2; cm <= maxCMY; cm += 2) {
      const y = Math.round(cm * pxPerCMY);
      if (y < rulerH || y >= height) continue;
      const major = cm % 4 === 0;
      if (major) canvas.line(rulerW, y + 1, width, y + 1, 0, 0, 0, 50, 1);
      canvas.line(rulerW, y, width, y, 0, 245, 255, major ? 95 : 42, 1);
      canvas.line(rulerW - (major ? 6 : 3), y, rulerW, y, 0, 255, 255, 220, 1);
      if (major && y < height - 10) canvas.text(String(cm), 3, y - 3 * scale, scale, 255, 255, 255, 240);
    }
  }

  // Unit corner label "cm"
  canvas.text("cm", 3, 3, scale, 0, 255, 255, 245);

  // Prominent calibrated 10 cm (or 5 cm if close-up) reference bar at bottom-left
  const cropWidthMM = ((cropW / 100) * gw * centerZ) / fx;
  const pxPerCM = (width * 10) / cropWidthMM;
  const barCM = pxPerCM * 10 <= width * 0.5 ? 10 : 5;
  const barPx = Math.round(pxPerCM * barCM);
  if (barPx >= 24 && barPx <= width - rulerW - 20) {
    const bx0 = rulerW + 10;
    const by0 = height - 14 - 7 * scale;
    canvas.rect(bx0 - 5, by0 - 4, barPx + 10, 7 * scale + 14, 0, 0, 0, 175);
    canvas.rect(bx0, by0 + 7 * scale + 3, barPx, 3, 0, 255, 255, 255);
    canvas.rect(bx0, by0 + 7 * scale, 2, 7, 0, 255, 255, 255);
    canvas.rect(bx0 + barPx - 2, by0 + 7 * scale, 2, 7, 0, 255, 255, 255);
    const lbl = `${barCM}cm`;
    canvas.text(lbl, bx0 + Math.round((barPx - lbl.length * 6 * scale) / 2), by0, scale, 255, 255, 255, 255);
  }

  // Draw crisp 3D LiDAR elevation badges ("h=3.4cm") at distinct local peaks when support plane exists
  if (planeInfo?.heights?.length) {
    const peaks = [];
    for (let r = 1; r < gh - 1; r++) {
      for (let c = 1; c < gw - 1; c++) {
        const hMM = planeInfo.heights[r * gw + c];
        if (hMM < 16) continue;
        // Prefer local maxima in 3x3 neighborhood (or significant plateau cells)
        let isLocalMax = true;
        for (let dr = -1; dr <= 1 && isLocalMax; dr++) {
          for (let dc = -1; dc <= 1; dc++) {
            if (!dr && !dc) continue;
            if (planeInfo.heights[(r + dr) * gw + (c + dc)] > hMM + 2) isLocalMax = false;
          }
        }
        if (!isLocalMax) continue;
        const uPct = ((c + 0.5) / gw) * 100;
        const vPct = ((r + 0.5) / gh) * 100;
        if (uPct < crop.left + 4 || uPct > crop.right - 4 || vPct < crop.top + 6 || vPct > crop.bottom - 6) continue;
        const [px, py] = pctToPx(uPct, vPct);
        peaks.push({ px, py, hMM });
      }
    }
    peaks.sort((a, b) => b.hMM - a.hMM);
    const placed = [];
    const minDist = Math.max(46, Math.round(width * 0.1));
    for (const pk of peaks) {
      if (placed.length >= 5) break;
      if (placed.some((p) => Math.hypot(p.px - pk.px, p.py - pk.py) < minDist)) continue;
      placed.push(pk);
      const label = `+${(pk.hMM / 10).toFixed(1)}cm`;
      const fg = pk.hMM >= 45 ? [255, 190, 90, 255] : [255, 240, 120, 255];
      // Offset badge cleanly away from the food surface with a thin leader line so texture stays unobstructed
      const dx = pk.px < width * 0.5 ? -Math.round(width * 0.08) : Math.round(width * 0.08);
      const dy = -Math.max(28, Math.round(height * 0.09));
      const lx = Math.max(rulerW + 34, Math.min(width - 38, pk.px + dx));
      const ly = Math.max(rulerH + 14, pk.py + dy);
      canvas.line(pk.px, pk.py, lx, ly + 4 * scale, 0, 0, 0, 170, 2);
      canvas.line(pk.px, pk.py, lx, ly + 4 * scale, fg[0], fg[1], fg[2], 220, 1);
      canvas.rect(pk.px - 2, pk.py - 2, 5, 5, 0, 0, 0, 210);
      canvas.rect(pk.px - 1, pk.py - 1, 3, 3, fg[0], fg[1], fg[2], 255);
      canvas.pill(label, lx, ly, scale, fg, [0, 0, 0, 195]);
    }
  }

  return encodeRGBA(width, height, canvas.buf);
}
