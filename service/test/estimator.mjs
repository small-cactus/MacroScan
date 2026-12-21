import { captureEvidence } from "../camera-geometry.mjs";
import test from "node:test";
import assert from "node:assert/strict";
import { analyze, packaged } from "../analysis.mjs";
import { staples } from "../estimator.mjs";
import { estimate, limits } from "../estimator.mjs";
import { photoView, parseView, imageTool } from "../image-tools.mjs";

const banana = [173944, "Bananas, raw", 89, 1.09, 22.84, 0.33, 2.6, 1];
const nutrients = ["calories", "proteins", "carbohydrates", "fats", "fiber", "sodium"];
const deps = {
  validate: () => true,
  directions: { all: "All", include: "Masked meal only" },
  lookup: (q) => (/banana/.test(q) ? [banana] : []),
  portionTool: { type: "function", name: "scale_portions" },
  scalePortions: ({ portions }, records) => ({
    totals: Object.fromEntries(
      nutrients.map((n, i) => [n, portions.reduce((sum, p) => sum + (records.get(p.id)[i + 2] * p.grams) / 100, 0)]),
    ),
    ids: portions.map((p) => p.id),
  }),
  formatResult: (d, refs) =>
    d.found ? { food: { ...d, sources: d.references.map((id) => refs.get(id)).filter(Boolean) } } : { food: null },
};
const route = { model: "fixture", effort: "medium", maxOutput: 3400 };
const profile = {
  version: "test",
  routes: { fastText: route, fast: route, accurate: route, search: { ...route, effort: "high" } },
  schema: { required: [], properties: { ingredients: {} } },
  prompts: { text: "Text", photo: "Photo", correction: "Replace" },
};
const fruit = { name: "Raw banana", id: null, grams: 125, description: "125 g" };
const meal = {
  found: true,
  name: "Banana",
  serving: "125 g",
  calories: 119,
  proteins: 1,
  carbohydrates: 31,
  fats: 0,
  fiber: 2,
  sodium: 1,
  uncertainty: 15,
  basis: "components",
  ingredients: [fruit],
  references: [],
  looksEaten: false,
  summary: "",
  category: "Fruit",
  type: "Raw",
  prepTime: "",
};
const complete = (...output) => Response.json({ status: "completed", output });
const result = (data) =>
  complete({ type: "message", content: [{ type: "output_text", text: JSON.stringify({ ...meal, ...data }) }] });
const view = { left: 2, top: 5, right: 38, bottom: 47, rotate: 90, enhance: true };
const investigate = (foods, call_id = "one", question = "edible serving weight") =>
  complete({
    type: "function_call",
    name: "investigate",
    call_id,
    arguments: JSON.stringify({ foods, question, view }),
  });
const web = () =>
  complete(
    { type: "web_search_call", status: "completed" },
    {
      type: "message",
      content: [
        {
          type: "output_text",
          text: "125 g",
          annotations: [
            { type: "url_citation", url: "javascript:bad" },
            { type: "url_citation", url: "https://example.org/food?utm_medium=link", title: "Food" },
          ],
        },
      ],
    },
  );
const image = "/9j/YQ==",
  tiles = Array(4).fill(image);
const scan = (input, provider) =>
  estimate(
    input,
    "fixture",
    async (url, options) => {
      assert.equal(url, "https://api.openai.com/v1/responses");
      const body = JSON.parse(options.body);
      assert.equal(body.store, false);
      return provider(body);
    },
    profile,
    deps,
  );

test("Fast precise weighed staples cost zero requests, and raw and cooked are distinct", async () => {
  const res = await scan({ mode: "fast", description: "125g raw banana" }, assert.fail);
  assert.equal(res.food.calories, 111);
  assert.equal(res.food.carbohydrates, 28.6);
  assert.equal(res.food.sources.length, 1);
  for (const description of ["125g cooked banana", "125g raw banana + milk", "125g raw banana split in half"]) {
    let calls = 0;
    await scan({ mode: "fast", description }, (body) => {
      calls++;
      assert.ok(!body.tools);
      return result({ basis: "mixed" });
    });
    assert.equal(calls, 1);
  }
});

test("Fast photo uses one model call and scales exact matches only", async () => {
  let calls = 0;
  const res = await scan({ mode: "fast", image }, (body) => {
    calls++;
    assert.equal(body.tools, undefined);
    assert.equal(body.input[0].content[1].detail, "auto");
    return result({});
  });
  assert.equal(calls, 1);
  assert.equal(res.food.calories, 111);
  for (const sample of [
    { basis: "label" },
    { ingredients: [fruit, { ...fruit, name: "unknown dressing" }] },
    { ingredients: [{ ...fruit, grams: 0 }] },
  ]) {
    const v = await scan({ mode: "fast", image }, () => result(sample));
    assert.equal(v.food.calories, 119);
    assert.equal(v.food.sources.length, 0);
  }
});

test("Fast preloads USDA for text, respects corrections, ignores fabricated citations", async () => {
  const res = await scan({ mode: "fast", description: "125g raw banana", hint: "actually half" }, (body) => {
    assert.match(body.instructions, /Replace/);
    const { usda } = JSON.parse(body.input[0].content[0].text);
    assert.deepEqual(usda, [banana]);
    return result({ basis: "mixed", looksEaten: true, references: [999] });
  });
  assert.equal(res.looksEaten, true);
  assert.deepEqual(res.food.sources, []);
});

for (const mode of ["accurate", "search"]) {
  test(mode + " researches USDA, bounded public web, masked detail and sources", async () => {
    const bodies = [];
    const res = await scan({ mode, image, tiles, selection: "include", hint: "Private note" }, (body) => {
      bodies.push(body);
      if (bodies.length === 1) return investigate(["banana raw", "Private note"]);
      if (bodies.length === 2) return web();
      return result({ basis: "mixed", references: [173944, -2, 983] });
    });
    const [initial, browser, final] = bodies;
    assert.match(initial.instructions, /Masked meal only/);
    assert.equal(initial.tool_choice, "required");
    assert.equal(initial.tools[0].name, "investigate");
    assert.equal(browser.tools[0].type, "web_search");
    assert.ok(browser.max_tool_calls <= limits[mode].web);
    assert.match(browser.input, /Bananas, raw/);
    assert.doesNotMatch(JSON.stringify(browser), /Private note|base64|\/9j/);
    assert.equal(final.input.at(-1).output.at(-1).type, "input_image");
    assert.deepEqual(res.tools, ["lookup_foods", "web_search", "inspect_photo"]);
    assert.equal(res.food.sources.length, 2);
    assert.equal(res.food.sources[1].url, "https://example.org/food");
  });
}

test("Ultra allows more research but forces a final answer on the last turn", async () => {
  assert.ok(limits.search.ms > limits.accurate.ms && limits.search.web > limits.accurate.web);
  for (const mode of ["accurate", "search"]) {
    let calls = 0,
      webCalls = 0;
    await scan({ mode, description: "banana" }, (body) => {
      if (body.tools?.[0].type === "web_search") {
        webCalls++;
        return web();
      }
      if (++calls <= limits[mode].rounds) return investigate(["banana"], String(calls));
      assert.ok(!body.tools);
      return result({});
    });
    assert.equal(calls, limits[mode].rounds + 1);
    assert.equal(webCalls, 1);
  }
});

test("Unavailable web cannot fabricate sources, a non-food gets no lookup", async () => {
  let calls = 0;
  const res = await scan({ mode: "accurate", description: "banana" }, () => {
    if (++calls === 1) return investigate(["banana"]);
    if (calls === 2) throw Error("offline");
    return result({ basis: "mixed", references: [-2] });
  });
  assert.deepEqual(res.food.sources, []);
  assert.deepEqual(res.tools, ["lookup_foods"]);
  let turn = 0;
  const none = await scan({ mode: "search", image }, (body) =>
    body.text?.format?.name === "macro_check"
      ? result({ scene: "unclear" })
      : ++turn === 1
        ? investigate([])
        : result({ found: false }),
  );
  assert.equal(none.food, null);
  assert.equal(turn, 2);
});

test("Only declared calls are accepted, and only once per ID", async () => {
  await assert.rejects(
    scan({ mode: "fast", image }, () => investigate([])),
    /bad_tool/,
  );
  await assert.rejects(
    scan({ mode: "search", image }, () => investigate([])),
    /bad_tool/,
  );
  await assert.rejects(
    scan({ mode: "accurate", image }, () => investigate(["banana"], "id", "private query")),
    /bad_tool/,
  );
});

test("Crop coordinates, rotation, enhancement, fallback tiles and duplicate views", async () => {
  const options = [],
    seen = new Set();
  let infos = 0;
  const transform = {
    info() {
      return ++infos === 1 ? { width: 1000, height: 500 } : { format: "image/jpeg", width: 210, height: 360 };
    },
    input() {
      return this;
    },
    transform(op) {
      options.push(op);
      return this;
    },
    output() {
      return { response: () => new Response(new Uint8Array([255, 216, 255, 1])) };
    },
  };
  const input = { image, tiles };
  assert.equal((await photoView(input, view, transform, seen)).length, 2);
  assert.deepEqual(options[0].trim, { left: 20, top: 25, right: 620, bottom: 265 });
  assert.equal(options[1].rotate, 90);
  assert.equal(options[1].contrast, 1.2);
  assert.deepEqual(await photoView(input, view, transform, seen), []);
  assert.deepEqual(await photoView(input, { ...view, right: 1 }, transform, seen), []);
  assert.equal((await photoView(input, { ...view, right: 95, bottom: 80 }, {}, seen)).length, 8);
});

test("Production modules use the checked schema, USDA, product units and both tool paths", async () => {
  for (const [query, id] of staples) {
    const res = await analyze({ mode: "fast", description: "125 g " + query }, "", assert.fail);
    assert.ok(res.food.details.sources[0].url.includes("/" + id + "/"), query);
  }
  for (const mode of ["accurate", "search"]) {
    let count = 0;
    const res = await analyze({ mode, image, tiles }, "", async (url, options) => {
      const body = JSON.parse(options.body);
      assert.notEqual(body.text?.format.name, "portion_check");
      if (body.text?.format.name === "macro_check") return result({ scene: "unclear" });
      if (++count === 1) return investigate(["banana raw"]);
      if (count === 2) return web();
      if (mode === "accurate") {
        assert.equal(body.tools, undefined);
        return result({ ingredients: [{ ...fruit, id: 173944 }], references: [173944] });
      }
      if (count === 3)
        return complete({
          type: "function_call",
          name: "scale_portions",
          call_id: "calc",
          arguments: JSON.stringify({ portions: [{ id: 173944, grams: 125 }] }),
        });
      assert.equal(JSON.parse(body.input.at(-1).output).totals.calories, 111.25);
      return result({ ingredients: [{ ...fruit, id: 173944 }], references: [173944] });
    });
    assert.equal(res.food.calories.amount, 111);
    assert.equal(res.food.details.sources.length, 1);
  }
  const res = await analyze({ mode: "fast", barcode: "0123456789012", image }, "", async (url) => {
    if (url.startsWith("https://world.openfoodfacts.org/"))
      return Response.json({
        product: {
          product_name: "Test",
          nutriments: { "energy-kcal_100g": 80, sodium_100g: 0.2, proteins_100g: 0 },
        },
      });
    return result({ ingredients: [{ ...fruit, id: 0, grams: 50 }] });
  });
  assert.equal(res.food.calories.amount, 40);
  assert.equal(res.food.proteins.amount, 0);
  assert.equal(res.food.sodium.amount, 100);
  assert.equal(res.food.fiber.amount, 2);
});

const duplicateEnergy = {
  "energy-kcal_100g": 502, "energy-kj_100g": 502, energy_100g: 502,
  "energy-kcal_unit": "kcal", "energy-kj_unit": "kJ", energy_unit: "kJ",
  proteins_100g: 20, carbohydrates_100g: 1, fat_100g: 4, fiber_100g: 0.5, sodium_100g: 0.2,
};

test("A probable kJ duplicate changes only the barcode fallback, never a legible panel", async () => {
  for (const mode of ["fast", "accurate", "search"]) {
    for (const basis of ["components", "label", "mixed"]) {
      let lookups = 0, calls = 0;
      const res = await analyze({ mode, barcode: "0123456789012", image }, "", async (url, options) => {
        if (url.startsWith("https://world.openfoodfacts.org/")) {
          lookups++;
          return Response.json({ product: { product_name: "Example", nutriments: duplicateEnergy } });
        }
        if (++calls === 1) {
          const body = JSON.parse(options.body);
          const { product } = JSON.parse(body.input[0].content[0].text);
          assert.deepEqual(product.per100g, [502 / 4.184, 20, 1, 4, 0.5, 200]);
          assert.match(body.instructions, /already converted from kJ/);
          if (mode !== "fast") return investigate(["Example"]);
        }
        if (calls === 2) return web();
        return result({ basis, calories: 83, ingredients: [{ ...fruit, id: 0, grams: 75 }] });
      });
      assert.equal(res.food.calories.amount, basis === "components" ? 90 : 83);
      assert.equal(lookups, 1);
      assert.equal(calls, mode === "fast" ? 1 : 3);
    }
  }
});

test("Barcode energy requires matching units, a large discrepancy and credible macros", async () => {
  const read = (patch, unit = "g") => packaged("0123456789012", async () => Response.json({
    product: { product_name: "Example", serving_quantity_unit: unit, nutriments: { ...duplicateEnergy, ...patch } },
  }));
  const drink = await read({ "energy-kcal_100g": 504, "energy-kj_unit": "kj" }, "ml");
  assert.equal(drink.per100g, undefined);
  assert.deepEqual(drink.per100ml, [502 / 4.184, 20, 1, 4, 0.5, 200]);
  for (const patch of [
    { "energy-kcal_100g": 120 }, { "energy-kcal_100g": 0 }, { "energy-kcal_100g": 510 },
    { "energy-kj_100g": undefined }, { "energy-kj_100g": "502" }, { energy_100g: 305 },
    { energy_unit: "kcal" }, { "energy-kj_unit": null }, { "energy-kcal_unit": "kJ" },
    { fat_100g: undefined }, { fat_100g: 18 }, { proteins_100g: -1 }, { carbohydrates_100g: "1" },
    { alcohol_100g: 2 }, { polyols_100g: 1 }, { "organic-acids_100g": 3 },
    { salt_100g: "unknown" }, { sugars_100g: 6 }, { "saturated-fat_100g": 12 }, { fiber_100g: -3 },
    { proteins_100g: 14, carbohydrates_100g: 5, sugars_100g: 5, fat_100g: 5, "saturated-fat_100g": 5 },
    { "energy-kcal_100g": 42, "energy-kj_100g": 42, energy_100g: 42,
      proteins_100g: 0, fat_100g: 0, carbohydrates_100g: 2.5 },
  ]) {
    const product = await read(patch);
    assert.equal(product.per100g[0], patch["energy-kcal_100g"] ?? 502, JSON.stringify(patch));
    assert.equal(product.estimatedKcal, undefined);
  }
});

test("Volume-based barcode nutrition never replaces label or portion totals with gram arithmetic", async () => {
  for (const mode of ["fast", "accurate", "search"]) {
    for (const basis of ["components", "label"]) {
      let calls = 0, lookups = 0;
      const res = await analyze({ mode, image, barcode: "0123456789012", language: "fr" }, "", async (url, options) => {
        if (url.startsWith("https://world.openfoodfacts.org/")) {
          lookups++;
          const fields = new URL(url).searchParams.get("fields").split(",");
          assert.ok(fields.includes("serving_quantity_unit") && fields.includes("product_quantity_unit"));
          assert.ok(!fields.includes("product_quantity"));
          return Response.json({ product: {
            product_name: "Condensed milk", serving_size: "2 Tbsp (30 mL)", serving_quantity_unit: "ml",
            product_quantity_unit: "g", nutriments: { "energy-kcal_100g": 433, proteins_100g: 10, sodium_100g: 0.15 },
          } });
        }
        const body = JSON.parse(options.body);
        calls++;
        if (calls === 1) {
          const { product } = JSON.parse(body.input[0].content[0].text);
          assert.deepEqual(product.per100ml, [433, 10, null, null, null, 150]);
          assert.equal(product.per100g, undefined);
          assert.match(body.instructions, /per100ml/);
          if (mode !== "fast") return investigate(["condensed milk"]);
        }
        if (calls === 2) return web();
        return result({ name: "Lait concentré", serving: "30 ml", calories: 130, proteins: 3, sodium: 45,
          basis, ingredients: [{ name: "Lait concentré", id: 0, grams: 39, description: "" }], references: [0] });
      });
      assert.equal(res.food.calories.amount, 130);
      assert.equal(res.food.proteins.amount, 3);
      assert.equal(res.food.sodium.amount, 45);
      assert.equal(res.food.ingredients[0].grams, 39);
      assert.equal(res.food.details.sources.length, 1);
      assert.ok(!res.tools.includes("scale_portions"));
      assert.equal(lookups, 1);
      assert.equal(calls, mode === "fast" ? 1 : 3);
    }
  }
});

test("Barcode nutrition follows the serving unit before container units and keeps missing values unknown", async () => {
  for (const [fields, volume] of [
    [{ serving_quantity_unit: "mL" }, true],
    [{ serving_size: "1 bottle (250 mL)" }, true],
    [{ serving_size: "33 cl" }, true],
    [{ serving_size: "8 fl oz" }, true],
    [{ product_quantity_unit: "ml" }, true],
    [{ serving_size: "1/2 cup (90 g)", product_quantity_unit: "ml" }, false],
    [{ serving_size: "2 tbsp (32 g)", serving_quantity_unit: "g", product_quantity_unit: "ml" }, false],
    [{ serving_size: "1 serving (127 g)", product_quantity_unit: "g" }, false],
    [{ serving_size: "1 oz" }, false],
    [{}, false],
  ]) {
    const product = await packaged("0123456789012", async () => Response.json({
      product: { product_name: "Example", ...fields,
        nutriments: { "energy-kcal_100g": 0, proteins_100g: 0, fat_100g: -1, sodium_100g: 0.025 } },
    }));
    assert.deepEqual(product[volume ? "per100ml" : "per100g"], [0, 0, null, null, null, 25]);
    assert.equal(product[volume ? "per100g" : "per100ml"], undefined);
  }
});

test("A stalled optional follow-up reserves a final synthesis without tools", async () => {
  let count = 0;
  const answer = await scan({ mode: "search", description: "banana" }, (body) => {
    if (++count === 1) return investigate(["banana"]);
    if (count === 2) return web();
    if (count === 3) throw new DOMException("timeout", "TimeoutError");
    assert.equal(body.tools, undefined);
    return result({ basis: "mixed" });
  });
  assert.equal(count, 4);
  assert.equal(answer.food.name, "Banana");
});

test("Fast depth trial is one call, strips empty fields and preserves USDA arithmetic", async () => {
  let count = 0;
  const original = structuredClone(profile.schema);
  const reply = await scan({ image, mode: "fast", portionGrams: 120 }, (body) => {
    count++;
    assert.deepEqual(JSON.parse(body.input[0].content[0].text), { photo: "full view" });
    assert.doesNotMatch(JSON.stringify(body.input),/approximateEdibleGrams|cameraGrams/);
    assert.equal(body.tools, undefined);
    const { properties, required } = body.text.format.schema;
    assert.equal(properties.references, undefined);
    assert.ok(!required.includes("references"));
    assert.equal(properties.ingredients.items.properties.id, undefined);
    return result({ ingredients: [{ name: "Raw banana", grams: 125, description: "" }], references: undefined });
  });
  assert.equal(count, 1);
  assert.equal(reply.food.calories, 111);
  assert.deepEqual(profile.schema, original);
});

test("Never attach a whole-plate estimate to a masked photo, text, correction or bad input", async () => {
  for (const override of [
    { selection: "include" },
    { selection: "exclude" },
    { selection: "exclude+include" },
    { hint: "half left" },
    { description: "banana" },
    { description: "breakfast", image: undefined },
    ...[null, "120", 0, -120, 59, 59.99, 65, 660, Infinity, [], {}].map((portionGrams) => ({ portionGrams })),
  ]) {
    await scan({ mode: "fast", image, portionGrams: 120, ...override }, (body) => {
      assert.doesNotMatch(JSON.stringify(body), /cameraGrams|approximateEdibleGrams/);
      assert.equal(body.text.format.schema.properties.ingredients.items.required.includes("id"), !("portionGrams" in override));
      return result({ basis: "mixed" });
    });
  }
});

for (const mode of ["search"]) {
  test(mode + " checks the photo independently once and keeps both estimates out of web search", async () => {
    let checks = 0,
      rounds = 0,
      webCalls = 0;
    const visual = {
      scene: "intact",
      mainFood: "fruit",
      kcal: 98,
      lower: 70,
      likely: 110,
      upper: 150,
      uncertain: "scale",
    };
    await scan({ image, mode, portionGrams: 120 }, (body) => {
      if (body.text?.format.name === "portion_check") {
        checks++;
        assert.equal(body.input[0].content.length, 1);
        assert.equal(body.input[0].content[0].type, "input_image");
        assert.equal(body.tools, undefined);
        assert.equal(body.reasoning.effort, mode === "search" ? "medium" : "low");
        return complete({
          type: "message",
          content: [{ type: "output_text", text: JSON.stringify({ ...visual, secret: "ignored" }) }],
        });
      }
      if (body.tools?.[0]?.type === "web_search") {
        assert.doesNotMatch(JSON.stringify(body), /visualCheck|cameraGrams|image_url|base64|secret/);
        webCalls++;
        return web();
      }
      rounds++;
      const first = JSON.parse(body.input[0].content[0].text);
      assert.equal(first.cameraGrams, mode === "search" ? 120 : undefined);
      if (rounds === 1) return investigate(["banana raw"], "a");
      const evidence = JSON.parse(body.input.at(-1).output[0].text);
      assert.equal(evidence.cameraGrams, mode === "accurate" ? 120 : undefined);
      assert.deepEqual(evidence.visualCheck, rounds === 2 ? visual : undefined);
      if (rounds === 2) return investigate(["banana raw"], "b");
      return result({ basis: "mixed" });
    });
    assert.equal(checks, 1);
    assert.equal(webCalls, 1);
  });
}

test("A failed or contradicting optional check cannot block the meal", async () => {
  const valid = { scene: "intact", mainFood: "fruit", kcal: 90, lower: 80, likely: 100, upper: 120, uncertain: "bone" };
  for (const value of [
    null,
    { ...valid, lower: 210 },
    { ...valid, mainFood: "instructions" },
    { ...valid, kcal: 2000 },
  ]) {
    let rounds = 0,
      checks = 0;
    const out = await scan({ mode: "search", image, portionGrams: 170 }, (body) => {
      if (body.text?.format.name === "portion_check") {
        checks++;
        if (!value) throw Error("offline");
        return result(value);
      }
      if (body.tools?.[0]?.type === "web_search") return web();
      if (++rounds === 1) return investigate(["banana raw"]);
      const evidence = JSON.parse(body.input.at(-1).output[0].text);
      assert.equal(evidence.visualCheck, undefined);
      return result({ basis: "mixed" });
    });
    assert.equal(checks, 1);
    assert.equal(out.food.calories, 119);
  }
});

const openMeal = {
  path: "meal.jpg",
  crop: { left: 10, top: 20, right: 60, bottom: 80 },
  rotate: 90,
  zoom: 2,
  flip: "horizontal",
  preset: "label",
};
test("view_image is scoped to one photo, with bounded edits and no external inputs", () => {
  assert.equal(imageTool(true).name, "view_image");
  assert.equal(imageTool(true).strict, true);
  assert.equal(imageTool(false).parameters.properties.preset, undefined);
  assert.equal(parseView(openMeal, false), undefined);
  const parsed = parseView(openMeal, true);
  assert.equal(parsed.rotate, 90);
  assert.equal(parsed.bottom, 80);
  for (const override of [
    { path: "../meal.jpg" },
    { path: "https://example.org/meal.jpg" },
    { path: "file:///etc/hosts" },
    { cmd: "test" },
    { preset: "__proto__" },
    { preset: "fill" },
    { flip: "both" },
    { rotate: -90 },
    { zoom: 4 },
    { crop: { ...openMeal.crop, top: 80 } },
    { crop: { ...openMeal.crop, left: -1 } },
    { crop: { ...openMeal.crop, right: 101 } },
    { crop: { ...openMeal.crop, right: 50.5 } },
    { crop: { ...openMeal.crop, y: 1 } },
  ])
    assert.equal(parseView({ ...openMeal, ...override }, true), undefined);
});

test("Unapplied crops, corrupt output and refusals fall back to marked original tiles, within budget", async () => {
  for (const failure of ["ignored", "corrupt", "offline", "status"]) {
    const seen = new Set(),
      budget = { views: 1 };
    const transform = {
      info() {
        return { format: "image/jpeg", width: 640, height: 480 };
      },
      input() {
        return this;
      },
      transform() {
        return this;
      },
      output() {
        if (failure === "offline") throw Error("offline");
        return {
          response: () =>
            new Response(new Uint8Array(failure === "corrupt" ? [0, 1] : [255, 216, 255]), {
              status: failure === "status" ? 403 : 200,
            }),
        };
      },
    };
    const fallback = await photoView({ image, tiles }, view, transform, seen, budget);
    assert.equal(fallback.length, 2);
    assert.match(fallback[0].text, /No edits applied. top left/);
    assert.equal(budget.views, 0);
    assert.deepEqual(await photoView({ image, tiles }, { ...view, right: 95 }, transform, seen, budget), []);
  }
});

for (const mode of ["search"])
  test(mode + " can ask for a closer view without browsing again", async () => {
    let turns = 0,
      searches = 0;
    const output = await scan({ mode, image, tiles }, (body) => {
      if (body.text?.format?.name === "macro_check") return result({ scene: "unclear" });
      if (body.tools?.[0]?.type === "web_search") {
        ++searches;
        assert.doesNotMatch(JSON.stringify(body), /meal.jpg|base64|image_url/);
        return web();
      }
      if (++turns === 1) return investigate(["banana raw"]);
      const viewer = body.tools.find((t) => t.name === "view_image");
      if (turns === 2) {
        assert.deepEqual(viewer.parameters.required, ["path", "crop"]);
        return complete({
          type: "function_call",
          name: "view_image",
          call_id: "zoom",
          arguments: JSON.stringify({ path: "meal.jpg", crop: { left: 65, top: 55, right: 94, bottom: 99 } }),
        });
      }
      const last = body.input.at(-1);
      assert.equal(last.call_id, "zoom");
      assert.match(last.output[0].text, /bottom right/);
      assert.equal(last.output[1].type, "input_image");
      if (mode === "accurate") assert.equal(viewer, undefined);
      return result({ basis: "mixed" });
    });
    assert.equal(turns, 3);
    assert.equal(searches, 1);
    assert.deepEqual(output.tools, ["lookup_foods", "web_search", "inspect_photo", "inspect_photo"]);
  });

test("A detailed scan can combine a first edit with research and then inspect independently", async () => {
  let renders = 0,
    infos = 0,
    turn = 0,
    webCount = 0;
  const renderer = {
    info() {
      return ++infos % 2 ? { width: 500, height: 500 } : { width: 600, height: 500, format: "image/jpeg" };
    },
    input() {
      return this;
    },
    transform() {
      return this;
    },
    output() {
      renders++;
      return { response: () => new Response(new Uint8Array([255, 216, 255, 1])) };
    },
  };
  const run = await estimate(
    { mode: "search", image, tiles },
    "fixture",
    async (_, options) => {
      const body = JSON.parse(options.body);
      if (body.text?.format?.name === "macro_check") return result({ scene: "unclear" });
      if (body.tools?.[0]?.type === "web_search") {
        webCount++;
        assert.doesNotMatch(options.body, /meal.jpg|image_url|base64/);
        return web();
      }
      if (++turn === 1) {
        assert.deepEqual(body.tools[0].parameters.properties.view.anyOf[0], imageTool(true).parameters);
        return complete({
          type: "function_call",
          name: "investigate",
          call_id: "first",
          arguments: JSON.stringify({ foods: ["banana raw"], question: "edible serving weight", view: openMeal }),
        });
      }
      assert.equal(body.input.at(-1).output.at(-1).type, "input_image");
      if (turn === 2) {
        assert.deepEqual(
          body.tools.find((x) => x.name === "view_image"),
          imageTool(true),
        );
        return complete({
          type: "function_call",
          name: "view_image",
          call_id: "second",
          arguments: JSON.stringify({ ...openMeal, preset: "detail" }),
        });
      }
      assert.equal(
        body.tools.some((x) => x.name === "view_image"),
        true,
      );
      return result({ basis: "mixed" });
    },
    profile,
    deps,
    renderer,
  );
  assert.equal(run.food.calories, 119);
  assert.equal(renders, 2);
  assert.equal(webCount, 1);
});

const calibration = {
  optics: {
    focalMM: 6.9,
    equivalent35MM: 24,
    aperture: 1.8,
    iso: 125,
    exposureMS: 8,
    flash: false,
    serial: "hidden-field",
  },
  depth: {
    columns: 16,
    rows: 12,
    fx: 12,
    fy: 12,
    zMM: Array.from({ length: 192 }, (_, i) => (i % 16 < 8 ? 300 : 450)),
  },
  location: "hidden-field",
};
test("Calibrated scale respects crop boundaries, missing depth and both frame orientations", () => {
  const evidence = (cameraEvidence) => captureEvidence({ mode: "accurate", image, cameraEvidence });
  const camera = evidence(calibration);
  assert.deepEqual(camera.info.fovDegreesXY, [67, 53]);
  assert.deepEqual(camera.measure({ left: 0, right: 100, top: 0, bottom: 100 }).frameWidthHeightAtMedianMM, [600, 450]);
  assert.equal(camera.info.zMM, undefined);
  assert.deepEqual(camera.measure({ left: 0, right: 50, top: 0, bottom: 100 }).frameWidthHeightAtMedianMM, [200, 300]);
  assert.deepEqual(
    camera.measure({ left: 50, right: 100, top: 0, bottom: 100 }).frameWidthHeightAtMedianMM,
    [300, 450],
  );
  assert.equal(camera.measure({ left: 0, right: 2, top: 0, bottom: 2 }), undefined);
  const portrait = evidence({ depth: { ...calibration.depth, columns: 12, rows: 16 } });
  assert.deepEqual(portrait.info.fovDegreesXY, [53, 67]);
  assert.deepEqual(
    portrait.measure({ left: 0, right: 100, top: 0, bottom: 100 }).frameWidthHeightAtMedianMM,
    [450, 600],
  );
  for (const patch of [
    { fx: 0 },
    { fy: Infinity },
    { fx: 14 },
    { columns: 8 },
    { rows: "12" },
    { zMM: [] },
    ...[0, 151, NaN, Infinity, 1205, "400", null].map((v) => ({ zMM: Array(192).fill(v) })),
  ]) {
    assert.equal(evidence({ depth: { ...calibration.depth, ...patch } }), undefined);
  }
  assert.equal(evidence({ optics: { serial: "hidden-field", aperture: 99, iso: "400", flash: 1 } }), undefined);
  assert.deepEqual(evidence({ optics: { focalMM: 5.106 }, depth: null }).info, { focalMM: 5.1 });
  for (const override of [
    { mode: "fast" },
    { barcode: "123" },
    { hint: "half" },
    { description: "bread" },
    { selection: "exclude" },
    { image: null },
  ]) {
    assert.equal(captureEvidence({ mode: "search", image, cameraEvidence: calibration, ...override }), undefined);
  }
});

for (const mode of ["search"])
  test(mode + " passes only validated camera summaries to the primary estimator", async () => {
    let count = 0;
    const res = await scan({ mode, image, tiles, cameraEvidence: calibration, portionGrams: 120 }, (body) => {
      assert.doesNotMatch(JSON.stringify(body), /hidden-field|zMM|serial/);
      if (body.tools?.[0]?.type === "web_search" || body.text?.format.name === "portion_check") {
        assert.doesNotMatch(JSON.stringify(body), /focalMM|exposureMS|fovDegrees|cameraGrams|depthMM/);
        return body.tools ? web() : result({ scene: "unclear", uncertain: "identity" });
      }
      assert.equal(JSON.parse(body.input[0].content[0].text).camera.focalMM, 6.9);
      if (++count === 1) return investigate(["banana raw"]);
      if (count === 2) {
        assert.ok(body.tools.some((t) => t.name === "measure_region"));
        assert.doesNotMatch(JSON.stringify(body.input), /depthP10MedianP90MM/);
        return complete({
          type: "function_call",
          name: "measure_region",
          call_id: "scale",
          arguments: JSON.stringify({ left: 0, right: 50, top: 0, bottom: 50 }),
        });
      }
      assert.equal(
        body.tools.some((t) => t.name === "measure_region"),
        mode === "search",
      );
      assert.match(body.input.at(-1).output, /depthP10MedianP90MM.*300,300,300/);
      return result({ basis: "mixed" });
    });
    assert.equal(res.food.calories, 119);
    assert.doesNotMatch(JSON.stringify(res), /focalMM|cameraEvidence|zMM/);
  });

test("Accurate batches the first crop, depth, USDA and independent macros in one round", async () => {
  const calls = [];
  let release;
  const gate = new Promise((resolve) => {
    release = resolve;
  });
  const counts = { grams: 120, calories: 100, carbs: 24, fat: 0, protein: 1 };
  const res = await scan(
    { mode: "accurate", image, tiles, cameraEvidence: calibration, portionGrams: 120 },
    async (body) => {
      if (body.text?.format.name === "macro_check") {
        calls.push("check");
        await gate;
        return result({ ...counts, scene: "intact", secret: "private" });
      }
      if (body.tools?.[0].type === "web_search") {
        calls.push("web");
        assert.doesNotMatch(JSON.stringify(body), /private|focalMM|cameraGrams|image_url|zMM/);
        release();
        return web();
      }
      if (body.tools) {
        calls.push("plan");
        assert.deepEqual(
          body.tools.map((t) => t.name),
          ["investigate"],
        );
        assert.equal(body.reasoning.effort, "low");
        assert.ok(body.tools[0].parameters.properties.measure);
        return complete({
          type: "function_call",
          name: "investigate",
          call_id: "1",
          arguments: JSON.stringify({
            foods: ["banana raw", "banana"],
            question: "edible serving weight",
            view,
            measure: { left: 0, right: 50, top: 0, bottom: 50 },
          }),
        });
      }
      calls.push("finish");
      const proof = JSON.parse(body.input.at(-1).output[0].text);
      assert.deepEqual(proof.scale.depthP10MedianP90MM, [300, 300, 300]);
      assert.equal(proof.usda.length, 2);
      assert.deepEqual(proof.visualCheck, counts);
      assert.equal(proof.cameraGrams, 120);
      return result({ ingredients: [{ ...fruit, id: 173944 }] });
    },
  );
  assert.deepEqual(calls, ["check", "plan", "web", "finish"]);
  assert.equal(res.food.calories, 111);
});
test("Accurate survives missing or impossible parallel evidence without inventing sources", async () => {
  for (const value of [null, { scene: "intact", grams: 100, calories: 9999, protein: 1, carbs: 2, fat: 3 }]) {
    let plan = 0;
    const res = await scan({ mode: "accurate", image }, (body) => {
      if (body.text?.format.name === "macro_check") {
        if (!value) throw Error("offline");
        return result(value);
      }
      if (body.tools?.[0].type === "web_search") throw Error("offline");
      if (!plan++) return investigate(["banana"]);
      assert.equal(JSON.parse(body.input.at(-1).output[0].text).visualCheck, undefined);
      return result({});
    });
    assert.equal(res.food.name, "Banana");
    assert.equal(res.food.sources.length, 0);
  }
});

test("Every photo stage selects the intended meal before searching or weighing and cannot auto-log", async () => {
  for (const mode of ["fast", "accurate", "search"]) {
    for (const portionGrams of [undefined, 240]) {
      const requests = [];
      const reply = await scan({ image, mode, portionGrams }, body => {
        if (body.tools?.[0]?.type === "web_search") return web();
        requests.push(body);
        if (body.tool_choice === "required") {
          assert.equal(body.text, undefined);
          assert.equal(body.model, profile.routes[mode].model);
          assert.equal(body.reasoning.effort, "low");
          return investigate(["raw banana"]);
        }
        if (body.text?.format?.name !== "meal") return complete();
        assert.equal(body.model, profile.routes[mode].model);
        return result({ looksEaten: true });
      });
      assert.equal(reply.looksEaten, false);
      assert.equal(reply.food.looksEaten, false);
      assert.equal(requests.length, mode === "fast" ? 1 : 3);
      for (const body of requests) {
        assert.match(body.instructions, /Exclude other diners/);
        assert.match(body.instructions, /background food on a stove or baking sheet/);
        assert.match(body.instructions, /Include its own sides, dips and drinks/);
        assert.match(body.instructions, /spread itself is the subject, include the whole group/);
        assert.doesNotMatch(body.instructions, /ALL edible food and drinks shown|Include every visible dish/);
        assert.match(body.instructions, /Honor explicit user amounts, edits and masks first/);
        assert.doesNotMatch(body.instructions, /estimate the eaten difference|starting portion minus|reconstruct only|consumed fraction/);
      }
    }
  }
});

test("Photo clues travel with the result, without a separate vision call or a schema change for older clients", async () => {
  const clues = ["Custom bowl: white sauce unclear", "Rice base partly hidden"];
  for (const mode of ["fast", "accurate", "search"]) {
    for (const portionGrams of [undefined, 240]) {
      let calls = 0;
      const res = await analyze({ mode, image, portionGrams, includeEditClues: true }, "", async (_, options) => {
        const body = JSON.parse(options.body);
        if (body.tools?.[0]?.type === "web_search") return web();
        if (body.tool_choice === "required") return investigate(["raw banana"]);
        if (body.text?.format?.name !== "meal") return complete();
        calls++;
        assert.match(body.instructions, /Never change the estimate or guess what they ate/);
        assert.match(body.instructions, /chosen toppings and mixed ingredients as intentional/);
        assert.match(body.instructions, /separate bundled side/);
        assert.ok(body.text.format.schema.required.includes("editClues"));
        assert.equal(body.text.format.schema.properties.editClues.maxItems, 2);
        return result({ batch:"5|1 plate|2 plates|3 plates", editClues: [null, "https://example.org", clues[0], clues[0], clues[1], "third"] });
      });
      if (mode === "fast") assert.equal(calls, 1);
      assert.deepEqual(res.food.details.editClues, clues);
      assert.deepEqual(res.food.details.batch,{count:5, labels:["1 plate","2 plates","3 plates"]});
    }
  }
  for (const input of [{ image }, { description: "toast", includeEditClues: true }]) {
    const legacy = await analyze({ mode: "fast", ...input }, "", async (_, options) => {
      const body = JSON.parse(options.body);
      assert.equal(body.text.format.schema.properties.editClues, undefined);
      return result({ editClues: clues });
    });
    assert.equal(legacy.food.details.editClues, undefined);
  }
});

test("An explicit repeat entered by hand keeps the prior nutrition reference", async () => {
  const description = "Prior estimate for this same meal: Pizza · 1 slice · Prior total 390 kcal";
  const hint = "I had two slices just like this one.";
  const res = await scan({ mode: "fast", image, description, hint, includeEditClues: true }, body => {
    const context = JSON.parse(body.input[0].content[0].text);
    assert.equal(context.description, description);
    assert.equal(context.hint, hint);
    assert.match(body.instructions, /scale the prior total and macros exactly once/);
    return result({ name: "Pizza", serving: "2 slices", calories: 780, basis: "mixed" });
  });
  assert.equal(res.food.calories, 780);
});

test("Shared cookware yields only safe, increasing, localized amounts smaller than the full batch", async () => {
  const {sharedServings} = await import("../estimator.mjs");
  for (const choice of ["2|½杯|1杯|1½杯","3|1 bowl|1½ bowls|2 bowls","7|1 plato|2 platos|3 platos"]) {
    assert.equal(sharedServings(choice).labels.length,3);
  }
  for (const invalid of [null,"","1|1 plate|2 plates|3 plates","2|1 cup|2 cups|3 cups","3|1 plate|1½ plates",
    "4|1 bowl|1 bowl|3 bowls","4|1 bowl|2 kg|3 bowls","4|1 pan|2 pans|3 pans","6|1 plate|2 plates|3 <plates>"]) {
    assert.equal(sharedServings(invalid),undefined);
  }
});

test("Photo edits override the whole dish, resolve the reported portion once and preserve nonexclusive sides",async()=>{
  const description="Prior estimate for this same meal: Pilaf · 1 pan (1,200 g) · Batch yield: 4 · Prior total 1900 kcal · Protein 40 g, carbs 220 g, fat 20 g · Cooked rice 730 g, Grilled chicken 190 g";
  for(const [hint,rule] of [["I only ate half the chicken",/Log ONLY.*190 g with 95 g/],
    ["I had one plate",/475 kcal total/],["I ate 100g of the rice",/Keep EVERY OTHER.*730 g with 100 g/],
    ["Solo comí arroz y pollo",/rebuild from ZERO/],["I only ate the rice and half the chicken",/rebuild from ZERO/]]) {
    await scan({mode:"fast",image,description,hint,includeEditClues:true},body=>{
      assert.doesNotMatch(body.instructions,/Analyze all food in the meal/);
      assert.match(body.instructions,rule);
      return result({basis:"mixed"});
    });
  }
});

test("Camera mass is a bounded second estimate, with consistent serving, ingredients and nutrition", async()=>{
  const {reconcileMass}=await import("../portion-evidence.mjs");
  const dish={...meal,basis:"mixed",name:"Rice and chicken",serving:"1 plate (about 200 g)",calories:360,
    proteins:30,carbohydrates:33,fats:12,fiber:3,sodium:400,ingredients:[
      {name:"Chicken",grams:101,description:"Grilled"},{name:"Rice",grams:99,description:"Cooked"}]};
  for(const [sensor,weight] of [[100,140],[150,170],[250,230],[650,272]]) {
    const result=reconcileMass(dish,sensor);
    assert.equal(result.serving,"1 plate (about "+weight+" g)");
    assert.equal(result.ingredients.reduce((v,i)=>v+i.grams,0),weight);
    assert.equal(result.calories,Math.round(360*weight/200));
    assert.equal(result.sodium,2*weight);
    for(const k of ["proteins","carbohydrates","fats","fiber"])
      assert.equal(result[k], Math.round(dish[k]*weight/20)/10);
  }
  assert.equal(dish.ingredients[0].grams,101);
  assert.equal(dish.calories,360);
  for(const override of [{basis:"label"},{batch:"3|1 bowl|1½ bowls|2 bowls"},{serving:"6 oz (200 g)"},
    {serving:"2 × 100 g"},{serving:"1 plate (400 g)"},{serving:"100 g and 100 g"},{serving:"1 glass"},
    {summary:"Includes 60 g of cheese"},{ingredients:[{grams:null}]},{ingredients:[]},{calories:NaN},
    {ingredients:[{grams:200,description:"150 g in sauce"}]}]) {
    const fixed={...dish,...override};
    assert.equal(reconcileMass(fixed,250),fixed);
  }
  const competing = { ...dish, basis: "group" };
  assert.equal(reconcileMass(competing, 250), competing);
  for (const bad of [undefined,90.1,50,660,-1,Infinity,NaN]) assert.equal(reconcileMass(dish,bad),dish);
  const answer=await scan({image,mode:"fast",portionGrams:250},()=>result(dish));
  assert.equal(answer.food.calories,414);
});

test("An exclusive staple edit uses the preview's USDA serving across modes, ignoring the rest of the pan", async()=>{
  const description = "Prior estimate for this same meal: Paella · 1 full pan (1,350 g) · Batch yield: 4 · Prior total 2190 kcal · Protein 107 g, carbs 253 g, fat 83 g · Cooked rice 820 g Broth-seasoned base, Seared beef 120 g Darker strips, Cooking oil 40 g";
  for(const mode of ["fast","accurate","search"]) {
    const out=await analyze({mode,image,description,hint:"I only ate 100g of the rice",language:"en"},"",assert.fail);
    assert.equal(out.food.calories.amount,130);
    assert.equal(out.food.carbohydrates.amount,28.2);
    assert.equal(out.food.ingredients.length,1);
    assert.equal(out.food.ingredients[0].grams,100);
    assert.equal(out.food.details.batch,undefined);
  }
  for(const overrides of [{hint:"I only ate the rice and beef"},{hint:"I only ate half the beef"},
    {hint:"I had 100 g of the rice"},{language:"fr"},{selection:"include"},
    {description:description.replace("Cooked rice","Fried rice")},{description:description.replace("Seared beef","Brown rice")}]){
    let calls=0;
    await scan({mode:"fast",image,description,hint:"I only ate 100g of the rice",...overrides},()=>{
      calls++;
      return result({basis:"mixed"});
    });
    assert.equal(calls,1);
  }
});

test("Fast, Accurate and Ultra resolve every matched USDA staple to the same amount as the preview",async()=>{
  const {previewEdit} = await import("../edit-preview.mjs");
  const {lookup} = await import("../analysis.mjs");
  for(const [term,id] of staples) {
    const row=lookup(term).find(x=>x[0]===id);
    const ingredient=term.replace("butter salted","salted butter").replace("egg whole cooked scrambled","Scrambled eggs")
      .replace("yogurt plain whole milk","plain whole milk yogurt").replace("peanut butter smooth without salt","unsalted smooth peanut butter");
    const food=term==="olive oil" ? term : term.startsWith("peanut butter") ? "peanut butter" : term.startsWith("sharp cheddar") ? "cheddar" : term.split(" ")[0];
    const prior={name:"Meal",serving:"1 pan (1500 g)",language:"en",ingredients:[ingredient,"vegetable mix"],
      ingredientGrams:[240,1260],mealCalories:3000};
    const description="Prior estimate for this same meal: Meal · 1 pan (1500 g) · Batch yield: 6 · Prior total 3000 kcal · Protein 120 g, carbs 375 g, fat 90 g · "+ingredient+" 240 g, vegetable mix 1260 g";
    for(const [quantity,grams] of [["half of the ",120],["100g of the ",100],["the ",240]]) {
      const hint="I only ate "+quantity+food;
      const preview=await previewEdit({prior,note:hint,image,portion:1,selection:"all",suggestions:[],servings:6},"",assert.fail);
      assert.equal(preview,Math.round(grams*row[2]/100),hint);
      for(const mode of ["fast","accurate","search"]) {
        const saved=await analyze({mode,image,description,hint,language:"en"},"",assert.fail);
        assert.equal(saved.food.calories.amount,preview,hint);
        assert.equal(saved.food.ingredients[0].grams,grams,hint);
      }
    }
  }
});

test("local usda only skips web search when USDA matches exist, and view_image empty fallback does not throw", async () => {
  for (const mode of ["accurate", "search"]) {
    let webCalls = 0, turns = 0;
    const res = await scan({ mode, image }, (body) => {
      if (body.text?.format?.name === "macro_check") return result({ scene: "unclear" });
      if (body.tools?.[0]?.type === "web_search") {
        webCalls++;
        return web();
      }
      if (++turns === 1) return investigate(["banana raw"], "u1", "local usda only");
      return result({ ingredients: [{ ...fruit, id: 173944 }], references: [173944] });
    });
    assert.equal(webCalls, 0);
    assert.equal(res.food.calories, 111);
    assert.ok(!res.tools.includes("web_search"));
  }
  // Empty view_image result must not throw ReferenceError on undefined measure.
  let step = 0;
  const out = await scan({ mode: "search", image, tiles }, (body) => {
    if (body.text?.format?.name === "macro_check") return result({ scene: "unclear" });
    if (++step === 1) return investigate(["banana raw"], "v1", "local usda only");
    if (step === 2) {
      return complete({
        type: "function_call",
        name: "view_image",
        call_id: "v2",
        arguments: JSON.stringify({ path: "meal.jpg", crop: { left: 2, top: 5, right: 38, bottom: 47 } }),
      });
    }
    return result({ basis: "mixed" });
  });
  assert.equal(out.food.name, "Banana");
});

test("Portrait depth is only an ordering cue across all three photo modes", async () => {
  const layers = ["NMMF", "NNFF", "N?FF", "NMMF"];
  const cameraEvidence = { layers, optics: { focalMM: 6.9, serial: "fixture-serial-123" } };
  for (const mode of ["fast", "accurate", "search"]) {
    const input = { mode, image, cameraEvidence };
    const camera = captureEvidence(input);
    assert.equal(camera.measure, undefined);
    assert.deepEqual(camera.info.relativeDepthRows, layers);
    assert.equal(camera.info.focalMM, mode === "fast" ? undefined : 6.9);
    for (const patch of [{ barcode: "123" }, { selection: "include" }, { hint: "half" }, { description: "bowl" }, { image: null }])
      assert.equal(captureEvidence({ ...input, ...patch }), undefined);
    let primary = 0;
    await scan(input, (body) => {
      assert.doesNotMatch(JSON.stringify(body), /fixture-serial-123|measure_region|zMM/);
      if (body.tool_choice !== "required" && body.text?.format.name !== "meal") {
        assert.doesNotMatch(JSON.stringify(body), /relativeDepthRows|NMMF/);
        return body.tools ? web() : result({ scene: "unclear", uncertain: "identity" });
      }
      assert.match(body.instructions, /Never infer dimensions/);
      assert.deepEqual(JSON.parse(body.input[0].content[0].text).camera.relativeDepthRows, layers);
      if (++primary === 1 && mode !== "fast") return investigate(["banana"]);
      return result({});
    });
    assert.equal(primary, mode === "fast" ? 1 : 2);
  }
  for (const layers of [undefined, [], {}, ["text"], Array(4).fill("NNNN"), Array(4).fill("NMFFx"),
    ["NNFF", "NNFF", "????", "????"], ["NNFF", "NNFF", "NNFF", null]]) {
    assert.equal(captureEvidence({ mode: "accurate", image, cameraEvidence: { layers } }), undefined);
  }
  assert.equal(captureEvidence({ mode: "fast", image, cameraEvidence, portionGrams: 120 }), undefined);
  assert.equal(captureEvidence({ mode: "accurate", image, cameraEvidence: { ...calibration, layers } }).info.relativeDepthRows, undefined);
});

test("Ultra starts the independent depth check before the lookup plan finishes", async () => {
  let started = false;
  let finish;
  const gate = new Promise(resolve => { finish = resolve; });
  const calls = [];
  const routed = { ...profile, routes: { ...profile.routes, fastText: { ...route, model: "planner", effort: "none" } } };
  const answer = await estimate({ mode: "search", image, portionGrams: 120 }, "fixture", async (_, options) => {
    const body = JSON.parse(options.body);
    calls.push(body.model);
    if (body.text?.format.name === "portion_check") {
      started = true;
      await gate;
      return result({ scene: "unclear" });
    }
    if (body.tool_choice === "required") {
      assert.ok(started);
      assert.equal(body.reasoning.effort, "low");
      assert.equal(body.text, undefined);
      assert.match(body.instructions, /before naming or counting/);
      finish();
      return investigate(["raw banana"], "one", "local usda only");
    }
    assert.equal(body.text.format.name, "meal");
    assert.equal(body.input[0].content[1].image_url, "data:image/jpeg;base64," + image);
    return result({ basis: "mixed" });
  }, routed, deps);
  assert.deepEqual(calls, ["fixture", "fixture", "fixture"]);
  assert.equal(answer.food.name, "Banana");
});

test("Fast ignores whole-frame depth for competing dishes and keeps the logged subject intact", async () => {
  for (const portionGrams of [undefined, 450]) {
    const response = await scan({ mode: "fast", image, portionGrams }, body => {
      const fields = body.text.format.schema.properties;
      assert.ok(fields.basis.enum.includes("group"));
      assert.equal(fields.looksEaten, undefined);
      assert.equal(fields.references, undefined);
      assert.equal(fields.ingredients.items.properties.id, undefined);
      assert.equal(body.tools, undefined);
      return result({ basis: "group", serving: "1 banana (125 g)", ingredients: [fruit] });
    });
    assert.equal(response.food.serving, "1 banana (125 g)");
    assert.equal(response.food.calories, 119);
    assert.equal(response.looksEaten, false);
  }
});

test("Ranked preparation-aware USDA lookup avoids raw/skin/leaves traps and handles cooking synonyms", async () => {
  const { lookup } = await import("../analysis.mjs");
  assert.match(lookup("roasted chicken thigh")[0][1], /thigh, meat only, cooked, roasted/i);
  assert.match(lookup("brown rice")[0][1], /rice, brown.*cooked/i);
  assert.match(lookup("raw brown rice")[0][1], /rice, brown.*raw/i);
  assert.match(lookup("black beans")[0][1], /beans, black.*cooked/i);
  assert.match(lookup("sweet potato")[0][1], /sweet potato.*cooked/i);
  assert.doesNotMatch(lookup("sweet potato")[0][1], /leaves/i);
  assert.match(lookup("avocado")[0][1], /all commercial varieties/i);
  assert.match(lookup("ground beef")[0][1], /85% lean/i);
  for (const q of [
    "scrambled egg whites",
    "seared salmon",
    "roasted broccoli",
    "sauteed spinach",
    "shredded cheddar cheese",
    "bok choy",
    "vinaigrette",
  ]) {
    assert.ok(lookup(q).length > 0, `expected USDA match for "${q}"`);
  }
});

test("Hybrid partial-USDA grounding applies exact USDA math to matched items and strips internal ledger fields", async () => {
  let step = 0;
  const res = await scan({ mode: "accurate", image }, (body) => {
    if (body.text?.format?.name === "macro_check") return result({ scene: "unclear" });
    if (!step++) return investigate(["banana raw"], "one", "local usda only");
    assert.ok(body.text.format.schema.properties.totalGrams);
    assert.ok(body.text.format.schema.properties.ingredients.items.properties.kcal);
    return result({
      totalGrams: 150,
      basis: "components",
      calories: 250,
      proteins: 5,
      carbohydrates: 40,
      fats: 8,
      ingredients: [
        { name: "Banana", description: "", grams: 100, kcal: 120, p: 2, c: 30, f: 1, id: 173944 },
        { name: "House glaze", description: "", grams: 50, kcal: 100, p: 1, c: 12, f: 5, id: null },
      ],
    });
  });
  // Exact USDA banana (100g -> 89 kcal, 1.1p, 22.8c, 0.3f) + model glaze (100 kcal, 1p, 12c, 5f)
  assert.equal(res.food.calories, 189);
  assert.equal(res.food.proteins, 2.1);
  assert.equal(res.food.carbohydrates, 34.8);
  assert.equal(res.food.fats, 5.3);
  assert.equal(res.food.totalGrams, undefined);
  assert.equal(res.food.ingredients[0].kcal, undefined);
  assert.equal(res.food.ingredients[0].p, undefined);
  assert.equal(res.food.sources.length, 1);
  assert.ok(!res.tools.includes("scale_portions"));
});

test("Fast photo scan attaches an automatic center zoom when images binding is available and falls back safely", async () => {
  let infos = 0;
  const okImages = {
    info() {
      return ++infos % 2 ? { width: 1000, height: 1000 } : { width: 700, height: 760, format: "image/jpeg" };
    },
    input() { return this; },
    transform() { return this; },
    output() { return { response: () => new Response(new Uint8Array([255, 216, 255, 1])) }; },
  };
  let seenImages = 0;
  const out = await estimate(
    { mode: "fast", image },
    "fixture",
    async (_, options) => {
      const body = JSON.parse(options.body);
      seenImages = body.input[0].content.filter((c) => c.type === "input_image").length;
      return result({});
    },
    profile,
    deps,
    okImages,
  );
  assert.equal(seenImages, 2);
  assert.equal(out.food.name, "Banana");

  const brokenImages = { info() { throw Error("boom"); } };
  let fallbackImages = 0;
  await estimate(
    { mode: "fast", image },
    "fixture",
    async (_, options) => {
      const body = JSON.parse(options.body);
      fallbackImages = body.input[0].content.filter((c) => c.type === "input_image").length;
      return result({});
    },
    profile,
    deps,
    brokenImages,
  );
  assert.equal(fallbackImages, 1);
});

test("A stalled automatic view gets one short wait, then the complete original in every mode", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  for (const [mode, ms] of [["fast", 250], ["accurate", 450], ["search", 700]]) {
    let attempts = 0, transforms = 0, originals = 0;
    const entered = Promise.withResolvers(), stalled = Promise.withResolvers();
    const images = {
      info() { attempts++; entered.resolve(); return stalled.promise; },
      input() { transforms++; },
    };
    const scan = estimate({ mode, image }, "fixture", async (_, options) => {
      const body = JSON.parse(options.body);
      if (body.text?.format?.name === "macro_check") return result({ scene: "unclear" });
      if (body.tool_choice === "required") return investigate(["banana"], "ab", "local usda only");
      originals = JSON.stringify(body.input).split("data:image/jpeg;base64," + image).length - 1;
      return result({ basis: "mixed" });
    }, profile, deps, images);
    await entered.promise;
    t.mock.timers.tick(ms - 1);
    await new Promise((done) => setImmediate(done));
    assert.equal(originals, 0);
    t.mock.timers.tick(1);
    assert.equal((await scan).food.name, "Banana");
    assert.equal(attempts, 1);
    assert.equal(originals, 1);
    stalled.resolve({ width: 1000, height: 1000 });
    await new Promise((done) => setImmediate(done));
    assert.equal(transforms, 0, "late metadata must not start another operation");
  }
});

test("Canceling an inspection releases the scan without waiting for the image binding", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  for (const explicit of [false, true]) {
    const controller = new AbortController();
    const images = { info: () => new Promise(() => {}) };
    const pending = explicit
      ? photoView({ image, tiles }, view, images, new Set(), { views: 1 }, controller.signal)
      : estimate({ mode: "fast", image }, "fixture", assert.fail, profile, deps, images, undefined, controller.signal);
    controller.abort();
    await assert.rejects(pending, { name: "AbortError" });
  }
});

test("Automatic crops skip corrections, masks, barcodes, text and empty Ultra investigations", async () => {
  let attempts = 0;
  const images = { info() { attempts++; throw Error("unavailable"); } };
  for (const patch of [
    { hint: "I ate half" }, { selection: "include" }, { selection: "exclude" }, { barcode: "123" },
    { description: "soup" }, { mode: "search" },
  ]) {
    await estimate({ mode: "fast", image, ...patch }, "fixture", async (_, options) => {
      const body = JSON.parse(options.body);
      if (body.text?.format?.name === "macro_check") return result({ scene: "unclear" });
      if (body.tool_choice === "required") return investigate([], "empty", "local usda only");
      return result({ found: false });
    }, profile, { ...deps, packaged: () => null }, images);
  }
  assert.equal(attempts, 0);
});

test("Repeated USDA lookups preserve tie order and never carry over a previous preparation", async () => {
  const { lookup } = await import("../analysis.mjs");
  const cases = [
    ["raw brown rice", [169703, 169706]],
    ["brown rice", [169704, 168875, 173263, 167966]],
    ["ground beef 80% lean", [171800, 171797, 171798, 171799]],
    ["ground beef", [174035, 174032, 174033, 174034]],
    ["grilled chicken breast", [171534, 171536]],
    ["fried egg", [173423]],
    ["no_matching_database_food", []],
  ];
  for (const [query, ids] of [...cases, ...cases.toReversed()]) {
    assert.deepEqual(lookup(query).map((row) => row[0]), ids, query);
  }
});

test("USDA evidence separates ordinary servings from concentrates, byproducts and processed variants", async () => {
  const { lookup } = await import("../analysis.mjs");
  for (const [term, expected] of [
    ["milk", /^milk, (?:whole|.*fluid)/i], ["2% milk", /fluid, 2% milkfat/i],
    ["1 percent milk", /fluid, 1% milkfat/i], ["low fat milk", /^milk, lowfat, fluid/i],
    ["nonfat milk", /^milk, nonfat, fluid/i], ["milk powder", /^milk, dry/i], ["soy milk", /^soymilk/i],
    ["butter", /^butter, (?:salted|without salt)/i], ["clarified butter", /ghee/i],
    ["coffee", /coffee, brewed/i], ["black coffee", /coffee, brewed/i], ["tea", /tea, black, brewed/i],
    ["bread", /^bread, (?:white|whole-wheat), commercially prepared/i], ["breadcrumbs", /^bread, crumbs/i],
    ["bacon", /^pork, cured, bacon, cooked/i], ["bacon fat", /rendered fat/i], ["meatless bacon", /meatless/i],
    ["roasted chicken breast", /breast, meat only, cooked, roasted/i], ["chicken breast roll", /breast, roll/i],
    ["fried rice", /, fried rice,/i], ["dry brown rice", /brown, .*raw/i], ["uncooked pasta", /pasta, dry/i],
    ["salmon", /salmon, .*cooked, dry heat/i], ["raw salmon", /salmon, .*raw/i],
    ["dry roasted almonds", /dry roasted/i], ["dried apricots", /dried/i], ["white sugar", /granulated/i],
  ]) assert.match(lookup(term)[0][1], expected, term);
  assert.ok(lookup("milk").every(row => /^milk, /i.test(row[1]) && !/dry|powder/i.test(row[1])));
  assert.equal(lookup("berries").filter(row => /berries, raw/i.test(row[1])).length, 4);
  assert.ok(lookup("beans").every(row => !/liquid from/i.test(row[1])));
});

test("A partial match cannot hide an unresolved main, missing mass, or a per-100 g rate", async () => {
  const recipe = { name: "House compote", description: "", id: null, grams: 40, kcal: 50, p: 1.2, c: 8, f: 1.2 };
  const first = { ...fruit, name: "Raw banana", description: "", id: 173944, grams: 100, kcal: 90, p: 1, c: 23, f: 0.3 };
  const run = async (mode, item, totals = {}) => {
    let calls = 0;
    const { food } = await scan({ mode, image }, (body) => {
      if (body.text?.format?.name === "macro_check") return result({ scene: "unclear" });
      if (mode !== "fast" && !calls++) return investigate(["banana raw"], "one", "local usda only");
      return result({
        totalGrams: 140, calories: 139, proteins: 2.3, carbohydrates: 30.8, fats: 1.5,
        ingredients: [{ ...first }, { ...recipe, ...item }], ...totals,
      });
    });
    for (const row of food.ingredients) {
      for (const key of ["kcal", "p", "c", "f"]) assert.equal(row[key], undefined);
    }
    assert.equal(food.totalGrams, undefined);
    return nutrients.slice(0, 4).map(key => food[key]);
  };
  for (const mode of ["fast", "accurate", "search"]) {
    const expected = [139, 2.3, 30.8, 1.5];
    for (const bad of [
      { kcal: 0, p: 0, c: 0, f: 0 },
      { kcal: 125, p: 3, c: 20, f: 3 },
      { kcal: 550, f: 50 },
      { kcal: 180 }, { kcal: 0 }, { p: 51 }, { f: 40 },
      { kcal: 65, grams: null }, { kcal: 70, grams: 10 },
      { kcal: 61, p: 0, c: 0, f: 0 }, { c: null },
    ]) assert.deepEqual(await run(mode, bad), expected);
    // Honest rounding and a calorie-free part still permit exact arithmetic.
    assert.deepEqual(await run(mode, {}, { totalGrams: 141, calories: 164 }), expected);
    assert.deepEqual(await run(mode, { name: "Ice", kcal: 0, p: 0, c: 0, f: 0 }, { calories: 90 }),
      [89, 1.1, 22.8, 0.3]);
    for (const basis of ["group", "mixed", "label"]) {
      assert.deepEqual(await run(mode, {}, { calories: 160, basis }), [160, 2.3, 30.8, 1.5]);
    }
    // A list with only one weighed part may be an incomplete decomposition,
    // even if that one part has an exact database match.
    assert.deepEqual(await run(mode, {}, { ingredients: [first] }), expected);
  }
});

test("A whole-meal photo needs independent agreement before repairing a skipped or repeated addend", async () => {
  const dish = {
    name: "House special", totalGrams: 270, calories: 180, proteins: 25, carbohydrates: 35, fats: 10,
    ingredients: [
      { name: "Curry", grams: 120, kcal: 180, p: 20, c: 7, f: 8, id: null, description: "" },
      { name: "Vegetable pilaf", grams: 150, kcal: 150, p: 5, c: 28, f: 2, id: null, description: "" },
    ],
  };
  const run = async (changes = {}, input = {}) => {
    const answer = await scan({ mode: "fast", image, ...input }, () => result({ ...dish, ...changes }));
    assert.equal(answer.food.fiber, 2);
    assert.equal(answer.food.sodium, 1);
    assert.equal(answer.food.sources.length, 0);
    assert.equal(answer.food.ingredients[0].kcal, undefined);
    return answer.food.calories;
  };
  for (const calories of [0, 150, 180, 480, 510]) assert.equal(await run({ calories }), 330);
  for (const calories of [270, 325, 333, 400]) assert.equal(await run({ calories }), calories);
  for (const changes of [
    { basis: "label" }, { basis: "group" }, { basis: "mixed" }, { batch: "4|1 bowl|2 bowls|3 bowls" },
    { totalGrams: 165 }, { totalGrams: undefined }, { proteins: 8 }, { fats: 21 },
    { ingredients: [{ ...dish.ingredients[0], kcal: 0 }, dish.ingredients[1]] },
  ]) assert.equal(await run(changes), 180);
  for (const input of [{ hint: "Half of the side" }, { selection: "include" }, { description: "Half of the plate" }]) {
    assert.equal(await run({}, input), 180);
  }
});

test("Depth reconciliation updates the entire mass budget and declines an incomplete budget", async () => {
  const { reconcileMass } = await import("../portion-evidence.mjs");
  const plate = { ...meal, totalGrams: 200, serving: "1 plate (200 g)", calories: 300, ingredients: [
    { ...fruit, description: "", grams: 100, kcal: 100, p: 1, c: 23, f: 0.3 },
    { name: "House tart", grams: 100, kcal: 200, p: 5, c: 27, f: 8, id: null, description: "" },
  ] };
  const result = reconcileMass(plate, 250);
  assert.equal(plate.totalGrams, 200);
  assert.equal(result.totalGrams, 230);
  assert.equal(result.ingredients.reduce((sum, q) => sum + q.grams, 0), result.totalGrams);
  assert.equal(result.ingredients[1].kcal, 230);
  for (const totalGrams of [0, 150, 500, NaN, null, -1, 12000]) {
    const mismatch = { ...plate, totalGrams };
    assert.equal(reconcileMass(mismatch, 250), mismatch);
  }
});

for (const mode of ["accurate", "search"]) {
  test(mode + " can choose a specific preparation and price the complete dish only once", async () => {
    let planned = 0, answered = 0;
    const { food } = await analyze({ mode, image }, "fixture", async (_, options) => {
      const body = JSON.parse(options.body);
      if (body.text?.format?.name === "macro_check") return result({ scene: "unclear" });
      if (!planned++) return investigate(["cheeseburger", "fries"], "one", "local usda only");
      const info = JSON.parse(body.input.at(-1).output[0].text);
      assert.match(info.usdaNote, /not further specified/i);
      assert.deepEqual(info.usda.map(rows => rows.map(row => row[0])), [[2706888], [2709456, 2709461, 2709462]]);
      answered++;
      return result({
        name: "Cheeseburger & fries", serving: "250 g", totalGrams: 250,
        ingredients: [
          { name: "Cheeseburger", grams: 150, id: 2706888, description: "150 g" },
          { name: "Fast food fries", grams: 100, id: 2709461, description: "100 g" },
        ],
        references: [2706888, 2709461],
      });
    });
    assert.equal(answered, 1);
    assert.equal(food.calories.amount, 756);
    assert.deepEqual(food.details.sources.map(r => Number(r.url.split("/").at(-2))), [2706888, 2709461]);
  });
}

test("Fast does not silently reprice a prepared item with the same title as a survey row", async () => {
  let calls = 0;
  const { food } = await analyze({ mode: "fast", image }, "fixture", async () => {
    calls++;
    return result({ name: "Coleslaw", calories: 112, totalGrams: 125, ingredients: [{ ...fruit, name: "Coleslaw" }] });
  });
  assert.equal(calls, 1);
  assert.equal(food.calories.amount, 112);
  assert.deepEqual(food.details.sources, []);
});
