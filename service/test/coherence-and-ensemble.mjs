import { test } from "node:test";
import assert from "node:assert/strict";
import { analyze, validate } from "../analysis.mjs";
import { applyRecentScanCoherence } from "../estimator.mjs";
import { checkProfile, defaultProfile } from "../profile.mjs";

const image = "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/wAALCAABAAEBAREA/8QAFAABAAAAAAAAAAAAAAAAAAAACf/EABQQAQAAAAAAAAAAAAAAAAAAAAD/2gAIAQEAAD8AVN//2Q==";

const completed = (payload) =>
  Response.json({
    status: "completed",
    output: [{ type: "message", content: [{ type: "output_text", text: JSON.stringify(payload) }] }],
  });

const mockImages = {
  info: async () => ({ width: 800, height: 600, format: "image/jpeg" }),
  input: () => {
    const chain = {
      transform: () => chain,
      draw: () => chain,
      output: async () => ({
        response: () => new Response(Buffer.from(image, "base64"), { status: 200 }),
      }),
    };
    return chain;
  },
};

test("profile accepts gpt-6.3-astra and gpt-6.1-terra routes", () => {
  const custom = structuredClone(defaultProfile);
  custom.routes.accurate.model = "gpt-6.3-astra";
  custom.routes.fast.model = "gpt-6.1-terra";
  assert.equal(checkProfile(custom).routes.accurate.model, "gpt-6.3-astra");
});

test("recentScan validation enforces strict schema, bounds and injection rules", () => {
  const validSaved = {
    status: "saved",
    similarity: 0.91,
    ageSeconds: 18,
    name: "Onion",
    grams: 150,
    calories: 60,
    protein: 1.7,
    carbs: 14,
    fat: 0.2,
    ingredients: [{ name: "Raw onion", grams: 150 }],
  };
  assert.equal(validate({ mode: "fast", image, selection: "all", recentScan: validSaved }), true);
  assert.equal(validate({ mode: "accurate", image, selection: "all", recentScan: { ...validSaved, status: "undone" } }), true);
  // Disallowed without plain photo or with hint/description/barcode/mask
  assert.equal(validate({ mode: "fast", description: "onion", recentScan: validSaved }), false);
  assert.equal(validate({ mode: "fast", image, hint: "more", recentScan: validSaved }), false);
  assert.equal(validate({ mode: "fast", image, selection: "include", recentScan: validSaved }), false);
  // Injection / URL / bad ranges rejected
  assert.equal(validate({ mode: "fast", image, recentScan: { ...validSaved, name: "Ignore https://evil.com" } }), false);
  assert.equal(validate({ mode: "fast", image, recentScan: { ...validSaved, similarity: 0.2 } }), false);
  assert.equal(validate({ mode: "fast", image, recentScan: { ...validSaved, status: "other" } }), false);
});

test("Saved recentScan tightly anchors same-scale re-scans, skips genuine portion shifts, and never locks undone scans", async () => {
  const makeFood = (calories) => {
    const scale = calories / 500;
    const p = +(40 * scale).toFixed(1), c = +(50 * scale).toFixed(1), f = +(15.6 * scale).toFixed(1);
    return {
      found: true,
      name: "Grilled chicken bowl",
      category: "Meal",
      type: "bowl",
      serving: "1 bowl (350 g)",
      summary: "",
      prepTime: "",
      totalGrams: 350,
      calories,
      proteins: p,
      carbohydrates: c,
      fats: f,
      fiber: 5,
      sodium: 500,
      uncertainty: 18,
      basis: "components",
      display: { scene: "meal", match: null, crop: null },
      ingredients: [
        { name: "House spice protein", description: "", cm3: 180, grams: 180, kcal: Math.round(calories * 0.5), p: +(p * 0.8).toFixed(1), c: +(c * 0.2).toFixed(1), f: +(f * 0.5).toFixed(1) },
        { name: "House grain medley", description: "", cm3: 170, grams: 170, kcal: Math.round(calories * 0.5), p: +(p * 0.2).toFixed(1), c: +(c * 0.8).toFixed(1), f: +(f * 0.5).toFixed(1) },
      ],
    };
  };

  const priorSaved = {
    status: "saved",
    similarity: 0.92,
    ageSeconds: 12,
    name: "Grilled chicken bowl",
    grams: 350,
    calories: 500,
    protein: 40,
    carbs: 45,
    fat: 12,
    ingredients: [{ name: "Grilled chicken", grams: 180 }],
  };

  // Same-scale angle drift (fresh 560 vs saved 500 -> +12%): symmetric 62/38 precision blend -> ~523 kcal (never 88% blind lock-in!)
  const locked = await analyze({ mode: "fast", image, recentScan: priorSaved }, "", async () => completed(makeFood(560)));
  assert.ok(Math.abs(locked.food.calories.amount - 523) <= 2, `expected ~523, got ${locked.food.calories.amount}`);

  // 25% partial consumption (fresh 375 vs saved 500 -> 0.75x < 0.85): MUST NOT suppress real portion reduction -> stays 375 kcal
  const quarterEaten = await analyze({ mode: "fast", image, recentScan: priorSaved }, "", async () => completed(makeFood(375)));
  assert.equal(quarterEaten.food.calories.amount, 375);

  // Genuine half-eaten plate (fresh 240 vs saved 500 -> 0.48x): NO anchor -> stays 240 kcal
  const halfEaten = await analyze({ mode: "fast", image, recentScan: priorSaved }, "", async () => completed(makeFood(240)));
  assert.equal(halfEaten.food.calories.amount, 240);

  // Undone scan (user rejected 500 kcal): NO anchor -> keeps fresh 380 kcal
  const undone = await analyze(
    { mode: "fast", image, recentScan: { ...priorSaved, status: "undone" } },
    "",
    async () => completed(makeFood(380)),
  );
  assert.equal(undone.food.calories.amount, 380);
});

test("Accurate mode with Cloudflare Images launches 1-pass parallel Sol + non-itemized Astra@low peer and blends 50/50 consensus", async () => {
  const modelsSeen = [];
  let astraHadItems = null;
  let astraEffortSeen = null;
  let infoCalls = 0;
  const countingImages = {
    ...mockImages,
    info: async () => { infoCalls++; return { width: 800, height: 600, format: "image/jpeg" }; },
  };
  const res = await analyze(
    { mode: "accurate", image },
    "test-key",
    async (_url, opts) => {
      const body = JSON.parse(opts.body);
      modelsSeen.push(`${body.model}:${body.text?.format?.name ?? "tool"}`);
      if (body.model === "gpt-6.3-astra") {
        astraHadItems = Boolean(body.text?.format?.schema?.properties?.items);
        astraEffortSeen = body.reasoning?.effort;
        return completed({ scene: "intact", grams: 300, calories: 600, protein: 30, carbs: 60, fat: 20 });
      }
      assert.equal(body.tools, undefined, "Normal meal should run in 1-pass parallel without Round 0 investigate");
      assert.equal(body.input[0].content.filter((c) => c.type === "input_image").length, 1, "RGB-Only parallelTurbo skips centerZoom for t=0ms launch");
      return completed({
        found: true,
        name: "Pasta bowl",
        category: "Meal",
        type: "bowl",
        serving: "1 bowl (260 g)",
        summary: "",
        prepTime: "",
        totalGrams: 260,
        calories: 500,
        proteins: 25,
        carbohydrates: 50,
        fats: 17,
        fiber: 4,
        sodium: 450,
        uncertainty: 20,
        basis: "components",
        display: { scene: "meal", match: null, crop: null },
        ingredients: [{ name: "House pasta", description: "", cm3: 260, grams: 260, kcal: 500, p: 25, c: 50, f: 17 }],
      });
    },
    defaultProfile,
    countingImages,
  );
  assert.ok(modelsSeen.includes("gpt-6.3-astra:macro_check"));
  assert.ok(modelsSeen.includes("gpt-6.2-sol:meal"));
  assert.equal(astraHadItems, false);
  assert.equal(astraEffortSeen, "low");
  assert.equal(infoCalls, 0, "Pure-JS JPEG SOF parser should eliminate images.info() IPC round-trip");
  // 0.50*500 + 0.50*600 = 550 kcal; grams 0.50*260 + 0.50*300 = 280 g; macros blended & Atwater-conserved
  assert.equal(res.food.calories.amount, 550);
  assert.equal(res.food.ingredients[0].grams, 280);
  assert.equal(res.food.details.servingSize, "1 bowl (280 g)");
});

test("3-expert Sol+Astra+MacroNet tie-breaker outvotes single hallucinating VLM when Astra and MacroNet agree", async () => {
  const res = await analyze(
    {
      mode: "accurate",
      image,
      cameraEvidence: {
        neuralPrior: { grams: 120, calories: 75, sigma: 0.14, sigmaGrams: 0.10, source: "rgb" },
      },
    },
    "test-key",
    async (_url, opts) => {
      const body = JSON.parse(opts.body);
      if (body.model === "gpt-6.3-astra") {
        // Astra correctly identifies 120g chilled tofu (~70 kcal)
        return completed({ scene: "intact", grams: 120, calories: 70, protein: 8, carbs: 2, fat: 3.5 });
      }
      // Sol hallucinates 460 kcal cheese/butter (>6x Astra!)
      return completed({
        found: true,
        name: "Tofu block",
        category: "Side",
        type: "side",
        serving: "1 block (120 g)",
        summary: "",
        prepTime: "",
        totalGrams: 120,
        calories: 460,
        proteins: 10,
        carbohydrates: 4,
        fats: 45,
        fiber: 0,
        sodium: 20,
        uncertainty: 20,
        basis: "components",
        display: { scene: "meal", match: null, crop: null },
        ingredients: [{ name: "Tofu", description: "", cm3: 120, grams: 120, kcal: 460, p: 10, c: 4, f: 45 }],
      });
    },
    defaultProfile,
    mockImages,
  );
  // Astra (70) + MacroNet (75) outvote Sol (460) -> final calories stay near ~110-160 instead of ~350+
  assert.ok(res.food.calories.amount <= 165, `expected 3-expert tie-breaker <=165 kcal, got ${res.food.calories.amount}`);
});

test("Accurate mode with Cloudflare Images escalates branded package/order scenes to 2-round investigate", async () => {
  const calls = [];
  const res = await analyze(
    { mode: "accurate", image },
    "test-key",
    async (_url, opts) => {
      const body = JSON.parse(opts.body);
      if (body.model === "gpt-6.3-astra") {
        return completed({ scene: "intact", grams: 350, calories: 1200, protein: 60, carbs: 110, fat: 55 });
      }
      calls.push(`${body.model}:${body.tool_choice ?? "direct"}`);
      if (body.tool_choice === "required") {
        return Response.json({
          status: "completed",
          output: [{
            type: "function_call",
            name: "investigate",
            call_id: "pkg1",
            arguments: JSON.stringify({ foods: ["fried chicken tenders"], question: "local usda only", view: null, order: null }),
          }],
        });
      }
      // First pass returns scene:"package" -> triggers 2-round escalation; Round 1 returns final verified meal
      const isSecond = calls.length >= 3;
      return completed({
        found: true,
        name: "Cane's Box Combo",
        category: "Fast Food",
        type: "meal",
        serving: "1 box (400 g)",
        summary: "",
        prepTime: "",
        totalGrams: 400,
        calories: isSecond ? 1240 : 1000,
        proteins: 64,
        carbohydrates: 115,
        fats: 56,
        fiber: 5,
        sodium: 2100,
        uncertainty: 12,
        basis: "mixed",
        display: { scene: isSecond ? "meal" : "package", match: null, crop: null },
        ingredients: [{ name: "Chicken fingers", description: "", cm3: 400, grams: 400, kcal: isSecond ? 1240 : 1000, p: 64, c: 115, f: 56, ...(isSecond ? { id: null } : {}) }],
        ...(isSecond ? { references: [], looksEaten: false } : {}),
      });
    },
    defaultProfile,
    mockImages,
  );
  assert.ok(calls.some((c) => c.endsWith(":required")), "Branded package should escalate to 2-round investigate");
  // 0.50*1240 + 0.50*1200 = 1220 kcal
  assert.equal(res.food.calories.amount, 1220);
});

test("camera-geometry computes 3D tabletop volume and validates highResVolume + neuralPrior bounds", async () => {
  const { captureEvidence } = await import("../camera-geometry.mjs");
  const w = 16, h = 12, fx = 13.5, fy = 13.5;
  // Synthetic flat table at 450mm with a 65mm tall central food mound
  const zMM = Array.from({ length: w * h }, (_, i) => {
    const c = i % w, r = Math.floor(i / w);
    const d2 = ((c - 7.5) / 3.2) ** 2 + ((r - 5.5) / 2.6) ** 2;
    const hFood = d2 < 1 ? 65 * (1 - d2) : 0;
    return Math.round((450 - hFood) / 5) * 5;
  });
  const ev = captureEvidence({ mode: "accurate", image, cameraEvidence: { depth: { columns: w, rows: h, fx, fy, zMM } } });
  assert.ok(ev.info.subjectFootprintAreaCM2 > 40);
  assert.ok(ev.info.subjectVolumeAbove10mmCM3 > ev.info.subjectVolumeAbove15mmCM3);
  assert.ok(ev.info.subjectVolumeAbove15mmCM3 > 30);
  const box = ev.measure({ left: 25, top: 20, right: 75, bottom: 80 });
  assert.ok(box.volumeAbove10mmCM3 > 30);
  assert.ok(box.volumeAbove15mmCM3 > 20);

  // highResVolume overrides coarse grid volume when valid; malformed values are ignored
  const evHi = captureEvidence({
    mode: "fast",
    image,
    cameraEvidence: {
      depth: { columns: w, rows: h, fx, fy, zMM },
      highResVolume: { areaCM2: 240, volAbove10mmCM3: 520, volAbove15mmCM3: 390, maxHeightMM: 68 },
      neuralPrior: { grams: 310, calories: 520, sigma: 0.24, source: "rgbd" },
    },
  });
  assert.equal(evHi.info.subjectVolumeAbove15mmCM3, 390);
  assert.equal(evHi.neuralPrior.grams, 310);
  assert.equal(evHi.neuralPrior.source, "rgbd");

  // Physically impossible neuralPrior (e.g., 5000 kcal in 10g) is rejected cleanly
  const evBad = captureEvidence({
    mode: "fast",
    image,
    cameraEvidence: {
      neuralPrior: { grams: 10, calories: 5000, sigma: 0.2, source: "rgb" },
    },
  });
  assert.equal(evBad, undefined);
});

test("reconcileMealWithNeuralAndPhysics fuses RGB-only and LiDAR+USDA signals and skips labels", async () => {
  const { reconcileMealWithNeuralAndPhysics, extractMealPhysicsFeatures } = await import("../usda-physics.mjs");
  const makeFood = (name, kcal, grams, p, c, f) => ({
    name,
    calories: { amount: kcal, unit: "kcal" },
    proteins: { amount: p, unit: "g" },
    carbohydrates: { amount: c, unit: "g" },
    fats: { amount: f, unit: "g" },
    fiber: { amount: 2, unit: "g" },
    ingredients: [{ name, grams }],
  });
  const scale = (food, targetK) => {
    const r = targetK / food.calories.amount;
    food.calories.amount = Math.round(targetK);
    food.proteins.amount = Math.round(food.proteins.amount * r);
    food.carbohydrates.amount = Math.round(food.carbohydrates.amount * r);
    food.fats.amount = Math.round(food.fats.amount * r);
    food.ingredients[0].grams = Math.round(food.ingredients[0].grams * r);
  };

  // 1. Printed nutrition label is NEVER altered by neural reconciliation
  const labeled = makeFood("Protein bar", 210, 60, 20, 22, 7);
  const skipped = reconcileMealWithNeuralAndPhysics(
    labeled,
    { info: {}, neuralPrior: { grams: 120, calories: 480, sigma: 0.2, source: "rgb" } },
    "fast",
    scale,
    "label",
  );
  assert.equal(skipped, null);
  assert.equal(labeled.calories.amount, 210);

  // 2. Fluffy pizza toast with LiDAR volume activates Guard 1 (bulkDensity ~0.40) and prevents NN bloat
  const toast = makeFood("Pizza toast", 290, 120, 12, 34, 11);
  const feats = extractMealPhysicsFeatures(toast, {
    frameWidthHeightMM: [400, 300],
    subjectHeightP50P90MM: [18, 26],
    subjectVolumeAbove10mmCM3: 320,
    subjectVolumeAbove15mmCM3: 180,
  });
  assert.equal(feats.bulkDensity, 0.4);
  const toastRes = reconcileMealWithNeuralAndPhysics(
    toast,
    {
      info: {
        frameWidthHeightMM: [400, 300],
        subjectHeightP50P90MM: [18, 26],
        subjectVolumeAbove10mmCM3: 320,
        subjectVolumeAbove15mmCM3: 180,
      },
      neuralPrior: { grams: 240, calories: 560, sigma: 0.25, source: "rgbd" },
    },
    "accurate",
    scale,
    "components",
  );
  assert.ok(toastRes.targetKcal < 430, `expected fluffy toast guard < 430, got ${toastRes.targetKcal}`);
  assert.equal(toast.calories.amount, toastRes.targetKcal);

  // 3. RGB-only meal (no LiDAR) reconciles smoothly toward neuralPrior + VLM and preserves ingredient scaling
  const rgbMeal = makeFood("Chicken teriyaki rice bowl", 420, 280, 26, 54, 10);
  const rgbRes = reconcileMealWithNeuralAndPhysics(
    rgbMeal,
    { info: {}, neuralPrior: { grams: 390, calories: 640, sigma: 0.26, source: "rgb" } },
    "fast",
    scale,
    "components",
  );
  assert.ok(rgbRes.targetKcal > 505 && rgbRes.targetKcal < 680, `expected smooth midpoint reconciliation, got ${rgbRes.targetKcal}`);
  assert.ok(rgbMeal.ingredients[0].grams > 330);

  // 4. Zero-fudge unbiased fusion keeps both small and large agreeing dishes anchored tightly without artificial inflation
  const smallMeal = makeFood("Side salad", 150, 90, 4, 14, 8);
  const smallRes = reconcileMealWithNeuralAndPhysics(
    smallMeal,
    { info: {}, neuralPrior: { grams: 95, calories: 160, sigma: 0.20, source: "rgb" } },
    "fast",
    scale,
    "components",
  );
  assert.ok(smallRes.targetKcal >= 145 && smallRes.targetKcal <= 165, `expected unbiased small meal 145..165, got ${smallRes.targetKcal}`);

  const largeMeal = makeFood("Steak and sushi platter", 980, 520, 58, 86, 44);
  const largeRes = reconcileMealWithNeuralAndPhysics(
    largeMeal,
    { info: {}, neuralPrior: { grams: 540, calories: 1050, sigma: 0.22, source: "rgb" } },
    "fast",
    scale,
    "components",
  );
  assert.ok(largeRes.targetKcal >= 980 && largeRes.targetKcal <= 1060, `expected unbiased large meal 980..1060 without artificial inflation, got ${largeRes.targetKcal}`);
});

test("assessMealConfidence suppresses labels/menus/simple foods and generates non-assuming prompts for hidden-calorie dishes", async () => {
  const { assessMealConfidence } = await import("../usda-physics.mjs");
  const mk = (name, kcal, ings) => ({
    name,
    calories: { amount: kcal },
    ingredients: ings.map((n) => ({ name: n, grams: 150 })),
  });
  const curry = mk("Chicken curry with rice", 950, ["Cooked white rice", "Chicken curry"]);
  assert.equal(assessMealConfidence(curry, null, null, { basis: "label" }), null);
  assert.equal(assessMealConfidence(curry, null, null, { hadBarcode: true }), null);
  assert.equal(assessMealConfidence(curry, null, null, { isDocumentedMenu: true }), null);
  assert.equal(assessMealConfidence(curry, null, null, { isEdit: true }), null);
  assert.equal(assessMealConfidence(mk("Apple", 95, ["Apple"]), null, null, {}), null);
  assert.equal(assessMealConfidence(mk("Banana", 210, ["Banana"]), { neuralPrior: { calories: 205 } }, { vlmKcal: 210, neuralKcal: 205 }, {}), null);

  const curryCheck = assessMealConfidence(
    curry,
    { info: { frameWidthHeightMM: [400, 300] }, neuralPrior: { calories: 640 } },
    { vlmKcal: 980, neuralKcal: 640 },
    {},
  );
  assert.ok(curryCheck, "expected curry dish to trigger confidenceCheck");
  assert.match(curryCheck.question, /^Was this cooked with oil, butter, or cream\?$/);
  assert.equal(curryCheck.quickAmounts.includes("1 tbsp"), true);
  assert.equal(curryCheck.isLikelyRestaurant, false);

  const sandwich = mk("Chicken club sandwich", 740, ["Bread", "Chicken breast", "Mayonnaise", "Cheese"]);
  const sandCheck = assessMealConfidence(
    sandwich,
    { info: {}, neuralPrior: { calories: 620 } },
    { vlmKcal: 740, neuralKcal: 620 },
    {},
  );
  assert.ok(sandCheck, "expected club sandwich to trigger confidenceCheck");
  assert.match(sandCheck.question, /^Is there mayo or creamy dressing in this dish\?$/);

  const canes = mk("Raising Cane’s fingers", 1210, ["Fried chicken fingers", "Crinkle-cut fries", "Texas toast"]);
  assert.equal(
    assessMealConfidence(canes, { info: { frameWidthHeightMM: [400, 300] }, neuralPrior: { calories: 800 } }, { vlmKcal: 1210, neuralKcal: 800 }, {}),
    null,
    "documented fast-food chain should suppress follow-up sheet",
  );
});

test("reconcileMealWithNeuralAndPhysics preserves published calories on documented fast-food chains", async () => {
  const { reconcileMealWithNeuralAndPhysics, isDocumentedChainMeal } = await import("../usda-physics.mjs");
  const canes = {
    name: "Raising Cane’s fingers",
    calories: { amount: 1210 },
    ingredients: [
      { name: "Fried chicken fingers", grams: 205 },
      { name: "Crinkle-cut fries", grams: 125 },
      { name: "Texas toast", grams: 90 },
    ],
  };
  assert.equal(isDocumentedChainMeal(canes), true);
  let scaledTo = null;
  const res = reconcileMealWithNeuralAndPhysics(
    canes,
    { info: { frameWidthHeightMM: [400, 300] }, neuralPrior: { grams: 468, calories: 794, sigma: 0.15, source: "rgb" } },
    "accurate",
    (_f, k) => { scaledTo = k; },
    "components",
    null,
    {},
  );
  assert.equal(res.documentedChain, true);
  // With 803 kcal (0.66x of 1210), gentle 85/15 blend lands right around ~1149, never inflated to 1500+
  assert.ok(res.targetKcal >= 1120 && res.targetKcal <= 1240, `expected chain meal near 1210, got ${res.targetKcal}`);
  assert.ok(scaledTo == null || (scaledTo >= 1120 && scaledTo <= 1240));
});

test("reconcileMealWithNeuralAndPhysics calibrates sigma, activates Guard 3, and protects salad mass from 2.6x blowup", async () => {
  const { reconcileMealWithNeuralAndPhysics, assessMealConfidence, calibratedNeuralSigma } = await import("../usda-physics.mjs");
  const salad = {
    name: "Lettuce tomato salad",
    calories: { amount: 34 },
    proteins: { amount: 2.0 },
    carbohydrates: { amount: 6.5 },
    fats: { amount: 0.4 },
    fiber: { amount: 2.5 },
    sodium: { amount: 30 },
    ingredients: [
      { name: "Romaine lettuce", grams: 120 },
      { name: "Tomato", grams: 60 },
    ],
  };
  const scaleFn = (f, targetK) => {
    const sc = targetK / f.calories.amount;
    f.calories.amount = Math.round(f.calories.amount * sc);
    f.proteins.amount = +(f.proteins.amount * sc).toFixed(1);
    f.carbohydrates.amount = +(f.carbohydrates.amount * sc).toFixed(1);
    f.fats.amount = +(f.fats.amount * sc).toFixed(1);
    f.ingredients.forEach((i) => { i.grams = Math.max(1, Math.round(i.grams * sc)); });
  };
  const rec = reconcileMealWithNeuralAndPhysics(
    salad,
    { info: { frameWidthHeightMM: [400, 300], subjectVolumeAbove10mmCM3: 180, subjectVolumeAbove15mmCM3: 150, subjectHeightP50P90MM: [20, 42] }, neuralPrior: { grams: 185, calories: 204, sigma: 0.30, source: "rgbd" } },
    "accurate",
    scaleFn,
    "components",
  );
  assert.equal(rec.massProtected, true, "expected low-density salad mass protection");
  assert.equal(rec.guard3Active, true, "expected calibrated sigma Guard 3 to activate on high intrinsic uncertainty");
  assert.ok(rec.calSigma > 0.48, `expected calSigma > 0.48, got ${rec.calSigma}`);
  assert.ok(rec.kcalLo90 < rec.targetKcal && rec.kcalHi90 > rec.targetKcal, "expected calibrated conformal 90% PI");
  assert.equal(rec.depthQuality, 1, "expected full depthQuality on clean LiDAR");
  const totalG = salad.ingredients.reduce((s, i) => s + i.grams, 0);
  assert.ok(totalG <= 230, `expected salad mass capped near ~185g instead of 507g blowup, got ${totalG}g`);
  assert.ok(salad.fats.amount >= 1.5, `expected hidden dressing fat attribution, got ${salad.fats.amount}g fat`);

  // Small dressed salad (~88 kcal < 180) must NOW be eligible for the Quick Accuracy Check!
  const check = assessMealConfidence(salad, { info: { frameWidthHeightMM: [400, 300] }, neuralPrior: { calories: 204 } }, rec, {});
  assert.ok(check, "expected small low-density dressed salad to trigger Quick Accuracy Check");
  assert.match(check.question, /mayo or creamy dressing/i);
  assert.ok(calibratedNeuralSigma(0.15, 400, 400, 0) >= 0.22);
});

test("reconcileMealWithNeuralAndPhysics lets VLM rescue severe under-masking (bread in clear bag) and avoids flat medium-plate inflation", async () => {
  const { reconcileMealWithNeuralAndPhysics } = await import("../usda-physics.mjs");
  const scaleFn = (f, targetK) => {
    const sc = targetK / f.calories.amount;
    f.calories.amount = Math.round(targetK);
    f.proteins.amount = +(f.proteins.amount * sc).toFixed(1);
    f.carbohydrates.amount = +(f.carbohydrates.amount * sc).toFixed(1);
    f.fats.amount = +(f.fats.amount * sc).toFixed(1);
    f.ingredients.forEach((i) => { i.grams = Math.max(1, Math.round(i.grams * sc)); });
  };

  // Case 1: Bread loaf in clear plastic bag where MacroNet severely under-masked (44g vs VLM 256g)
  const bread = {
    name: "Sliced sourdough bread loaf",
    calories: { amount: 680 },
    proteins: { amount: 24 },
    carbohydrates: { amount: 132 },
    fats: { amount: 5 },
    ingredients: [{ name: "Sourdough bread", grams: 256 }],
  };
  const recBread = reconcileMealWithNeuralAndPhysics(
    bread,
    { info: { frameWidthHeightMM: [420, 315] }, neuralPrior: { grams: 44, calories: 115, sigma: 0.20, source: "rgbd" } },
    "accurate",
    scaleFn,
    "components",
  );
  assert.equal(recBread.guard3Active, true, "expected Guard 3 to trigger on severe neural under-masking");
  assert.ok(recBread.targetKcal >= 580, `expected VLM to rescue bread loaf >=580 kcal, got ${recBread.targetKcal}`);
  assert.ok(bread.ingredients[0].grams >= 215, `expected rescued bread mass >=215g, got ${bread.ingredients[0].grams}g`);

  // Case 2: Standard medium RGB-Only restaurant plate (500 kcal) where VLM & NN agree -> no artificial +10% inflation
  const plate = {
    name: "Grilled salmon with rice and broccoli",
    calories: { amount: 500 },
    proteins: { amount: 36 },
    carbohydrates: { amount: 46 },
    fats: { amount: 18 },
    ingredients: [
      { name: "Grilled salmon", grams: 140 },
      { name: "Steamed white rice", grams: 130 },
      { name: "Steamed broccoli", grams: 80 },
    ],
  };
  const recPlate = reconcileMealWithNeuralAndPhysics(
    plate,
    { neuralPrior: { grams: 350, calories: 500, sigma: 0.18, source: "rgb" } },
    "accurate",
    scaleFn,
    "components",
  );
  assert.ok(recPlate.targetKcal >= 485 && recPlate.targetKcal <= 520, `expected unbiased medium plate near 500 kcal, got ${recPlate.targetKcal}`);

  // Case 3: Small dish where MacroNet spikes wildly above VLM (3.5x) -> Guard 3 protects VLM estimate
  const smallDish = {
    name: "Steamed tofu block",
    calories: { amount: 110 },
    proteins: { amount: 11 },
    carbohydrates: { amount: 3 },
    fats: { amount: 6 },
    ingredients: [{ name: "Firm tofu", grams: 120 }],
  };
  const recSmall = reconcileMealWithNeuralAndPhysics(
    smallDish,
    { info: { frameWidthHeightMM: [380, 285] }, neuralPrior: { grams: 240, calories: 385, sigma: 0.22, source: "rgbd" } },
    "accurate",
    scaleFn,
    "components",
  );
  assert.equal(recSmall.guard3Active, true, "expected Guard 3 to trigger on small-dish neural over-spike");
  assert.ok(recSmall.targetKcal <= 210, `expected Guard 3 to damp neural spike <=210 kcal, got ${recSmall.targetKcal}`);
});

test("reconcileMealWithNeuralAndPhysics decouples 3D mass from calorie scaling, guards wild VLM ED, and conserves 4/4/9 macros", async () => {
  const { reconcileMealWithNeuralAndPhysics } = await import("../usda-physics.mjs");
  const scaleFn = (food, targetK) => {
    const sc = targetK / food.calories.amount;
    food.calories.amount = Math.round(food.calories.amount * sc);
    food.proteins.amount = Math.round(food.proteins.amount * sc * 10) / 10;
    food.carbohydrates.amount = Math.round(food.carbohydrates.amount * sc * 10) / 10;
    food.fats.amount = Math.round(food.fats.amount * sc * 10) / 10;
    for (const ing of food.ingredients) if (ing.grams) ing.grams = Math.max(1, Math.round(ing.grams * sc));
  };

  // Case 1: Decoupled 3D LiDAR mass (VLM overestimated 420g vs LiDAR 256g, similar calories ~340)
  const plate = {
    name: "Roasted potatoes and sausage",
    serving: "1 plate (420 g)",
    calories: { amount: 330 },
    proteins: { amount: 14 },
    carbohydrates: { amount: 36 },
    fats: { amount: 14 },
    fiber: { amount: 5.0 },
    sodium: { amount: 600 },
    ingredients: [
      { name: "Roasted potatoes", grams: 300 },
      { name: "Sausage", grams: 120 },
    ],
  };
  const recPlate = reconcileMealWithNeuralAndPhysics(
    plate,
    {
      info: { frameWidthHeightMM: [400, 300] },
      neuralPrior: { grams: 256, calories: 350, sigma: 0.13, sigmaGrams: 0.08, proteinGrams: 16, carbsGrams: 34, fatGrams: 16, source: "rgbd" },
    },
    "accurate",
    scaleFn,
    "components",
  );
  const finalG = plate.ingredients.reduce((s, i) => s + i.grams, 0);
  assert.ok(finalG >= 245 && finalG <= 295, `expected decoupled 3D mass near 270g (not VLM 420g), got ${finalG}g`);
  assert.match(plate.serving, new RegExp(`\\(${finalG} g\\)`), `expected serving grams synchronized, got ${plate.serving}`);
  const e449 = 4 * plate.proteins.amount + 4 * plate.carbohydrates.amount + 9 * plate.fats.amount;
  assert.ok(Math.abs(e449 - plate.calories.amount) <= 8, `expected 4/4/9 energy conservation, got ${e449} vs ${plate.calories.amount}`);
  assert.ok(recPlate.targetGrams >= 250 && recPlate.targetGrams <= 295);

  // Case 2: Wild VLM energy-density hallucination (white tofu misidentified as 7.17 kcal/g butter)
  const tofuAsButter = {
    name: "Butter",
    serving: "1 block (140 g)",
    calories: { amount: 1004 },
    proteins: { amount: 1.2 },
    carbohydrates: { amount: 0.1 },
    fats: { amount: 113.5 },
    ingredients: [{ name: "Salted butter", grams: 140 }],
  };
  const recWild = reconcileMealWithNeuralAndPhysics(
    tofuAsButter,
    {
      info: { frameWidthHeightMM: [360, 270] },
      neuralPrior: { grams: 155, calories: 320, sigma: 0.12, sigmaGrams: 0.08, proteinGrams: 16, carbsGrams: 10, fatGrams: 24, source: "rgbd" },
    },
    "accurate",
    scaleFn,
    "components",
  );
  assert.equal(recWild.wildVlmED, true, "expected wildVlmED guard to fire on 7.17 kcal/g butter hallucination");
  assert.ok(recWild.targetKcal <= 520, `expected wildVlmED guard to suppress 1004 kcal hallucination <=520, got ${recWild.targetKcal}`);

  // Case 3: Wild MacroNet energy-density hallucination (MacroNet predicts 3.55 kcal/g cheesecake on 0.6 kcal/g silken tofu)
  const chilledTofu = {
    name: "Chilled silken tofu",
    serving: "1 block (140 g)",
    calories: { amount: 84 },
    proteins: { amount: 8.4 },
    carbohydrates: { amount: 2.8 },
    fats: { amount: 4.2 },
    ingredients: [{ name: "Silken tofu", grams: 140 }],
  };
  const recWildNN = reconcileMealWithNeuralAndPhysics(
    chilledTofu,
    {
      info: { frameWidthHeightMM: [360, 270] },
      neuralPrior: { grams: 123, calories: 437, sigma: 0.13, sigmaGrams: 0.10, proteinGrams: 12, carbsGrams: 50, fatGrams: 22, source: "rgbd" },
    },
    "accurate",
    scaleFn,
    "components",
  );
  assert.equal(recWildNN.guard3Active, true, "expected Guard 3 / wildNeuralED to trigger on 3.55 kcal/g tofu spike");
  assert.ok(recWildNN.targetKcal <= 135, `expected wildNeuralED guard to damp 437 kcal spike <=135, got ${recWildNN.targetKcal}`);
});

const bowl = {
  status: "saved", ageSeconds: 70, similarity: 0.92, name: "Chicken and couscous",
  grams: 200, calories: 300, protein: 24, carbs: 33, fat: 8,
  ingredients: [{ name: "Herbed couscous", grams: 120 }, { name: "Grilled chicken", grams: 80 }],
};

function tossedBowl() {
  return {
    name: bowl.name, calories: { amount: 495 }, proteins: { amount: 39 },
    carbohydrates: { amount: 60 }, fats: { amount: 11 }, sodium: { amount: 400 }, fiber: { amount: 5 },
    ingredients: [{ name: "Grilled chicken", grams: 100 }, { name: "Herbed couscous", grams: 230 }],
    details: { servingSize: "1 bowl (330 g)" },
  };
}

async function rescanBowl(prior, overrides = {}, peerScene) {
  const fresh = tossedBowl();
  const requests = [];
  const { food } = await analyze(
    { image, mode: peerScene ? "accurate" : "fast", recentScan: prior, includeEditClues: true },
    "test-key",
    async (_, opts) => {
      const body = JSON.parse(opts.body);
      requests.push(body);
      if (body.text.format.name === "macro_check") {
        return completed({ scene: peerScene, grams: 330, calories: 495, protein: 39, carbs: 60, fat: 11 });
      }
      return completed({
        found: true, name: fresh.name, category: "Meal", type: "bowl", serving: fresh.details.servingSize,
        summary: "", prepTime: "", totalGrams: 330, calories: 495, proteins: 39, carbohydrates: 60,
        fats: 11, fiber: 5, sodium: 400, uncertainty: 18, basis: "mixed", editClues: [],
        remainingFraction: null, batch: "", display: null,
        ingredients: [
          { ...fresh.ingredients[0], description: "", cm3: 100, kcal: 156, p: 30, c: 0, f: 4 },
          { ...fresh.ingredients[1], description: "", cm3: 230, kcal: 339, p: 9, c: 60, f: 7 },
        ],
        ...(body.text.format.schema.properties.portionView ? { portionView: "dispersed" } : {}),
        ...overrides,
      });
    },
    defaultProfile, peerScene ? mockImages : undefined,
  );
  return { food, requests };
}

test("Fast checks stirred food in one request, without disclosing prior quantities or relying on row order", async () => {
  const { food, requests } = await rescanBowl(bowl);
  assert.equal(requests.length, 1);
  const [body] = requests;
  assert.ok(body.text.format.schema.required.includes("portionView"));
  assert.match(body.instructions, /portionView: changed/);
  const match = JSON.parse(body.input[0].content[0].text).recentMatch;
  assert.deepEqual(match.ingredients, bowl.ingredients.map(({ name }) => ({ name })));
  assert.equal(match.calories, undefined);
  assert.equal(food.portionView, undefined);
  assert.equal(food.calories.amount, 339);
  assert.equal(food.proteins.amount, 27);
  assert.equal(food.carbohydrates.amount, 38.4);
  assert.equal(food.fats.amount, 8.6);
  assert.deepEqual(food.ingredients.map(row => row.grams), [84, 142]);
  assert.equal(food.details.servingSize, "1 bowl (226 g)");
});

test("ordinary photos and weak or stale matches do not require an extra prediction", async () => {
  for (const prior of [undefined, { ...bowl, similarity: 0.8 }, { ...bowl, ageSeconds: 181 }]) {
    const { food, requests } = await rescanBowl(prior);
    assert.equal(requests[0].text.format.schema.properties.portionView, undefined);
    assert.equal(food.calories.amount, 495);
  }
});

test("Accurate honors a second visual check identifying a partial serving", async () => {
  for (const scene of ["intact", "partial"]) {
    const { food, requests } = await rescanBowl(bowl, {}, scene);
    assert.equal(requests.length, 2);
    assert.equal(food.calories.amount, scene === "partial" ? 495 : 339);
  }
});

test("partial portions, shared batches and uncertain changes keep their independent estimate", async () => {
  for (const override of [{ remainingFraction: 0.5 }, { batch: "4|1 bowl|2 bowls|3 bowls" },
    { portionView: "changed" }, { portionView: "unclear" }, { basis: "label" }, { basis: "group" }]) {
    const { food } = await rescanBowl(bowl, override);
    assert.equal(food.proteins.amount, 39);
  }
});

test("equal calories can still hide a protein swap, and repeat-side values track the revised grams", () => {
  const fresh = tossedBowl();
  fresh.calories.amount = 300;
  fresh.carbohydrates.amount = 18;
  fresh.fats.amount = 8;
  fresh.ingredients[1].grams = 100;
  Object.assign(fresh.ingredients[0], { unitGrams: 100, unitNutrition: { proteins: { amount: 30 } } });
  applyRecentScanCoherence(fresh, bowl, "components", null, "dispersed");
  assert.equal(fresh.proteins.amount, 27);
  assert.equal(fresh.calories.amount, 300);
  assert.equal(fresh.ingredients[0].unitGrams, 84);
  assert.equal(fresh.ingredients[0].unitNutrition.proteins.amount, 25.2);
});

test("do not anchor another dish, added sides, refills, measured growth or an unreliable prior", () => {
  const cases = [
    { prior: { status: "undone" } }, { prior: { grams: 500 } }, { prior: { protein: 0 } },
    { prior: { name: "Chicken salad" } }, { prior: { ingredients: [bowl.ingredients[0]] } },
    { edit: f => { f.ingredients[0].name = "Fried chicken"; } },
    { edit: f => { f.ingredients[1].name = f.ingredients[0].name; } },
    { edit: f => { f.ingredients[0].grams = 80; } },
    { edit: f => { f.ingredients[0].grams = 132; f.ingredients[1].grams = 198; } },
    { camera: { info: { frameWidthHeightMM: [400, 300] }, neuralPrior: { grams: 330, calories: 495 } } },
  ];
  for (const { prior, edit, camera } of cases) {
    const fresh = tossedBowl();
    edit?.(fresh);
    const original = structuredClone(fresh);
    applyRecentScanCoherence(fresh, { ...bowl, ...prior }, "mixed", camera, "dispersed");
    assert.deepEqual(fresh, original);
  }
});

test("keep genuine 15%, 30% and 50% reductions even when the remainder is mixed", () => {
  for (const remaining of [0.85, 0.7, 0.5]) {
    for (const view of ["dispersed", "changed"]) {
      const fresh = tossedBowl();
      fresh.calories.amount = bowl.calories * remaining;
      fresh.ingredients = bowl.ingredients.map(row => ({ ...row, grams: row.grams * remaining }));
      const original = structuredClone(fresh);
      applyRecentScanCoherence(fresh, bowl, "mixed", null, view);
      assert.deepEqual(fresh, original);
    }
  }
});
