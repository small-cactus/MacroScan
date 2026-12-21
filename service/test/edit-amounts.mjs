import test from "node:test";
import assert from "node:assert/strict";
import { editSuggestions } from "../edit-suggestions.mjs";
import { previewEdit } from "../edit-preview.mjs";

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
