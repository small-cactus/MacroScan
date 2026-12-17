import test from "node:test";
import assert from "node:assert/strict";
import { presentation, journalCopy } from "../meal-copy.mjs";

const sample = {
  name: " Salmon bowl ",
  serving: "1 bowl (340g)",
  ingredients: [],
  summary: "Estimated based on the provided photo. Assumed a cup of cooked rice.",
};
test("A journal row contains one food name, an optional edible weight and a useful note", () => {
  const items = [
    { name: "**Grilled salmon**", grams: 135, description: "Grilled salmon, 135g, cooked." },
    { name: "white rice", grams: 160, description: "1 cup, cooked" },
    { name: "Avocado", grams: 45, description: "~ 45g" },
    { name: " Oil ", grams: null, description: "Unknown" },
  ];
  const result = journalCopy({ ...sample, ingredients: items });
  assert.equal(result.serving, "1 bowl (340 g)");
  assert.equal(result.summary, "Assumed a cup of cooked rice.");
  assert.deepEqual(result.ingredients, [
    { name: "Grilled salmon", description: "", grams: 135 },
    { name: "White rice", description: "1 cup, cooked", grams: 160 },
    { name: "Avocado", description: "", grams: 45 },
    { name: "Oil", description: "", grams: null },
  ]);
});

test("A missing amount stays unknown and the package basis stays intact", () => {
  for (const grams of [undefined, null, 0, -1, Infinity, NaN, 10001, "15"]) {
    assert.deepEqual(presentation({ name: "2% milk", grams, description: "Per 100g" }), {
      name: "2% milk",
      description: "Per 100 g",
      grams: null,
    });
  }
  assert.equal(presentation({ name: "Yogurt", grams: 200, description: "2 × 100g" }).description, "2 × 100 g");
  assert.equal(presentation({ name: "Chips", description: "Per 100 g", grams: 100 }).description, "Per 100 g");
  assert.equal(presentation({ name: "Honey", grams: 0.25, description: "0.25 g" }).grams, 0.25);
  assert.equal(presentation({ name: "Egg", description: "2 eggs" }).description, "2 eggs");
});

test("Formatting keeps accents, non-Latin copy, brand spelling and useful counts", () => {
  for (const name of ["Crème fraîche", "김치", "豆腐", "أرز", "हम्मस", "Chobani", "Açaí", "B12", "魚🐟"]) {
    assert.equal(presentation({ name: "• " + name }).name, name);
  }
  assert.equal(presentation({ name: "**rice** (150 g)", grams: 150 }).name, "Rice");
  assert.equal(presentation({ name: "Rice", description: "Rice — 1 cup cooked" }).description, "1 cup cooked");
  assert.equal(presentation({ name: "Tomato", description: "Tomato sauce" }).description, "Tomato sauce");
  assert.equal(
    presentation({ name: "Berries", description: "[Fresh](https://example.org/) [1]" }).description,
    "Fresh",
  );
  assert.equal(presentation({ name: " -  " }), null);
  assert.throws(() => journalCopy({ ...sample, serving: "N/A" }), /invalid_result/);
  assert.throws(() => journalCopy({ ...sample, name: "\n" }), /invalid_result/);
  assert.equal(journalCopy({ ...sample, summary: "油は小さじ1杯です。" }).summary, "油は小さじ1杯です。");
  for (const value of ["n/a", "none", "-", "Unknown", "undefined", null])
    assert.equal(journalCopy({ ...sample, summary: value }).summary, "");
});

test("Text bounds are stable for long, messy and multilingual model output", () => {
  for (const piece of ["Kale ", "鮭", "🥗", "عربي ", "café ", "e\u0301"]) {
    const raw = piece.repeat(1200);
    const view = journalCopy({ ...sample, summary: raw, ingredients: [{ name: raw, description: raw }] });
    for (const [value, n] of [
      [view.summary, 260],
      [view.ingredients[0].name, 84],
      [view.ingredients[0].description, 112],
    ]) {
      assert.ok([...value].length <= n && !value.includes("\uFFFD"));
    }
  }
});
