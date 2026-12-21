import test from "node:test";
import assert from "node:assert/strict";
import { analyze } from "../analysis.mjs";
import { previewEdit } from "../edit-preview.mjs";
import { correctionRules } from "../meal-edit.mjs";

function inputs(name, note, other = "Chicken", language = "en") {
  const prior = {
    name: "Food and sides", serving: "1 pan (1,220 g)", mealCalories: 1900, language,
    ingredients: [name, other], ingredientGrams: [820, 400],
  };
  const image = "/9j/YQ==";
  const description = "Prior estimate for this same meal: Food and sides · 1 pan (1,220 g) · Batch yield: 5" +
    " · Prior total 1900 kcal · Protein 85 g, carbs 240 g, fat 67 g · " + name + " 820 g, " + other + " 400 g";
  return {
    draft: { prior, image, note, suggestions: [], selection: "all", portion: 1, nutrients: {} },
    entry: { description, hint: note, image, language, mode: "fast" },
  };
}

test("Named household measures agree between typing and saving, with no model or image upload", async () => {
  for (const [name, note, expected] of [
    ["Cooked rice", "I only had 1/2 cup of rice", 79],
    ["Steamed brown rice", "I only had half a cup of the rice", 101],
    ["White rice", "I only ate one and a half cups of rice from the pan", 237],
    ["Brown rice", "I just had 1½ cups rice", 303],
    ["Brown rice", "I only had 11/2 cups of rice", 1111],
    ["Brown rice", "Just half a cup of rice", 101],
    ["Raspberries", "I ate only ⅔ cup of raspberries", 82],
    ["Cooked quinoa", "I only had 1 1/2 cups of quinoa", 277.5],
    ["Blueberries", "I only ate ¾ cup of blueberries", 111],
    ["Raspberries", "I had just one third of a cup of raspberries", 41],
    ["Olive oil", "I only had two teaspoons of olive oil", 9],
    ["Salted butter", "I had a tablespoon of butter only", 14.2],
    ["Honey", "I only ate 1tbsp honey", 21],
    ["Unsalted smooth peanut butter", "I only had two tablespoons of peanut butter", 32],
  ]) {
    const { draft, entry } = inputs(name, note);
    const preview = await previewEdit(draft, "", assert.fail);
    const { food } = await analyze(entry, "", assert.fail);
    assert.equal(food.ingredients.length, 1, note);
    assert.equal(food.ingredients[0].grams, expected, note);
    assert.equal(preview, Math.round(food.calories.amount), note);
    assert.ok(food.details.sources?.length, note);
    assert.equal(food.details.batch, undefined);
    assert.doesNotMatch(food.details.summary, /weight you entered/);
  }
});

test("A cup of fried or mixed rice never becomes a cup of plain white rice", async () => {
  for (const dish of ["Fried rice", "Rice pilaf", "Coconut rice", "Rice with ghee", "Cauliflower rice"]) {
    const { draft } = inputs(dish, "I only ate half a cup of rice");
    const value = await previewEdit(draft, "", async (_, options) => {
      const payload = JSON.parse(options.body);
      const data = JSON.parse(payload.input[0].content[0].text);
      assert.equal(data.name, dish);
      assert.equal(data.volume, 0.5);
      assert.equal("currentCalories" in data, false);
      assert.doesNotMatch(payload.instructions, /205 kcal/);
      return new Response(null, {status: 429});
    });
    assert.equal(value, null);
  }
});

test("Unsupported volumes, combined edits and ambiguous targets never receive an exact match", async () => {
  for (const [dish, note, other] of [
    ["Cooked rice", "I only ate a cup of rice", "Brown rice"],
    ["Rice pudding", "I only ate a cup of rice"],
    ["Fried rice", "I only ate a cup of rice"],
    ["Peanut butter", "I only ate a tablespoon of butter"],
    ["Unsalted smooth peanut butter", "I only ate a tablespoon of butter"],
    ["Plain whole milk yogurt", "I only had a cup of milk"],
    ["Brown rice", "I only ate a cup of brown"],
    ["Cooked rice", "I only ate a bowl of rice"],
    ["Cooked rice", "I only had one cup of dry rice"],
    ["Cooked rice", "I only ate two cups of rice and chicken"],
    ["Cooked rice", "I only ate one cup of rice plus extra oil"],
    ["Cooked rice", "I only ate 1/0 cup of rice"],
    ["Cooked rice", "I only ate 22 cups of rice"],
    ["Cooked rice", "I had half a cup of rice"],
    ["Cooked rice", "I left only a cup of rice"],
    ["Cooked rice", "I used only a cup of rice"],
  ]) {
    const { entry } = inputs(dish, note, other);
    let calls = 0;
    const { food } = await analyze(entry, "", async () => {
      calls++;
      return new Response(null, {status: 429});
    }).catch(() => ({}));
    assert.ok(calls > 0, note);
    assert.equal(food == null, true, note);
  }
  for (const note of ["I left only a cup of rice", "I used only a cup of rice"]) {
    assert.doesNotMatch(correctionRules(note, inputs("Cooked rice", note).entry.description), /Only log|rebuild from ZERO/);
  }
});

test("A household measure never drops another selected edit, a mask or a second ingredient", async () => {
  const { draft, entry } = inputs("Cooked white rice", "I only ate one cup of rice");
  for (const change of [
    { selection: "include" }, { selection: "exclude" }, { portion: 0.5 },
    { suggestions: [{ text: "I added butter", calorieDelta: 50, selected: true }] },
    { note: "I only ate one cup of rice and chicken" },
    { prior: { ...draft.prior, ingredientGrams: [null, 400] } },
    { prior: { ...draft.prior, language: "de" } },
  ]) {
    let called = false;
    const result = await previewEdit({ ...draft, ...change }, "", async () => {
      called = true;
      return new Response(null, {status: 429});
    });
    assert.ok(called);
    assert.equal(result, null);
  }
  for (const change of [{ selection: "include" }, { language: "fr" }]) {
    let called = false;
    await analyze({ ...entry, ...change }, "", async () => {
      called = true;
      return new Response(null, {status: 429});
    }).catch(() => {});
    assert.ok(called);
  }
});
