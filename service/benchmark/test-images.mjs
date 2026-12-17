// Optional real-pixel test. Run with Node 22 and sharp in NODE_PATH.
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { photoView, parseView, imageTool } from "../image-tools.mjs";
import { localImages } from "./local-images.mjs";
const sharp = createRequire(import.meta.url)("sharp");
const images = localImages(sharp);
// Four distinguishable regions in an asymmetric frame catch origin, rotation,
// crop order and mirror mistakes that dimension checks alone can't detect.
const pixels = Buffer.alloc(320 * 240 * 3);
for (let y = 0; y < 240; y++)
  for (let x = 0; x < 320; x++) {
    const k = 3 * (y * 320 + x);
    pixels[k] = x < 160 ? 190 : 20;
    pixels[k + 1] = y < 120 ? 150 : 10;
    pixels[k + 2] = 60;
  }
const original = await sharp(pixels, { raw: { width: 320, height: 240, channels: 3 } })
  .jpeg({ quality: 98 })
  .toBuffer();
const image = original.toString("base64");
const open = async (edit) => {
  const view = parseView(
    { path: "meal.jpg", crop: null, rotate: 0, zoom: 1, flip: "none", preset: "original", ...edit },
    true,
  );
  const result = await photoView({ image }, view, images, new Set());
  assert.equal(result.length, 2);
  const jpeg = Buffer.from(result[1].image_url.split(",")[1], "base64");
  return sharp(jpeg).raw().toBuffer({ resolveWithObject: true });
};
const rgb = ({ data, info }, x = 15, y = 15) => [
  ...data.subarray(3 * (y * info.width + x), 3 * (y * info.width + x) + 3),
];
const colors = [
  [190, 150, 60],
  [20, 150, 60],
  [190, 10, 60],
  [20, 10, 60],
];
let n = 0;
for (const rotate of [0, 90, 180, 270])
  for (const flip of ["none", "horizontal", "vertical"])
    for (const zoom of [1, 2, 3]) {
      const out = await open({ crop: { left: 25, top: 25, right: 75, bottom: 75 }, rotate, flip, zoom });
      assert.equal(out.info.width, (rotate % 180 ? 120 : 160) * zoom);
      assert.equal(out.info.height, (rotate % 180 ? 160 : 120) * zoom);
      const corner = [0, 2, 3, 1][rotate / 90] ^ ["none", "horizontal", "vertical"].indexOf(flip);
      assert.ok(rgb(out).every((v, i) => Math.abs(v - colors[corner][i]) < 8));
      n++;
    }
const base = await open({});
for (const preset of imageTool(true).parameters.properties.preset.enum) {
  const out = await open({ preset });
  if (preset !== "original") assert.ok(!base.data.equals(out.data), preset);
  if (["label", "grayscale"].includes(preset)) assert.ok(Math.max(...rgb(out)) - Math.min(...rgb(out)) < 4);
  n++;
}
assert.ok(original.equals(Buffer.from(image, "base64")));
console.log(n, "pixel checks passed");
