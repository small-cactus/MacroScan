const denials = new Set(), resumed = new Set();
// Own the server and test subprocess together. The host exists only in a disposable copy.
import { gunzipSync } from "node:zlib";
import { createServer } from "node:http";
import { readFileSync, writeFileSync, realpathSync } from "node:fs";
import { spawn } from "node:child_process";

import { once } from "node:events";
import { setTimeout as sleep } from "node:timers/promises";
import { validPreview, previewEdit } from "../service/edit-preview.mjs";
import { captureEvidence } from "../service/camera-geometry.mjs";
import { journalCopy } from "../service/meal-copy.mjs";

if (
  !process.env.TEST_WORKSPACE ||
  realpathSync(process.env.TEST_WORKSPACE) !== process.cwd() ||
  !process.env.TEST_APP_ID?.startsWith("local.review.Checks-")
)
  throw Error("Disposable host required");
const file = "MacroScan/Services/MacroScanAPI.swift";
const source = readFileSync(file, "utf8");
if (
  source.includes(".workers.dev") ||
  !source.includes("http://127.0.0.1:1") ||
  !source.includes(process.env.TEST_APP_ID)
)
  throw Error("Test isolation failed");

// Exercise the shipping modules with synthetic provider responses.
const candidate = await import("../service/analysis.mjs");
const expired = new Set();
// Exercise a real out-of-order response even if local image preparation takes
// longer than the simulated delay. The paired test is the only caller.
const firstReply = Promise.withResolvers();

const rows = [
  { name: "**Grilled salmon**", description: "Grilled salmon, 135g, cooked.", grams: 135 },
  { name: "white rice", description: "1 cup, cooked", grams: 160 },
  { name: "Avocado", description: "~ 45g", grams: 45 },
];

function estimate(data, scenario) {
  const half = data.hint === "half portion" || data.hint === "Change the prior serving (546 kcal). Scale to 0.5x the prior total once, then apply any ingredient changes.";
  const food = journalCopy({
    name: half ? "Half salmon bowl" : scenario === "slow" ? "Late meal" : "Salmon bowl",
    serving: half ? "½ bowl (170 g)" : "1 bowl (340 g)",
    summary: "Estimated based on the provided photo. Assumed a cup of cooked rice.",
    ingredients: half ? rows.map((i) => ({ ...i, grams: i.grams / 2, description: "" })) : rows,
  });
  const amount = (n) => ({ amount: half ? n / 2 : n, marginOfErrorPercent: 12 });
  return {
    food: {
      name: food.name,
      ingredients: food.ingredients,
      calories: amount(546),
      proteins: amount(36),
      carbohydrates: amount(59),
      fats: amount(19),
      fiber: amount(7),
      sodium: amount(366),
      details: {
        servingSize: food.serving,
        summary: food.summary,
        editClues: data.image && data.includeEditClues ? ["Rice under salmon: full cup vs half"] : undefined,
        sources: [{ title: "USDA · Rice", url: "https://fdc.nal.usda.gov/food-details/168878/nutrients" }],
      },
    },
    looksEaten: scenario === "eaten",
    tools: data.mode === "fast" ? [] : ["lookup_foods", "web_search"],
  };
}

async function serve(req, res) {
  const reply = (obj, code = 200) => {
    res.writeHead(code, { "Content-Type": "application/json", "Cache-Control": "no-store" });
    res.end(JSON.stringify(obj));
  };
  if (req.method !== "POST") return reply({}, 405);
  const chunks = [];
  for await (const chunk of req) chunks.push(chunk);
  const body = Buffer.concat(chunks);
  const data = JSON.parse(req.headers["content-encoding"] === "gzip" ? gunzipSync(body) : body);
  if (req.url === "/metrics") {
    if (req.headers.authorization || req.headers.cookie || req.headers["user-agent"] !== "UsageCounts/1" ||
        Object.keys(data).sort().join() !== "batch,build,channel,counts" ||
        !data.counts || !(data.counts.launch || data.counts.camera || data.counts["note.applied.swap"])) return reply({}, 400);
    res.writeHead(204); return res.end();
  }
  if (req.url === "/session") return reply({ token: "local-" + crypto.randomUUID() });
  if (!req.headers.authorization?.startsWith("Bearer local-")) return reply({ error: "sign_in" }, 401);
  if (req.url === "/usage") return reply({ scans: denials.delete(req.headers.authorization) ? 3 : 0, day: new Date().toISOString().slice(0, 10) });
  if (req.url === "/delete") return reply({ deleted: true });
  if (req.url === "/edit-preview") {
    if (data.component) {
      if (!validPreview(data) || data.image || data.note !== (data.component.remove ? "remove" : "add") || data.prior.ingredients.length ||
          data.suggestions.length || Object.keys(data.nutrients).length) return reply({}, 400);
      const calories = await previewEdit(data, "offline", () => { throw Error("Expected food table"); });
      return reply({calories});
    }
    if (data.note !== "Brown rice") return reply({calories: null});
    if (!data.image?.startsWith("/9j/") || data.prior?.mealCalories !== 546 || data.nutrients?.protein !== 36 ||
        data.prior.editClues?.length !== 1 || data.portion !== 0.5 || data.suggestions?.length !== 2 ||
        !data.suggestions[0].selected || data.suggestions[1].selected) return reply({},400);
    return reply({calories: 240});
  }
  if (req.url === "/edit-suggestions") {
    if (data.name === "Salmon bowl" && data.editClues?.[0] !== "Rice under salmon: full cup vs half") return reply({}, 400);
    if (data.image || data.hint || data.assumption !== "Assumed a cup of cooked rice." || !Array.isArray(data.ingredients)) return reply({}, 400);
    await sleep(350);
    if (data.name === "Salmon bowl" && (data.mealCalories !== 546 || data.ingredientGrams?.[0] !== 135)) return reply({}, 400);
    const suggestions = [
      {text: "I skipped the avocado", calorieDelta: -72},
      {text: "I had half the rice", calorieDelta: -104},
    ];
    return reply({ questions: suggestions.map(s => s.text), suggestions });
  }
  if (req.url !== "/scan") return reply({}, 404);

  if (candidate && !candidate.validate(data)) return reply({ error: "invalid_input" }, 400);
  if (data.hint === "finish first") res.once("finish", firstReply.resolve);
  if (data.hint === "finish last") {
    await Promise.race([firstReply.promise, sleep(8000, null, { ref: false })]);
  }
  const scenario = data.hint === "finish last" ? "slow" : data.hint || data.description;
  if (data.useSavedPortion || data.componentGrams ||
      scenario === "160 g rice white long grain cooked, 70 g avocado raw all") {
    if (data.useSavedPortion && Object.keys(data).some(k => !["mode","selection","useSavedPortion","transaction"].includes(k)))
      return reply({}, 400);
    if (data.componentGrams === 122 && data.description === "White rice") {
      // An older endpoint ignores the component request and sends a full dish.
      return reply(estimate(data, "legacy"));
    }
    if (data.componentGrams && (data.image || data.hint || !["White rice","Grapes","Scrambled eggs","Avocado","Olive oil"].includes(data.description)))
      return reply({}, 400);
    const result = await candidate.analyze(data, "offline", () => { throw Error("Unexpected model call"); });
    res.writeHead(200, { "Content-Type": "application/x-ndjson" });
    return res.end(JSON.stringify({result}) + "\n");
  }
  if (scenario === "unclear" || scenario === "Mystery dish") {
    if (!data.canClarify) return reply({}, 400);
    return reply({food:null, question:"Which dish did you mean?"});
  }
  if (scenario === "check home defaults" && data.homeDefaults?.join() !== "noOil") return reply({},400);
  if (scenario === "beta proof") {
    if (data.testFlightAppTransaction !== "fixture-only" || data.transaction !== undefined)
      return reply({ error: "testflight_unavailable" }, 403);
  } else if (data.testFlightAppTransaction !== undefined) {
    return reply({ error: "unexpected_beta_proof" }, 403);
  }
  if (scenario === "contract" && candidate) {
    const result = await candidate.analyze(data, "offline", async (url, options) => {
      if (url !== "https://api.openai.com/v1/responses") throw Error("Unexpected service");
      const body = JSON.parse(options.body);
      if (
        body.store !== false ||
        !data.image ||
        body.input[0]?.content?.[1]?.image_url !== "data:image/jpeg;base64," + data.image
      )
        throw Error("Photo not passed through");
      const meal = {
        found: true,
        name: "Salmon bowl",
        serving: "1 bowl (340 g)",
        basis: "mixed",
        ingredients: rows,
        summary: "Assumed a cup of cooked rice.",
        looksEaten: false,
        calories: 546,
        proteins: 36,
        carbohydrates: 59,
        fats: 19,
        fiber: 7,
        sodium: 366,
        uncertainty: 12,
        references: [],
      };
      return Response.json({
        status: "completed",
        output: [{ type: "message", content: [{ type: "output_text", text: JSON.stringify(meal) }] }],
      });
    });
    return reply(result);
  }
  if (scenario === "renew" && !expired.size) {
    expired.add(req.headers.authorization);
    return reply({ error: "sign_in" }, 401);
  }
  if (expired.has(req.headers.authorization)) return reply({ error: "sign_in" }, 401);
  if (scenario?.startsWith("locked-photo") && !resumed.has(scenario)) {
    denials.add(req.headers.authorization);
    resumed.add(scenario);
    return reply({error:"upgrade"},402);
  }
  if (scenario === "reject") return reply({ error: "busy" }, 429);
  if (scenario === "Brown rice instead" && !resumed.has(scenario)) {
    resumed.add(scenario);
    return reply({ error: "busy" }, 429);
  }
  if (scenario === "nofood") return reply({ food: null });
  if (scenario === "slow" || scenario === "wait for edit") await sleep(data.hint === "wait for edit" ? 6500 : 750);
  if (scenario === "half portion" && !data.description?.includes("340 g"))
    return reply({ error: "invalid_input" }, 400);
  if (data.selection !== "all" && !data.image) return reply({ error: "invalid_input" }, 400);
  // The app sends one photo. Detailed modes request crops on the server.
  if (data.tiles !== undefined)
    return reply({ error: "invalid_input" }, 400);
  if (data.barcode && data.barcode !== "4006381333931") return reply({ error: "invalid_input" }, 400);
  const stream = req.headers.accept === "application/x-ndjson";
  if (!stream || req.headers["x-scan-title"] !== "1" || req.headers["x-scan-labels"] !== undefined) return reply({ error: "invalid_input" }, 400);
  const result = estimate(data, scenario);
  if (req.headers["x-scan-receipt"] === "1") {
    result.scanReceipt = {version: 2, durationMS: 141, calls: [{
      durationMS: 128, outputs: [{text: '{"grams":93.1250}'}],
    }]};
  }
  if (data.image && !scenario && !data.barcode && data.selection === "all" && data.mode === "fast") {
    result.confidenceCheck = { ingredient: "cooking oil or butter", isLikelyRestaurant: true };
    result.menuCrop = [20, 25, 80, 75];
    result.orderScreenshot = true;
  }
  if (data.cameraEvidence) {
    const camera = captureEvidence(data);
    const hasOptics = Boolean(camera && Object.keys(camera.info).length > 0);
    if (!camera || (hasOptics && data.mode !== "fast" && camera.info.focalMM !== 6.9) ||
        /FixtureSecret|GPS|SerialNumber/.test(JSON.stringify(data.cameraEvidence)))
      return reply({ error: "invalid_input" }, 400);
    if (camera.measure || camera.depth) result.food.name = "Depth received";
    else if (camera.info.relativeDepthRows) result.food.name = "Layers received";
    else if (hasOptics) result.food.name = "Optics received";
    if (req.headers["x-scan-debug"] === "1") {
      const box = camera.measure ? camera.measure({ left: 22, top: 20, right: 78, bottom: 78 }) : null;
      result.depthDebug = {
        fovDegreesXY: camera.info.fovDegreesXY ?? null,
        relativeDepthUsed: Boolean(camera.info.relativeDepthRows),
        depthToolOffered: Boolean(camera.measure),
        measuredRegions: box ? [{
          regionPercent: box.regionPercent,
          depthP10MedianP90MM: box.depthP10MedianP90MM,
          frameWidthHeightAtMedianMM: box.frameWidthHeightAtMedianMM,
          ...(box.surfaceSpansMM ? { surfaceSpansMM: box.surfaceSpansMM } : {}),
        }] : [],
        visualCheck: data.mode !== "fast" ? { scene: "intact", grams: 350, calories: 560, protein: 38, carbs: 60, fat: 18 } : null,
      };
    }
  }
  if (data.hint === "Change the prior serving (546 kcal). Scale to 0.5x the prior total once, then apply any ingredient changes. I skipped the avocado. Brown rice" &&
      data.description?.includes("Prior total 546 kcal") && data.image) {
    result.food.name = "Salmon with brown rice";
    result.food.calories.amount = 240;
  }
  if (scenario === "Brown rice instead" && data.image && data.description?.includes("Prior total 546 kcal")) {
    resumed.delete(scenario);
    result.food.name = "Brown rice bowl";
    result.food.calories.amount = 559;
  }
  if (req.headers["x-scan-tutorial"] === "1" && req.headers["x-scan-request"]) result.tutorialGift = true;
  if (scenario === "bad nutrients") result.food.calories.amount = -10;
  if (scenario === "huge") result.food.calories.amount = 1e100;
  if (scenario === "missing") delete result.food.fats;
  if (scenario === "disconnect") return res.destroy();
  if (!stream || scenario === "legacy") return reply(result);
  res.writeHead(200, { "Content-Type": "application/x-ndjson; charset=utf-8", "Cache-Control": "no-store" });
  const stages = data.mode === "fast" ? [] : ["inspect", "usda", "future-tool", "web", "web", "compare", "portions"];
  for (const stage of stages) {
    if (res.destroyed) return;
    res.write(JSON.stringify({ stage }) + "\n");
    await sleep(scenario === "visible" ? 550 : 12);
  }
  if (scenario === "salmon with rice" && !resumed.has(req.headers["x-scan-request"])) {
    resumed.add(req.headers["x-scan-request"]);
    await sleep(14000, null, { ref: false });
    if (res.destroyed) return;
  }
  if (scenario === "title") {
    // A stale server may still send a label. The dish title must survive it.
    res.write(JSON.stringify({ label: "Rice" }) + "\n");
    const title = Buffer.from(JSON.stringify({title:"鮭ごはん"}) + "\n");
    res.write(title.subarray(0, title.indexOf("鮭") + 1));
    await sleep(15);
    res.write(title.subarray(title.indexOf("鮭") + 1));
    await sleep(450);
  }
  if (scenario === "incomplete") return res.end();
  if (scenario === "malformed") return res.end("{bad}\n");
  if (scenario === "busy") return res.end('{"error":"busy","scanReceipt":{"calls":[{"httpStatus":429,"durationMS":82}]}}\n');
  // Deliberately split an event and a multi-byte code point across writes.
  const packet = Buffer.from(JSON.stringify({ result }) + "\n");
  const cut = packet.indexOf("·") + 1;
  res.write(packet.subarray(0, cut));
  await sleep(10);
  res.end(packet.subarray(cut));
}
const server = createServer((req, res) => serve(req, res).catch(() => res.destroy()));
server.listen(0, "127.0.0.1");
await once(server, "listening");
writeFileSync(file, source.replace("http://127.0.0.1:1", "http://127.0.0.1:" + server.address().port));
try {
  const child = spawn("xcodebuild", process.argv.slice(2), { stdio: "inherit" });
  for (const signal of ["SIGINT", "SIGTERM"]) process.once(signal, () => child.kill(signal));
  const [code] = await once(child, "exit");
  process.exitCode = code ?? 1;
} finally {
  server.close();
  server.closeAllConnections();
  writeFileSync(file, source);
}
