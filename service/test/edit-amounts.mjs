import test from "node:test";
import assert from "node:assert/strict";
import { editSuggestions } from "../edit-suggestions.mjs";
import { previewEdit } from "../edit-preview.mjs";
import { analyze } from "../analysis.mjs";
import { measureChange } from "../estimator.mjs";

const prior = {
  language: "en", name: "Rice and salmon", serving: "1 plate", mealCalories: 580,
  ingredients: ["Salmon", "Steamed white rice", "Olive oil", "Ranch dressing"],
  ingredientGrams: [110, 165, 10, 40],
};
const options = (text, target, calorieDelta) => ({ text, target, calorieDelta });
const ask = async (meal, ...edits) => editSuggestions(meal, "", {model: "fixture"}, async () =>
  Response.json({status: "completed", output: [{content: [{type: "output_text", text: JSON.stringify({edits})}]}]}));
const draft = (meal, note) => ({
  prior: meal, note, image: "/9j/YQ==", selection: "all", portion: 1, suggestions: [], nutrients: {},
});

test("A fraction of one prepared food changes only that food in chips, the editor and a verified save", async () => {
  const meal = { ...prior, name: "Chicken and rice", mealCalories: 570,
    ingredients: ["Grilled chicken breast", "Cooked white rice"], ingredientGrams: [125, 180] };
  const description = "Prior estimate for this same meal: Chicken and rice · 1 bowl · Prior total 570 kcal · " +
    "Protein 47 g, carbs 63 g, fat 15 g · Grilled chicken breast 125 g, Cooked white rice 180 g";
  const rice = options("I left a third of the rice", "Rice", -180);
  const same = options("I had half the rice", "Side", -80);
  assert.deepEqual(await ask(meal, rice, same), [{ text: rice.text, calorieDelta: -78 }]);
  for (const [note, expected] of [[rice.text, 492], ["I had two thirds of my rice", 492],
    ["I ate ⅔ of the rice.", 492], ["I left 25% of the chicken", 523],
    ["I had half the chicken breast", 476], ["I ate 1/2 my chicken", 476],
    ["I only ate half the rice", 117]]) {
    for (const image of [undefined, "/9j/YQ=="]) {
      assert.equal(await previewEdit({ ...draft(meal, note), image }, "", assert.fail), expected, note);
    }
  }
  for (const [basis, chicken, grams, total] of [
    ["components", 125, 120, 492], ["mixed", 125, 120, 492], ["mixed", 105, 120, 480],
    ["mixed", 125, 90, 480], ["label", 125, 120, 480],
  ]) {
    const response = await analyze({ description, hint: rice.text, mode: "fast", language: "en", image: "/9j/YQ==" },
      "", async (_, opts) => {
        const { instructions } = JSON.parse(opts.body);
        assert.match(instructions, /replace 180 g with 120 g/);
        assert.match(instructions, /Use 492 kcal/);
        const data = {
          found: true, looksEaten: false, name: meal.name, serving: "1 bowl", summary: "",
          ingredients: meal.ingredients.map((name, i) => ({name, grams: i ? grams : chicken, id: null, description: ""})),
          basis, calories: 480, proteins: 43, carbohydrates: 42, fats: 15, fiber: 7, sodium: 411,
          uncertainty: 22, references: [],
        };
        return Response.json({status:"completed", output:[{content:[{type:"output_text",text:JSON.stringify(data)}]}]});
      });
    assert.equal(response.food.calories.amount, total, basis);
    assert.equal(response.food.ingredients[0].grams, chicken);
    assert.equal(response.food.sodium.amount, 411);
    assert.equal(response.food.fiber.amount, 7);
  }
});

test("A weighed side can replace, increase or reduce a meal without a model preview", async () => {
  const meal = { ...prior, name: "Chicken and rice", mealCalories: 570,
    ingredients: ["Grilled chicken breast", "Cooked white rice"], ingredientGrams: [125, 180] };
  for (const [note, expected] of [
    ["I had 30g of the rice", 375], ["The rice weighed 30 grams, the rest was right.", 375],
    ["I ate another 30g of rice", 609], ["I added 30 g of the rice", 609],
    ["I ate 30g more of my rice", 609], ["Add 0.03 kg cooked white rice", 609],
    ["I left 30 grams of rice", 531], ["Remove 30 g rice", 531],
    ["I had an extra 2 oz of rice", 644], ["I left ½ ounce of rice", 552],
    ["I ate 1 1/2 ounces of rice", 391], ["I used .25 lb of rice", 483],
    ["I only ate 30g of rice", 39],
  ]) {
    for (const image of [undefined, "/9j/YQ=="]) {
      assert.equal(await previewEdit({ ...draft(meal, note), image }, "", assert.fail), expected, note);
    }
  }
  const items = meal.ingredients.map((name, i) => ({ name, grams: meal.ingredientGrams[i] }));
  for (const note of [
    "I only ate 30g of rice", "I left 180g of rice", "I left 190g of rice", "I added 30 g",
    "I added 30 grams of rice and skipped the chicken", "I had 30 g of rice instead of chicken",
    "I had ½ fl oz of rice", "I left an extra 0.1 kg of rice", "I added 30g of rice to the pot",
    "I added 3/0 oz rice", "I had 0 oz rice", "I added 12 kg of rice", "I used 3 oz of grilled",
    "I added 5 oz of raw rice", "I had 4 oz of the chicken skin", "I had 20 grams of protein",
  ]) assert.equal(measureChange(note, items, 570), undefined, note);
  assert.equal(measureChange("Add 15 g of rice", [...items, { name: "Brown rice", grams: 20 }], 570), undefined);
  assert.equal(measureChange("Add 15 g of rice", [{ name: "Soup", grams: 300 }, { name: "Rice", grams: 50 }], 570), undefined);
});

test("Use the verified weight difference once even when the returned meal total drifts", async () => {
  const description = "Prior estimate for this same meal: Chicken and rice · 1 bowl · Prior total 570 kcal · " +
    "Protein 47 g, carbs 63 g, fat 15 g · Grilled chicken breast 125 g, Cooked white rice 180 g";
  for (const [hint, target, total] of [
    ["I had another 30g of rice", 210, 609], ["I left 30g of rice", 150, 531], ["I had 30g of rice", 30, 375],
  ]) {
    for (const [basis, grams, chicken, expected] of [
      ["components", target, 125, total], ["mixed", target, 125, total], ["mixed", target + 12, 125, 450],
      ["components", target + 12, 125, 450], ["components", target, 140, 450],
      ["mixed", target, 140, 450], ["label", target, 125, 450],
    ]) {
      const result = await analyze({ description, hint, mode: "fast", language: "en", image: "/9j/YQ==" },
        "", async (_, opts) => {
          const { instructions } = JSON.parse(opts.body);
          assert.ok(instructions.includes("replace 180 g with " + target + " g"));
          assert.ok(instructions.includes("Use " + total + " kcal"));
          const data = {
            found: true, looksEaten: false, name: "Chicken and rice", serving: "1 bowl", summary: "",
            ingredients: [{ name: "Grilled chicken breast", grams: chicken, id: null, description: "" },
              { name: "Cooked white rice", grams, id: null, description: "" }],
            basis, calories: 450, proteins: 43, carbohydrates: 42, fats: 15, fiber: 7, sodium: 411,
            uncertainty: 22, references: [],
          };
          return Response.json({status:"completed", output:[{content:[{type:"output_text",text:JSON.stringify(data)}]}]});
        });
      assert.equal(result.food.calories.amount, expected, hint);
      if (expected === total) assert.equal(result.food.proteins.amount, Math.round((47 + (target - 180) * 0.0269) * 10) / 10);
    }
  }
});

test("Side fractions need one unambiguous, separate, measured ingredient", () => {
  const items = [{ name: "Curry", grams: 200 }, { name: "Steamed brown rice", grams: 150 }];
  const note = "I ate half the rice";
  for (const text of ["I only ate half the rice", "I just ate half the rice", "I left half the rice and curry",
    "I had a third of the brown", "I had 1/0 rice", "I left 3/2 of the rice", "I ate half my plate",
    "I had half the rice with sauce", "I used half the rice instead of quinoa", "I ate half the rice only"]) {
    assert.equal(measureChange(text, items, 540), undefined, text);
  }
  for (const rows of [[items[1]], [...items, {name:"White rice", grams:20}],
    [items[0], { name: "Steamed rice", grams: null }], [items[0], { name: "Rice pudding", grams: 90 }],
    [items[0], { name: "Fried rice", grams: 90 }]]) assert.equal(measureChange(note, rows, 540), undefined);
  assert.equal(measureChange("I had half my milk", [items[0], { name:"Plain whole milk yogurt", grams:190 }], 540), undefined);
  assert.equal(measureChange("I ate half the eggs", [items[0], { name:"Scrambled eggs", grams:110 }], 540, ["noOil"]), undefined);
  assert.equal(measureChange(note, items, 70), undefined);
});

test("Half an ingredient is half of its listed amount in both a suggestion and a typed edit", async () => {
  const oil = options("I used half the oil", "Cooking oil", -90);
  const ranch = options("I used half the ranch", "Dip", -155);
  const set = await ask(prior, oil, ranch);
  assert.deepEqual(set, [{text: oil.text, calorieDelta: -44}, {text: ranch.text, calorieDelta: -86}]);
  for (const edit of set) {
    for (const image of [undefined, "/9j/YQ=="]) {
      assert.equal(await previewEdit({ ...draft(prior, edit.text), image }, "", assert.fail),
        prior.mealCalories + edit.calorieDelta);
    }
  }
  const both = set.map(s => ({...s, selected: true}));
  assert.equal(await previewEdit({ ...draft(prior, oil.text), suggestions: both }, "", assert.fail), 450);
});

test("No invented removal, contradictory sign, negligible change or duplicate reduction", async () => {
  const tiny = { ...prior, ingredientGrams: [110, 165, 3, 40] };
  const oil = options("I used half the oil", "Oil", -60);
  const other = options("My salmon was breaded", "Salmon", 110);
  assert.deepEqual(await ask(tiny, oil, other), [{text:other.text, calorieDelta:110}]);
  assert.deepEqual(await ask(prior, oil, options("I skipped the olive oil", "Olive oil", -75)),
    [{text: oil.text, calorieDelta: -44}]);
  assert.deepEqual(await ask(prior, options("I skipped the butter","Butter",-70),
    options("I added honey","Honey",-70)), []);
  assert.deepEqual(await ask(prior, options("I didn't use the oil","Oil",45)), []);
  assert.deepEqual(await ask(prior, options("I used half the oil","Oil",40)), []);
  const excluded = {...prior, ingredients: ["Chicken", "Rice"], ingredientGrams: [120,170],
    homeDefaults: ["noOil","noDressing"], editClues: ["Could be oil", "Dressing"]};
  assert.deepEqual(await ask(excluded, oil, options("I skipped the dressing","Dressing",-70)), []);
});

test("A measured reduction requires a unique standalone ingredient, never a compound food or a partial word", async () => {
  const butter = options("I used half the butter", "Butter", -90);
  for (const name of ["Peanut butter", "Almond butter", "Butternut squash", "Butter chicken"]) {
    assert.deepEqual(await ask({...prior, ingredients:["Toast",name], ingredientGrams:[70,30]}, butter), []);
  }
  const meal = { ...prior, ingredients: ["Bread", "Mayonnaise"], ingredientGrams: [70, 14] };
  const half = options("I used half the mayo", "Mayo", -95);
  assert.deepEqual(await ask(meal, half), [{text: half.text, calorieDelta: -48}]);
  const nonEnglish = { ...meal, language: "es" };
  assert.deepEqual(await ask(nonEnglish, options("Usé la mitad de la mayonesa", "Mayonesa", -44)),
    [{text: "Usé la mitad de la mayonesa", calorieDelta: -44}]);
  const sandwich = options("I left the outer crust","Crust",-82);
  assert.deepEqual(await ask(prior, sandwich), [{text:sandwich.text, calorieDelta:-82}]);
  for (const change of [
    { selection:"exclude" }, { portion:0.5 }, { prior:nonEnglish },
    { prior:{...meal,ingredientGrams:[70,null]} },
    { prior:{...meal,ingredients:["Mayonnaise", "Mayo"]} },
    { prior:{...meal,ingredients:["Ham with mayo","Bread"]} },
    { note:"I used half the mayo and added cheese" },
    { note:"I only ate half the mayo" },
    { suggestions:[{text:"I added cheese", calorieDelta:70, selected:true}] },
  ]) {
    let calls=0;
    const result=await previewEdit({...draft(meal,half.text),...change},"",async()=>{
      calls++;
      return new Response(null, {status:429});
    });
    assert.equal(result,null);
    assert.ok(calls > 0);
  }
});

test("Suggested household quantities use the same portion and direction as typing", async () => {
  const less = options("I had half a cup of rice", "Rice", -190);
  const more = options("I added half a cup of rice", "Extra rice", 90);
  const meal = {...prior, ingredients:["Salmon", "Steamed white rice"], ingredientGrams:[110, 165]};
  for (const [suggestion, expected] of [[less, -112], [more, 103]]) {
    const edits = await ask(meal, suggestion);
    assert.deepEqual(edits, [{text:suggestion.text, calorieDelta:expected}]);
    assert.equal(await previewEdit(draft(meal,suggestion.text),"",assert.fail), 580 + expected);
  }
  assert.equal((await ask(meal,less,more)).length, 1);
});

test("Milk changes use just the listed dairy, with no upsell to a full cup or a second drink", async () => {
  const coffee = {
    name:"Iced coffee", language:"en", mealCalories:50, serving:"1 glass",
    ingredients:["Brewed coffee", "Whole milk"], ingredientGrams:[380,40],
  };
  const skim = options("I used skim milk", "Milk", -105);
  const same = options("My coffee had whole milk", "Dairy", 65);
  assert.deepEqual(await ask(coffee, skim, same), []);
  for (const [note,k] of [["I used skim milk",39], ["My milk was skim",39], ["I used 2% milk",46],
    ["I used 1% milk instead of whole milk",42], ["My coffee had whole milk",50]]) {
    assert.equal(await previewEdit(draft(coffee,note),"",assert.fail),k);
  }
  const large = {...coffee, name:"Latte", mealCalories:225, ingredientGrams:[80,350]};
  assert.deepEqual(await ask(large,skim), [{text:skim.text,calorieDelta:-94}]);
  assert.equal(await previewEdit(draft(large,skim.text),"",assert.fail),131);
  const changed = {...large, ingredients:["Espresso","Skim milk"], mealCalories:125};
  assert.deepEqual(await ask(changed,options("My milk was whole","Milk",55)),[{text:"I used whole milk",calorieDelta:95}]);
});

test("Don't apply a dairy rate to a composite, ambiguous drink, new addition or selected prior change", async () => {
  const meal = {...prior, name:"Cereal", ingredients:["Cereal","Whole milk"], ingredientGrams:[40,205]};
  for (const change of [
    {prior:{...meal, ingredients:["Cereal","Whole milk yogurt"]}},
    {prior:{...meal, ingredients:["Latte","Coffee with whole milk"]}},
    {prior:{...meal, ingredients:["Banana","Chocolate milk"]}},
    {prior:{...meal, ingredients:["Almond milk","Whole milk"]}},
    {prior:{...meal, ingredients:["2% milk","Whole milk"]}},
    {prior:{...meal, ingredientGrams:[40,null]}}, {prior:{...meal, language:"es"}},
    {note:"I used skim milk and a little sugar"}, {note:"I added skim milk"}, {note:"My latte had skim milk"},
    {note:"I drank oat milk"}, {note:"I did not use skim milk"}, {selection:"exclude"}, {portion:0.5},
    {suggestions:[{text:"I added sugar",calorieDelta:40,selected:true}]},
  ]) {
    let calls=0;
    const est = await previewEdit({...draft(meal, "I used skim milk"),...change},"",async()=>{
      calls++;
      return new Response(null,{status:429});
    });
    assert.equal(est,null);
    assert.equal(calls,1);
  }
});

test("Editing a measured side keeps the rest of a described Swift photo intact", async () => {
  const prefix = "Prior estimate for this same meal: Chicken and rice · 1 bowl · Prior total 570 kcal · " +
    "Protein 47 g, carbs 63 g, fat 15 g · Grilled chicken breast 125.0 g Thick, charred slices, Cooked white rice 180.0 g";
  const meal = { ...prior, name: "Chicken and rice", mealCalories: 570,
    ingredients: ["Grilled chicken breast", "Cooked white rice"], ingredientGrams: [125,180] };
  for (const [hint, grams, kcal] of [
    ["I had half the rice", 90, 453],
    ["I left 30g of rice", 150, 531],
    ["I had another 30g of rice", 210, 609],
    ["I had 30g of rice", 30, 375],
    ["I had half a cup of rice", 79, 439],
  ]) {
    assert.equal(await previewEdit(draft(meal, hint), "", assert.fail), kcal, hint);
    for (const [before, after, chicken, change, expected, id = null] of [
      ["", "", 125, 0, kcal], ["Cooked", "Steamed white rice", 125, 0, kcal],
      ["Boiled", "", 125, 0, kcal], ["Stir-fried", "Cooked", 125, 0, 450],
      ["Steamed", "Boiled brown rice", 125, 0, 450], ["Raw", "", 125, 0, 450],
      ["Cooked with butter", "", 125, 0, 450], ["Cooked", "Made with oil", 125, 0, 450],
      ["Cooked", "Cooked", 127, 0, 450], ["Cooked", "", 125, -4, 450],
      ["Cooked", "", 125, 0, 450, 168917], ["Cooked, Sauce", "", 125, 0, 450],
    ]) {
      const description = (prefix + " " + before).trim() + " · Chicken over rice";
      const data = {
        found: true, looksEaten: false, name: meal.name, serving: "1 bowl", summary: "",
        ingredients: [{ name: meal.ingredients[1], grams: grams + change, id, description: after },
          { name: meal.ingredients[0], grams: chicken, id: null, description: "Grilled" }],
        basis: "mixed", calories: 450, proteins: 43, carbohydrates: 42, fats: 15, fiber: 7, sodium: 411,
        uncertainty: 22, references: [],
      };
      const { food } = await analyze({ mode: "fast", image: "/9j/YQ==", language: "en", hint, description }, "",
        async () => Response.json({ status: "completed", output: [{ content: [{ type: "output_text", text: JSON.stringify(data) }] }] }));
      assert.equal(food.calories.amount, expected, [hint, before, after, chicken, change, id].join("/"));
      assert.equal(food.ingredients.find(i => i.name === meal.ingredients[0]).grams, chicken);
      if (expected === kcal) {
        assert.equal(food.proteins.amount, Math.round((47 + (grams - 180) * 0.0269) * 10) / 10);
        assert.equal(food.fiber.amount, 7);
        assert.equal(food.sodium.amount, 411);
      }
    }
  }
});

test("A portion correction on a photographed side checks how it was prepared", async () => {
  for (const [name, description, kcal, conflict] of [
    ["Avocado", "Diced, fresh", 468, "Guacamole"],
    ["Banana", "Sliced", 482, "Dried"],
    ["Whole milk", "A splash", 488, "Fat-free"],
    ["Grilled chicken breast", "Cooked", 470, "Fried"],
    ["Hard-boiled egg", "One large egg", 469, "Scrambled with butter"],
    ["Steamed brown rice", "Boiled brown rice", 475, "Cooked white rice"],
  ]) {
    const hint = "I ate 30g of " + name;
    for (const [note, returned, expected] of [[description, "", kcal], [description, description, kcal],
      [conflict, "", 404], [description, conflict, 404]]) {
      const before = "Prior estimate for this same meal: Breakfast · 1 plate · Prior total 500 kcal · " +
        "Protein 30 g, carbs 50 g, fat 20 g · Toast 100.0 g Two slices, " + name + " 50.0 g " + note;
      const reply = {
        found: true, looksEaten: false, name: "Breakfast", serving: "1 plate", summary: "",
        ingredients: [{ name: "Toast", grams: 100, id: null, description: "Two slices" },
          { name, grams: 30, id: null, description: returned }],
        basis: "components", calories: 404, proteins: 23, carbohydrates: 42, fats: 16, fiber: 2, sodium: 400,
        uncertainty: 22, references: [],
      };
      const { food } = await analyze({ mode: "fast", image: "/9j/YQ==", language: "en", hint, description: before }, "",
        async () => Response.json({ status: "completed", output: [{ content: [{ type: "output_text", text: JSON.stringify(reply) }] }] }));
      assert.equal(food.calories.amount, expected, [hint, note, returned].join("/"));
    }
  }
});
