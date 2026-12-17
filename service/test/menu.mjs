import test from "node:test";
import assert from "node:assert/strict";
import catalog from "../menu-data.json" with { type: "json" };
import { analyze } from "../analysis.mjs";
import { resolveMenu, orderContext, photoMatch, thumbnailBox, fetchPicture } from "../menu.mjs";

const match = { restaurant: "Chick-fil-A", item: "Spicy Chicken Sandwich", confidence: 99, singleStandard: true };
const display = { scene: "order", match, thumbnail: { left: 5, top: 20, right: 35, bottom: 35 } };
test("Menu lookup never interpolates customer text into searches or URL paths", () => {
  const refs = new Map();
  const verified = orderContext(
    {
      platform: "DoorDash",
      items: [match, { ...match, item: "private checkout notes" }, { ...match, restaurant: "private store" }],
    },
    refs,
    "US",
  );
  assert.deepEqual(verified.names, ["Chick-fil-A Spicy Chicken Sandwich", "Chick-fil-A"]);
  assert.equal(verified.facts[0].kcal, 450);
  assert.equal(verified.facts[0].protein, 28);
  assert.equal(refs.size, 1);
  assert.equal(orderContext({ platform: "DoorDash", items: [match] }, refs, "CA").facts.length, 0);
  assert.equal(resolveMenu({ ...match, restaurant: "not public" }), undefined);
  assert.equal(resolveMenu({ ...match, item: "private data" }).record, undefined);
  for (const r of catalog) {
    assert.ok(["www.chick-fil-a.com", "www.tacobell.com", "www.fiveguys.com"].includes(new URL(r.image).hostname));
    assert.ok(r.image.startsWith("https://"));
    assert.equal(resolveMenu({ ...match, restaurant: r.brand, item: r.name })?.record, r);
  }
});
test("Replacement requires a confident single dish, a trusted source or a tight screenshot thumbnail", async () => {
  assert.equal(photoMatch(display).record.name, match.item);
  assert.deepEqual(thumbnailBox(display), [5, 20, 35, 35]);
  for (const bad of [
    { ...match, confidence: 95 },
    { ...match, singleStandard: false },
  ]) {
    assert.equal(photoMatch({ ...display, match: bad }), undefined);
    assert.equal(thumbnailBox({ ...display, match: bad }), undefined);
  }
  assert.equal(thumbnailBox({ ...display, scene: "poor" }), undefined);
  assert.equal(thumbnailBox({ ...display, thumbnail: { ...display.thumbnail, right: 1 } }), undefined);
  const record = photoMatch(display).record;
  const requests = [];
  const bytes = new Uint8Array(512);
  bytes.set([0xff, 0xd8]);
  const headers = { "content-type": "image/jpeg" };
  const verify = async (url, options) => {
    requests.push({ url, options });
    return new Response(bytes, { headers });
  };
  assert.equal(await fetchPicture({ image: "https://invalid.example/" }, verify), undefined);
  assert.equal(requests.length, 0);
  assert.deepEqual(await fetchPicture(record, verify), {
    data: Buffer.from(bytes).toString("base64"),
    source: record.page,
  });
  assert.equal(requests.length, 1);
  assert.equal(requests[0].url, record.image);
  assert.equal(requests[0].options.redirect, "manual");
  assert.deepEqual(Object.keys(requests[0].options.headers), ["User-Agent"]);
  const redirect = async () =>
    new Response(bytes, { status: 302, headers: { ...headers, location: "https://invalid.example/" } });
  assert.equal(await fetchPicture(record, redirect), undefined);
  assert.equal(await fetchPicture(record, async () => new Response("bad image", { headers })), undefined);
  assert.equal(
    await fetchPicture(
      record,
      async () => new Response(new Uint8Array(650001), { headers: { "content-type": "image/jpeg" } }),
    ),
    undefined,
  );
});
test("Accurate starts a DoorDash-only search alongside nutrition research without sending screenshot data", async () => {
  const domains = [];
  const complete = (...output) => Response.json({ status: "completed", output });
  const result = await analyze({ mode: "accurate", image: "/9j/YQ==", region: "US" }, "fixture", async (url, opts) => {
    if (url !== "https://api.openai.com/v1/responses") {
      assert.equal(url, photoMatch(display).record.image);
      assert.equal(opts.headers.Authorization, undefined);
      return new Response(null, { status: 404 });
    }
    const body = JSON.parse(opts.body);
    if (body.text?.format.name === "macro_check") throw Error("offline");
    if (body.tools?.[0].type === "web_search") {
      domains.push(body.tools[0].filters?.allowed_domains?.[0] ?? "general");
      assert.match(body.input, /Chick-fil-A Spicy Chicken Sandwich/);
      assert.doesNotMatch(opts.body, /private|\/9j|image_url|base64/);
      return complete({ type: "web_search_call", status: "completed" });
    }
    if (body.tools)
      return complete({
        type: "function_call",
        name: "investigate",
        call_id: "a",
        arguments: JSON.stringify({
          foods: ["chicken", "private"],
          view: null,
          question: "nutrition per 100 g",
          order: { platform: "DoorDash", items: [match] },
        }),
      });
    const evidence = JSON.parse(body.input.at(-1).output[0].text);
    const item = evidence.officialUSMenu.perStandardItem[0];
    return complete({
      type: "message",
      content: [
        {
          type: "output_text",
          text: JSON.stringify({
            name: match.item,
            found: true,
            basis: "mixed",
            looksEaten: false,
            serving: "1 sandwich",
            calories: item.kcal,
            proteins: item.protein,
            carbohydrates: item.carbs,
            fats: item.fat,
            fiber: item.fiber,
            sodium: item.sodium,
            uncertainty: 5,
            ingredients: [],
            references: [item.id],
            display,
          }),
        },
      ],
    });
  });
  assert.deepEqual(domains.sort(), ["doordash.com", "general"]);
  assert.equal(result.food.calories.amount, 450);
  assert.deepEqual(result.menuCrop, [5, 20, 35, 35]);
  assert.equal(result.food.details.sources.length, 1);
});

test("Chick-fil-A lookup distinguishes count, preparation and ambiguous packaging", () => {
  const lookup = (item) => resolveMenu({ ...match, item })?.record;
  assert.equal(lookup("Nuggets"), undefined);
  assert.equal(lookup("Grilled Nuggets"), undefined);
  assert.equal(lookup("8 ct Chick-fil-A Nuggets").kcal, 250);
  assert.equal(lookup("12 count breaded chicken nuggets").kcal, 380);
  assert.equal(lookup("Nuggets 12 pc").grams, 170);
  assert.equal(lookup("12 ct Grilled Nuggets").kcal, 200);
  assert.equal(lookup("30 piece Nuggets").kcal, 950);
  assert.equal(lookup("5 ct Nuggets"), undefined);
  assert.equal(lookup("Nuggets 12 ct plus fries"), undefined);
  const items = ["Nuggets", "8 count nuggets"].map((item) => ({ ...match, item }));
  const sizes = (region, list = items) => orderContext({ platform: "packaging", items: list }, new Map(), region).facts;
  assert.deepEqual(
    sizes("US").map((r) => r.kcal),
    [250, 380, 950],
  );
  assert.deepEqual(
    sizes("US", [{ ...match, item: "Grilled Nuggets" }]).map((r) => r.kcal),
    [130, 200, 510],
  );
  assert.deepEqual(sizes("CA"), []);
});

for (const mode of ["accurate", "search"]) {
  test(mode + " checks branded packaging before estimating and never searches with the photo or raw OCR", async () => {
    const calls = [];
    const done = (...output) => Response.json({ status: "completed", output });
    const result = await analyze({ mode, image: "/9j/YQ==", region: "US" }, "fixture", async (url, options) => {
      const body = JSON.parse(options.body);
      if (body.text?.format?.name === "macro_check") throw Error("offline");
      if (body.tools?.[0].type === "web_search") {
        calls.push({ url, body });
        return done(
          { type: "web_search_call", status: "completed" },
          {
            type: "message",
            content: [
              {
                type: "output_text",
                text: "Size guide",
                annotations: [{ type: "url_citation", url: "https://example.com/guide", title: "Guide" }],
              },
            ],
          },
        );
      }
      if (body.input.length === 1) {
        assert.match(body.instructions, /investigate package sizes/);
        const order = body.tools.find((t) => t.name === "investigate").parameters.properties.order;
        assert.ok(order.anyOf[1].properties.platform.enum.includes("packaging"));
        return done({
          type: "function_call",
          name: "investigate",
          call_id: "sizes",
          arguments: JSON.stringify({
            foods: ["chicken nuggets"],
            question: "edible serving weight",
            view: null,
            order: {
              platform: "packaging",
              items: ["Nuggets", "private order 8736"].map((item) => ({ ...match, item })),
            },
          }),
        });
      }
      assert.equal(calls.length, 1);
      const evidence = JSON.parse(body.input.at(-1).output[0].text);
      assert.equal(evidence.web[0].text, "Size guide");
      const [medium, large] = evidence.officialUSMenu.perStandardItem;
      return done({
        type: "message",
        content: [
          {
            type: "output_text",
            text: JSON.stringify({
              name: "Chick-fil-A nuggets",
              found: true,
              basis: "mixed",
              looksEaten: false,
              serving: "20 nuggets",
              calories: medium.kcal + large.kcal,
              proteins: 67,
              carbohydrates: 27,
              fats: 28,
              fiber: 0,
              sodium: 3030,
              uncertainty: 5,
              ingredients: [],
              references: [medium.id, large.id],
              display: null,
            }),
          },
        ],
      });
    });
    assert.equal(calls[0].url, "https://api.openai.com/v1/responses");
    assert.equal(calls[0].body.tool_choice, "required");
    assert.match(calls[0].body.input, /Chick-fil-A Nuggets/);
    assert.match(calls[0].body.input, /box colors/);
    assert.doesNotMatch(JSON.stringify(calls[0].body), /private|8736|\/9j|image_url|base64/);
    assert.equal(result.food.calories.amount, 630);
    assert.equal(result.menuPhoto, undefined);
  });
}
