import { test } from "node:test";
import assert from "node:assert/strict";
import { analyze, validate } from "../analysis.mjs";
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

  // Same-scale angle drift (fresh 560 vs saved 500 -> +12%): tight 88% lock -> ~507 kcal
  const locked = await analyze({ mode: "fast", image, recentScan: priorSaved }, "", async () => completed(makeFood(560)));
  assert.ok(Math.abs(locked.food.calories.amount - 507) <= 2, `expected ~507, got ${locked.food.calories.amount}`);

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

test("Accurate mode with Cloudflare Images launches cost-cut Astra peer in parallel and blends 50/50 consensus", async () => {
  const modelsSeen = [];
  const res = await analyze(
    { mode: "accurate", image },
    "test-key",
    async (_url, opts) => {
      const body = JSON.parse(opts.body);
      modelsSeen.push(`${body.model}:${body.text?.format?.name ?? "tool"}`);
      if (body.model === "gpt-6.3-astra") {
        return completed({ scene: "intact", items: [{ name: "Pasta", cm3: 300, grams: 300, kcal: 600, p: 30, c: 60, f: 20 }], grams: 300, calories: 600, protein: 30, carbs: 60, fat: 20 });
      }
      if (body.tool_choice === "required") {
        return Response.json({
          status: "completed",
          output: [{
            type: "function_call",
            name: "investigate",
            call_id: "c1",
            arguments: JSON.stringify({ foods: ["pasta"], question: "local usda only", view: null, order: null }),
          }],
        });
      }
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
        ingredients: [{ name: "House pasta", description: "", cm3: 260, grams: 260, kcal: 500, p: 25, c: 50, f: 17, id: null }],
        references: [],
        looksEaten: false,
      });
    },
    defaultProfile,
    mockImages,
  );
  assert.ok(modelsSeen.includes("gpt-6.3-astra:macro_check"));
  assert.ok(modelsSeen.includes("gpt-6.2-sol:meal"));
  // 0.50*500 + 0.50*600 = 550 kcal
  assert.equal(res.food.calories.amount, 550);
});
