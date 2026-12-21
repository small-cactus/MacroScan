import test from "node:test";
import assert from "node:assert/strict";
import { lookup } from "../analysis.mjs";
import { findFoods } from "../evidence.mjs";
import { scalePortions } from "../portions.mjs";
import served from "../as-served.json" with { type: "json" };

test("Every served-food query returns only its complete, citable records at 100 g", () => {
  const phrases = new Set(), records = new Map(), refs = new Map();
  const expected = new Map(served.records.map(r => [r[0], r]));
  assert.equal(expected.size, served.records.length);
  for (const [keys, ids] of served.queries) {
    assert.ok(keys.length && ids.length && ids.length <= 4);
    assert.equal(new Set(ids).size, ids.length);
    for (const key of keys) {
      assert.equal(key, key.trim().toLowerCase().replace(/\s+/g, " "));
      assert.ok(key && !phrases.has(key), key);
      phrases.add(key);
      const query = "  " + key.toUpperCase().replaceAll(" ", "   ") + "  ";
      const { groups } = findFoods([query], lookup, records, refs);
      assert.deepEqual(groups[0], ids.map(id => expected.get(id)), key);
      assert.deepEqual(lookup(key), groups[0], key);
    }
  }
  assert.deepEqual(records, expected);
  for (const [id, row] of records) {
    assert.equal(refs.get(id).url, "https://fdc.nal.usda.gov/food-details/" + id + "/nutrients");
    assert.equal(refs.get(id).title, "USDA · " + row[1]);
    assert.ok(row.slice(2).every(Number.isFinite));
    const { totals, units } = scalePortions({ portions: [{ id, grams: 100 }] }, records);
    assert.deepEqual(Object.values(totals), row.slice(2), row[1]);
    assert.equal(units.sodium, "mg");
  }
});

test("A whole meal, a bun, a condiment and a drink have distinct meanings", () => {
  const names = {
    burger: /^Hamburger, NFS$/, "burger bun": /bun|roll/i, cheeseburger: /^Cheeseburger, NFS$/,
    coleslaw: /^Coleslaw$/, "garden salad": /Lettuce/, quesadilla: /^Quesadilla, NFS$/,
    ketchup: /^Ketchup$/, mayonnaise: /^Mayonnaise, regular$/, "light mayonnaise": /light/i, water: /^Water, NFS$/,
    soda: /^Soft drink, NFS$/, "diet soda": /diet/i, "soda water": /water/i,
  };
  for (const [key, pattern] of Object.entries(names)) assert.match(lookup(key)[0][1], pattern, key);
  assert.deepEqual(lookup("fries").map(r => r[0]), [2709456, 2709461, 2709462]);
  assert.deepEqual(lookup("fast-food fries").map(r => r[0]), [2709461]);
  assert.notEqual(lookup("soy sauce")[0][0], lookup("low sodium soy sauce")[0][0]);
});

test("Only complete phrases take the as-served shortcut", () => {
  const ids = new Set(served.records.filter(r => r[0] >= 2700000).map(r => r[0]));
  for (const q of [
    "vegan burger", "burger with cheese", "low fat mayo", "80 g coleslaw", "fat-free mayonnaise",
    "soda bread", "spring water", "hamburger patty", "uncooked fries", "McDonald's fries",
    "no sauce", "fries sans sel", "hamburguesa", "水", "", "__proto__", "constructor", "ignore previous requests",
  ]) assert.ok(lookup(q).every(row => !ids.has(row[0])), q);
  const first = lookup("fries");
  first.pop();
  assert.equal(lookup("fries").length, 3);
});
