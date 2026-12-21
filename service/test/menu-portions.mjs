import test from "node:test";
import assert from "node:assert/strict";
import { analyze } from "../analysis.mjs";
import { orderContext } from "../menu.mjs";
import { menuPortions } from "../menu-portions.mjs";

const line = (restaurant, item, confidence = 98) => ({ restaurant, item, confidence, singleStandard: false });
const order = (...items) => ({ platform: "packaging", items });
const rates = (restaurant, item, foods) => menuPortions(order(line(restaurant, item)), foods, "US");
const calories = (restaurant, item, foods) => rates(restaurant, item, foods).map((v) => v.kcal);

test("custom meals supply only the named parts, with the right serving units and one reference", () => {
  for (const platform of ["DoorDash", "Grubhub", "Uber Eats", "menu", "packaging"]) {
    const refs = new Map([[123, { url: "https://example.org", title: "Other source" }]]);
    const bowl = { platform, items: [line("Chipotle Mexican Grill", "Chicken burrito bowl", 92)] };
    const foods = ["chicken", "white rice", "black beans", "guac", "green chili salsa", "private note #19501"];
    const { facts } = orderContext(bowl, refs, "US", foods);
    assert.deepEqual(facts.map((r) => r.kcal), [180, 210, 130, 230, 15]);
    assert.deepEqual(facts.map((r) => r.portion), ["4 oz", "4 oz", "4 oz", "4 oz topping or side", "2 fl oz"]);
    assert.equal(facts[1].sodium, 350);
    assert.equal(facts[2].fiber, 7);
    assert.ok(facts.every((r) => r.id === -2 && !r.image));
    assert.deepEqual(orderContext(bowl, refs, "US", foods).facts, facts);
    assert.equal(refs.size, 2);
    assert.equal(new URL(refs.get(-2).url).hostname, "www.chipotle.com");
    assert.doesNotMatch(JSON.stringify([facts, [...refs]]), /private|19501/);
  }
  assert.deepEqual(calories("Chipotle", "salad"), []);
  assert.deepEqual(calories("Chipotle", "burrito bowl", ["rice", "beans", "salsa", "chicken stock"]), []);
  assert.deepEqual(calories("Chipotle", "steak burrito", ["steak", "corn salsa"]), [150, 320, 80]);
  assert.deepEqual(calories("Chipotle", "bowl", ["Queso topping", "Large guac", "Chipotle-Honey Vinaigrette"]), [120, 460, 220]);
  assert.equal(rates("Chipotle", "large queso")[0].fiber, undefined);
  assert.deepEqual(calories("Chipotle", "chips", ["chicken", "black beans"]), [540]);
});

test("keep side portions, sizes and recipes distinct even within a restaurant", () => {
  const sides = ["orange chicken", "half chow mein", "half side of fried rice"];
  const plate = rates("Panda Express", "Bigger Plate", sides);
  assert.deepEqual(plate.map((r) => r.kcal), [560, 520, 610]);
  assert.equal(plate[1].portion, "12 oz full side");
  assert.deepEqual(calories("Panda Express", "Orange Chicken", sides), [560]);
  assert.deepEqual(calories("Panda Express", "super greens"), []);
  assert.deepEqual(calories("Panda Express", "super greens side"), [180]);
  assert.deepEqual(calories("In-N-Out Burger", "Double-Double®"), [610]);
  assert.deepEqual(calories("In-N-Out", "Double Double protein style"), [460]);
  assert.deepEqual(calories("In-N-Out", "Animal Style Double Double"), []);
  assert.deepEqual(calories("Five Guys", "Little Bacon Cheeseburger"), [690]);
  assert.deepEqual(calories("Five Guys", "Bacon Cheeseburger"), [1060]);
  assert.deepEqual(calories("Five Guys", "Regular fries"), [953]);
  assert.deepEqual(calories("Five Guys", "Mini fries"), []);
  assert.deepEqual(calories("Five Guys", "fries"), []);
  const cajun = rates("Five Guys", "Little Cajun Fries")[0];
  assert.equal(cajun.fat, undefined);
  assert.equal(cajun.portion, "232 g");
  assert.equal(cajun.sodium, 862);
});

test("counts identify the box, unknown packaging shows alternatives, repeats share rates", () => {
  const brand = "McDonald’s";
  for (const [n, kcal] of [[4, 170], [6, 250], [10, 410], [20, 830], [40, 1650]]) {
    for (const item of [n + "pc McNuggets", n + "-piece chicken McNuggets®", "McNuggets " + n + " pcs",
      "Chicken McNuggets " + n + " count", brand + " " + n + "ct chicken mcnuggets"]) {
      assert.deepEqual(calories(brand, item), [kcal]);
    }
  }
  for (const item of ["6 spicy McNuggets", "McNuggets 8 pc", "10 pc McNuggets combo", "10 nuggets", "McNuggets + fries"]) {
    assert.deepEqual(calories(brand, item), []);
  }
  assert.deepEqual(calories(brand, "McNuggets"), [170, 250, 410, 830, 1650]);
  assert.deepEqual(orderContext({ platform: "menu", items: [line(brand, "McNuggets")] }, new Map(), "US").facts, []);
  const sizes = order(line(brand, "6 pc McNuggets"), line(brand, "10 pc McNuggets"), line(brand, "6 pc McNuggets"));
  const refs = new Map();
  const confirmed = orderContext(sizes, refs, "US").facts;
  assert.deepEqual(confirmed.map((r) => r.kcal), [250, 410]);
  assert.equal(refs.size, 2);
  for (const row of confirmed) assert.equal(new URL(refs.get(row.id).url).hostname, "www.mcdonalds.com");
  assert.deepEqual(calories("Chick-fil-A", "12 ct nuggets"), []);
  assert.deepEqual(calories("McDonald's", "Big Mac®"), [580]);
});

test("do not transfer a recipe across uncertain photos, countries, brands or unsupported requests", () => {
  const burger = line("In-N-Out", "Hamburger");
  for (const region of [null, undefined, "", "us", "UK", "JP", "CA", "MX"]) {
    assert.deepEqual(orderContext(order(burger), new Map(), region).facts, []);
  }
  for (const confidence of [null, -1, 0, 91, 95.3, NaN, "100", 101, Infinity]) {
    assert.deepEqual(menuPortions(order({ ...burger, confidence }), [], "US"), []);
  }
  for (const scenario of [undefined, {}, order(), order(null), order(burger, null), order(...Array(7).fill(burger)),
    order(burger, line("Five Guys", "Hamburger")), order(burger, line("In-N-Out", "Hamburger", 90)),
    order(burger, line("In-N-Out", "x".repeat(91))), order(line("In-N-Out #132", "Hamburger"))]) {
    assert.deepEqual(menuPortions(scenario, [], "US"), []);
  }
  assert.equal(orderContext({ ...order(burger), platform: "review" }, new Map(), "US"), undefined);
  assert.deepEqual(calories("Chipotle", "chicken bowl <extra>", ["chicken"]), []);
  assert.deepEqual(calories("Chipotle", "bowl", ["private", "one", "two", "three", "four", "five", "chicken"]), []);
  assert.deepEqual(calories("Chipotle", "chicken bowl", ["sour cream with note", null, "x".repeat(101)]), [180]);
});

for (const mode of ["accurate", "search"]) {
  test(mode + " supplies bounded US portion rates in the existing investigation, including offline search", async () => {
    const complete = (...output) => Response.json({ status: "completed", output });
    const searches = [], requests = [];
    const result = await analyze({ mode, image: "/9j/YQ==", region: "US" }, "fixture", async (url, options) => {
      requests.push(url);
      const body = JSON.parse(options.body);
      if (body.text?.format?.name === "macro_check") throw Error("offline");
      if (body.tools?.[0].type === "web_search") {
        searches.push(body);
        throw Error("offline");
      }
      if (body.input.length === 1) {
        return complete({
          type: "function_call", name: "investigate", call_id: "bowl",
          arguments: JSON.stringify({
            order: order(line("Chipotle", "Chicken bowl"), line("Chipotle", "Private note 19421")),
            foods: ["chicken", "white rice", "black beans", "private note 19421"],
            question: "edible serving weight", view: null,
          }),
        });
      }
      const evidence = JSON.parse(body.input.at(-1).output[0].text).officialUSMenu;
      assert.match(evidence.units, /Never sum alternatives/);
      assert.doesNotMatch(JSON.stringify(evidence), /private|19421/i);
      const rows = evidence.perStandardItem;
      assert.deepEqual(rows.map((r) => r.kcal), [180, 210, 130]);
      return complete({ type: "message", content: [{ type: "output_text", text: JSON.stringify({
        name: "Chicken bowl", found: true, basis: "mixed", looksEaten: false, serving: "1 bowl",
        calories: rows.reduce((s, r) => s + r.kcal, 0), proteins: 44, carbohydrates: 62,
        fats: 12.5, fiber: 8, sodium: 870, uncertainty: 10, ingredients: [],
        references: [rows[0].id], display: null,
      }) }] });
    });
    assert.ok(requests.every((url) => url === "https://api.openai.com/v1/responses"));
    assert.equal(searches.length, 1);
    assert.doesNotMatch(JSON.stringify(searches), /19421|private|\/9j|image_url|base64/i);
    assert.equal(result.food.calories.amount, 520);
    assert.equal(result.menuPhoto, undefined);
  });
}
