import test from "node:test";
import assert from "node:assert/strict";
import { analyze } from "../analysis.mjs";
import { previewEdit } from "../edit-preview.mjs";
import { correctionRules, pieceShare, wholeShare } from "../meal-edit.mjs";

const prior = {
  name: "Dinner", serving: "1 plate (480 g)", language: "en", mealCalories: 864,
  ingredients: ["Family stew", "Spinach"], ingredientGrams: [360, 120],
};
const description = "Prior estimate for this same meal: Dinner · 1 plate (480 g) · Prior total 864 kcal" +
  " · Protein 48 g, carbs 96 g, fat 32 g · Family stew 360 g, Spinach 120 g";
const draft = { prior, image: "/9j/YQ==", selection: "all", suggestions: [], portion: 1, nutrients: {} };
const entry = { description, image: draft.image, mode: "fast", language: "en" };
function ingredients(fraction, p = prior) {
  return p.ingredients.map((name, i) => ({ name, id: null, description: "", grams: p.ingredientGrams[i] * fraction }));
}
function simulated(rows = ingredients(0.5), fields = {}) {
  const result = {
    found: true, looksEaten: false, name: "Dinner", serving: "Smaller serving", summary: "",
    ingredients: rows, basis: "mixed", calories: 332, proteins: 20, carbohydrates: 27, fats: 16,
    fiber: 4, sodium: 340, uncertainty: 25, references: [], ...fields,
  };
  return async () => Response.json({ status: "completed", output: [{ content: [{ type: "output_text", text: JSON.stringify(result) }] }] });
}

test("Whole meals use the same denominator as the live preview and only scale the prior once", async () => {
  for (const [note, scale] of [
    ["I only ate half", 1/2], ["I just ate 1/3 of that", 1/3], ["I had a third of my plate", 1/3],
    ["I left 25% of this meal", 3/4], ["I finished half", 1/2], ["I ate ¾ of it", 3/4],
    ["I left a quarter of the tray", 3/4], ["I split this evenly with two other people", 1/3],
    ["I split it with a friend", 1/2], ["My partner and I split it equally.", 1/2],
    ["I ate 2 of the 3 servings", 2/3], ["I ate 1/12 of it", 1/12],
  ]) {
    const expected = Math.round(864 * scale);
    assert.equal(await previewEdit({ ...draft, note }, "", assert.fail), expected, note);
    assert.ok(correctionRules(note, description).includes(expected + " kcal total"), note);
    for (const basis of ["components", "mixed"]) {
      const { food } = await analyze({ ...entry, hint: note }, "", simulated(ingredients(scale).reverse(), { basis }));
      assert.equal(food.calories.amount, expected, note);
      for (const [key, value] of [["proteins",48], ["carbohydrates",96], ["fats",32]])
        assert.equal(food[key].amount, Math.round(value * scale * 10) / 10);
      assert.equal(food.sodium.amount, 340);
      assert.equal(food.fiber.amount, 4);
    }
  }
  for (const [note, kcal, total] of [["I ate 58%", 25, 15], ["I left 90%", 95, 10]]) {
    assert.equal(await previewEdit({ ...draft, prior: { ...prior, mealCalories: kcal }, note }, "", assert.fail), total);
  }
});

test("An explicit count can refer to the pictured food without re-estimating or dividing by the batch", async () => {
  const prior = { name: "Chicken nuggets", serving: "12 nuggets (192 g)", language: "en", mealCalories: 600,
    ingredients: ["Chicken nuggets"], ingredientGrams: [192] };
  const description = "Prior estimate for this same meal: Chicken nuggets · 12 nuggets (192 g) · Batch yield: 3" +
    " · Prior total 600 kcal · Protein 36 g, carbs 42 g, fat 32 g · Chicken nuggets 192 g";
  for (const [note, n] of [["I had four nuggets",4], ["2 of the 12 nuggets",2], ["I left one nugget",11],
      ["I only had 2 of them",2], ["I ate 5",null]]) {
    if (!n) {
      assert.equal(pieceShare(note, prior.serving, prior.name, prior.ingredients), undefined);
      continue;
    }
    assert.equal(await previewEdit({ ...draft, prior, servings: 3, note }, "", assert.fail), n * 50);
    assert.ok(correctionRules(note, description).includes(n * 50 + " kcal total"));
    const { food } = await analyze({ ...entry, description, hint: note }, "", simulated(ingredients(n / 12, prior),
      { name: prior.name, serving: n + " nuggets" }));
    assert.equal(food.calories.amount, n * 50);
    assert.equal(food.proteins.amount, n * 3);
  }
});

test("No whole-meal shortcut for edits to one food, additions, uncertain counts or changes of preparation", () => {
  for (const note of ["I left a quarter of the rice", "half a cup", "Only half the chicken", "I ate half and no sauce",
    "I added half", "I used half", "I didn't eat half", "between 1/4 and 1/2", "I had 60% of the dessert",
    "I shared half the fries with him", "I had 2 out of 4 dumplings but left the dip", "I ate 1/0", "I had half a sandwich"])
    assert.equal(wholeShare(note), undefined, note);
  for (const [note, serving, name = "Tacos", items = ["Beef tacos"]] of [
    ["I had two tacos","4 tacos with a side"], ["I ate one taco","4 tacos (200 g)","Tacos with chips"],
    ["I only ate two tacos","4 tacos","Tacos",["Tacos","Rice"]], ["I had 2 of the 6 tacos","4 tacos"],
    ["I had 2 tacos and an extra tortilla","4 tacos"], ["I had one piece","4 tacos"], ["3 tacos","4 tortillas"],
    ["I had 2 tacos", "1 serving, about 4 tacos"], ["I only ate 5 tacos", "4 tacos"], ["I only ate one taco", "4 tacos each"],
    ["one egg","2 eggs","Breakfast",["Bacon"]], ["I had a bite","5 bites","Chocolate bites",["Brownie bites"]],
  ]) assert.equal(pieceShare(note, serving, name, items), undefined, note);
});

test("Ambiguous or mismatched evidence leaves the independent result intact", async () => {
  const [a, b] = ingredients(1/2);
  for (const [patch, items, fields] of [
    [{ hint: "I only ate half of the spinach" }], [{ hint: "I had half without cheese" }],
    [{ description: description + " · " + "x".repeat(798 - description.length - 3) }],
    [{ description: description.replace("Family stew 360 g", "Family stew 360 g with sauce") }],
    [{ description: description.replace("Protein 48", "Protein 300") }],
    [{ selection: "include" }], [{ language: "fr" }], [{},[a]], [{},[a, a]],
    [{},[a, {...b, grams:65}]], [{},[a, {...b, name:"Rice"}]], [{},[a, {...b, grams:null}]],
    [{},undefined,{basis:"label"}], [{},undefined,{totalGrams:395}],
  ]) {
    const { food } = await analyze({ ...entry, hint:"I had half", ...patch }, "", simulated(items, fields));
    assert.equal(food.calories.amount,332);
  }
});
