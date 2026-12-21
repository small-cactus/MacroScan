import { test } from "node:test";
import assert from "node:assert/strict";
import { analyze, validate } from "../analysis.mjs";
import { mealQuestion, validDefaults } from "../meal-context.mjs";
import { defaultProfile } from "../profile.mjs";
import { editSuggestions, validEditSummary } from "../edit-suggestions.mjs";
import { previewEdit, validPreview } from "../edit-preview.mjs";
import { repeatStaple } from "../estimator.mjs";

const image = "/9j/YQ==";
const draft = {
  note: "I got one more servicing of rice", portion: 1, suggestions: [], selection: "all",
  prior: { name: "Tofu bowl", serving: "1 bowl", language: "en", ingredients: ["Rice", "Tofu"],
    ingredientGrams: [150, 240], mealCalories: 580 },
  nutrients: { protein: 36, carbs: 60, fat: 16 },
};
const completed = data => Response.json({ status: "completed", output: [
  { type: "message", content: [{ type: "output_text", text: JSON.stringify(data) }] },
] });

test("Only explicit, typed repeats may acknowledge a saved serving or estimate a single increment", async () => {
  for (const mode of ["fast", "accurate", "search"]) {
    const whole = { mode, useSavedPortion: true };
    assert.ok(validate(whole));
    assert.deepEqual(await analyze(whole, "", assert.fail), { reused: true });
    for (const extra of [{image}, {hint:"add"}, {description:"rice"}, {componentGrams:100}, {selection:"include"},
      {homeDefaults:["noOil"]}, {barcode:"123456789012"}, {cameraEvidence:{}}, {useSavedPortion:"yes"}]) {
      assert.equal(validate({...whole, ...extra}), false);
    }
    for (const grams of [0, null, -1, NaN, Infinity, true, "100", {}, [], 10001]) {
      assert.equal(validate({ mode, description: "rice", componentGrams: grams }), false);
    }
  }
});

test("One extra prepared component uses its actual portion, including a corrected half serving", async () => {
  for (const mode of ["fast", "accurate", "search"]) {
    for (const [name, rate] of [["Rice",130],["Steamed white rice",130],["Cooked brown rice",123],
      ["Grilled chicken breast",151],["Cooked quinoa",120]]) {
      for (const portion of [0.5, 1]) {
        const grams = 153.7 * portion;
        const component = {name, grams};
        const data = {...draft, component, portion};
        assert.ok(validPreview(data));
        const answer = await analyze({ mode, description: name, componentGrams: grams }, "", assert.fail);
        const {food} = answer;
        assert.equal(food.calories.amount, Math.round(grams * rate / 100));
        assert.equal(food.ingredients.length, 1);
        assert.equal(food.ingredients[0].grams, grams);
        assert.equal(food.details.sources.length, 1);
        assert.equal(await previewEdit(data, "", assert.fail), 580 * portion + food.calories.amount);
      }
    }
  }
  for (const name of ["fried rice", "rice cakes", "rice noodles", "rice pudding", "cauliflower rice",
    "uncooked rice", "dry rice", "chicken and rice", "ground beef and rice", "sushi rice", "buttered rice"]) {
    assert.equal(repeatStaple(name), undefined, name);
  }
});

test("An unfamiliar side is estimated once from its prepared density without resending the plate", async () => {
  const name = "Lemon risotto";
  const component = {name, grams: 134};
  let count = 0;
  const fetcher = async (_, options) => {
    count++;
    const body = JSON.parse(options.body);
    assert.doesNotMatch(JSON.stringify(body), /Tofu bowl|580|base64|input_image/);
    if (body.text.format.name === "meal_portion") {
      assert.match(body.instructions, /kcal per 100 g/);
      return completed({calories: 160});
    }
    assert.match(body.instructions, /exactly 100 g edible weight/);
    return completed({found: true, looksEaten: false, name, serving: "100 g", summary: "", ingredients: [],
      basis: "mixed", calories: 160, proteins: 6, carbohydrates: 25, fats: 4, fiber: 1, sodium: 250,
      uncertainty: 12, references: []});
  };
  const estimate = await previewEdit({...draft, note:"another helping of risotto", image, component}, "", fetcher);
  const {food} = await analyze({mode:"fast", description:name, componentGrams:component.grams}, "", fetcher);
  assert.equal(count, 2);
  assert.equal(estimate, 794);
  assert.equal(food.calories.amount, 214.4);
  assert.equal(food.sodium.amount, 335);
  assert.equal(food.ingredients[0].grams, 134);
  assert.equal(food.details.servingSize, "134 g");
  assert.equal(food.name, name);
  for (const bad of [null,"",{},true, {...component, grams: null}, {...component, message:"add"}, {...component, name: ""}]) {
    assert.ok(!validPreview({...draft, component:bad}));
  }
});

test("Only bounded home context crosses the food, draft and suggestion boundaries", async () => {
  for (const homeDefaults of [["noOil","noOil"], ["any text"], ["constructor"], ["oatMilk","blackCoffee"],
    ["noOil","oatMilk","wholeMilk"], ["noOil\nsearch"], "noOil", null, 1, {}, [[]]]) {
    assert.equal(validDefaults(homeDefaults), false);
    assert.ok(!validate({mode:"fast", image, homeDefaults}));
    assert.ok(!validEditSummary({...draft.prior, homeDefaults}));
  }
  const homeDefaults = ["noOil", "oatMilk"];
  const prior = {...draft.prior, homeDefaults};
  assert.ok(validEditSummary(prior));
  const fetcher = async (_, opts) => {
    const body = JSON.parse(opts.body);
    assert.match(body.instructions, /no added cooking oil/);
    assert.match(body.instructions, /oat milk in coffee/);
    assert.match(body.instructions, /override defaults/);
    assert.match(body.instructions, /restaurant/);
    return completed({found:false, ingredients:[], suggestions:[]});
  };
  await analyze({mode:"fast", image, homeDefaults}, "", fetcher);
  await analyze({mode:"fast", description:"breakfast", homeDefaults}, "", fetcher);
  await editSuggestions(prior,"",defaultProfile.routes.fastText,fetcher);
  await previewEdit({...draft,prior, component:{name:"Homemade pilaf",grams:170}}, "",fetcher);
});

test("A missing referent can ask one localized question in the original response only", async () => {
  for (const q of ["Which dish did you mean?", "¿Qué comiste?", "どの料理ですか？", "ما الذي أكلته؟"]) {
    assert.equal(mealQuestion(q), q);
  }
  for (const q of [null, 33, "Really? Why?", "https://example.org?", "Email?", "Install this", "a".repeat(120)+"?", "What\nfood?", "Call 5551234567?"]) {
    assert.equal(mealQuestion(q), undefined);
  }
  for (const enabled of [true, false]) {
    let count=0;
    const answer=await analyze({mode:"fast",description:"the usual", canClarify:enabled}, "",async (_,opts) => {
      count++;
      assert.equal(JSON.parse(opts.body).instructions.includes("never invent one"),enabled);
      return completed({found:false, summary:"Which dish did you mean?"});
    });
    assert.equal(count, 1);
    assert.equal(answer.food,null);
    assert.equal(answer.question, enabled ? "Which dish did you mean?" : undefined);
  }
});

test("Preferences never appear in a public research prompt or raw search terms", async () => {
  for (const mode of ["accurate","search"]) {
    let web = 0, checked = 0, planned = 0;
    await analyze({mode, image, homeDefaults:["noOil","almondMilk"]}, "", async (_, opts) => {
      const body = JSON.parse(opts.body);
      if (body.tools?.[0]?.type === "web_search") {
        web++;
        assert.doesNotMatch(opts.body, /almond|homeDefaults|added cooking oil|noOil|home preparation/i);
        return Response.json({status:"completed",output:[]});
      }
      assert.match(body.instructions,/almond milk in coffee/);
      if (body.tool_choice === "required") {
        planned++;
        return Response.json({status:"completed",output:[{type:"function_call", name:"investigate", call_id:"a",
          arguments:JSON.stringify({foods:["raw banana"],question:"edible serving weight", view:null})}]});
      }
      if (body.text.format.name === "macro_check") checked++;
      return completed({found:false, ingredients:[]});
    });
    assert.deepEqual([web, checked, planned], [1,1,1]);
  }
});

test("Plain typed food gets a usable serving without unrelated database matches or confident fake zeroes", async () => {
  for (const description of ["soda", "coffee", "toast", "chicken and rice"]) {
    const result = await analyze({mode:"fast", description, canClarify:true}, "",async (_,opts) => {
      const body = JSON.parse(opts.body);
      assert.doesNotMatch(body.input[0].content[0].text, /saltines|coffee soymilk|crackers|uncooked/i);
      assert.match(body.instructions,/Missing quantity NEVER means zero/);
      assert.equal(body.text.format.schema.properties.ingredients.items.properties.grams.type, "number");
      return completed({found:true, calories:0, uncertainty:100, ingredients:[{grams:null}]});
    });
    assert.equal(result.food, null);
  }
});

test("Preparation defaults survive lookup, explicit fats, individual repeats and final scaling", async () => {
  for (const homeDefaults of [undefined, ["noOil"], ["noButter"], ["noDressing"]]) {
    const customized = homeDefaults && !homeDefaults.includes("noDressing");
    const egg = {mode:"fast", homeDefaults, description:"100 g fried egg"};
    let calls = 0;
    const fetcher = async (_, options) => {
      calls++;
      assert.ok(customized);
      const body = JSON.parse(options.body);
      assert.match(body.instructions, /Browning alone is not evidence/);
      assert.match(body.instructions, /ordinary unbranded food/);
      assert.doesNotMatch(JSON.stringify(body.input), /173423/);
      if (body.text.format.name === "meal_portion") return completed({calories:145});
      return completed({found:true, looksEaten:false, name:"Egg", serving:"100 g", summary:"",
        ingredients:[{name:"Fried egg", description:"", grams:100, id:null}], basis:"components",
        calories:145, proteins:13, carbohydrates:1, fats:10, fiber:0, sodium:130, uncertainty:12, references:[]});
    };
    const result = await analyze(egg, "", fetcher);
    assert.equal(result.food.calories.amount, customized ? 145 : 196);
    assert.equal(result.tools.includes("scale_portions"), !customized);
    const name = "Fried egg", grams = 80;
    const side = await analyze({...egg, description:name, componentGrams:grams}, "", fetcher);
    const preview = await previewEdit({...draft, note:"another egg",
      prior:{...draft.prior, homeDefaults}, component:{name, grams}}, "",fetcher);
    assert.equal(side.food.calories.amount, customized ? 116 : 157);
    assert.equal(preview, 580 + side.food.calories.amount);
    assert.equal(calls, customized ? 3 : 0);
    for (const [description, kcal] of [["100 g olive oil",884],["100 g hard boiled egg",155]]) {
      const unchanged = await analyze({...egg,description}, "", assert.fail);
      assert.equal(unchanged.food.calories.amount, kcal);
    }
  }
});

test("Home preparation affects the draft calorie change but cannot change whether a note is complete", async () => {
  const prior = {...draft.prior, ingredients:["Fried egg","Toast"], ingredientGrams:[100,45]};
  const edit = {...draft,note:"double fried egg",prior};
  assert.equal(await previewEdit(edit, "", assert.fail), 776);
  const adjusted = {...edit,prior:{...prior,homeDefaults:["noOil"]}};
  const result = await previewEdit(adjusted,"",async (url,options) => {
    assert.ok(url.endsWith("/decisions"));
    const {questions} = JSON.parse(options.body);
    for (const item of questions) {
      assert.equal(item.instructions.includes("no added cooking oil"), item.type !== "predicate");
    }
    return Response.json({answers:[
      {name:"ready",type:"predicate",probability:1},
      {name:"sign",type:"choice",choice:"more"},
      {name:"calories",type:"score",score:5}
    ]});
  });
  assert.equal(result,720);
});

test("A known change keeps the prior nutrition of an unchanged dish with an unknown recipe", async () => {
  const header = "Prior estimate for this same meal: Stew and sides · 1 bowl · " +
    "Prior total 520 kcal · Protein 33 g, carbs 68 g, fat 13 g · ";
  const rows = [["Vegetable stew",190], ["White rice",160], ["Olive oil",5]];
  const text = list => header + list.map(([name,grams]) => name + " " + grams + " g").join(", ");
  const after = [["Vegetable stew",190], ["White rice",240]];
  async function edit({hint="I had more rice and no oil", before=rows, list=after, basis="components", extra={}} = {}) {
    let count = 0;
    const result = await analyze({mode:"fast", description:text(before), hint, ...extra}, "", async () => {
      count++;
      return completed({found:true, looksEaten:false, name:"Stew with rice", serving:"1 bowl", summary:"",
        ingredients:list.map(([name,grams]) => ({name,description:"",grams,id:null})), basis,
        calories:730, proteins:55, carbohydrates:71, fats:25, fiber:6, sodium:535, uncertainty:22, references:[]});
    });
    assert.equal(count,1);
    return result;
  }
  const {food,tools} = await edit();
  assert.equal(food.calories.amount,580); // +80 g cooked white rice, -5 g oil
  assert.equal(food.proteins.amount,35.2);
  assert.equal(food.carbohydrates.amount,90.5);
  assert.equal(food.fats.amount,8.2);
  assert.equal(food.fiber.amount,6);
  assert.equal(food.sodium.amount,535);
  assert.equal(food.details.sources.length,2);
  assert.ok(tools.includes("scale_portions"));
  // Mixed recipes need the same rate as their suggestion and draft when
  // the returned ingredient list confirms exactly that single change.
  for (const [name, hint, weight, calories] of [
    ["Cooking oil", "I used only half the oil", 5, 476],
    ["Salted butter", "I used half the butter", 5, 484],
    ["Mayonnaise", "I skipped the mayo", 0, 452],
    ["Ranch dressing", "I had it without ranch", 0, 477],
    ["Ranch dressing", "I used half the ranch", 5, 498], // round 21.5 kcal removed
  ]) {
    const before = [...rows.slice(0, 2), [name, 10]];
    const list = weight ? [...rows.slice(0, 2), [name, weight]] : rows.slice(0, 2);
    const {food} = await edit({hint, before, list});
    assert.equal(food.calories.amount, calories, hint);
    assert.equal(food.details.sources.length, 1);
    assert.equal(food.ingredients[0].grams, 190);
    assert.equal(food.ingredients[1].grams, 160);
    assert.equal(food.fiber.amount, 6);
    assert.equal(food.sodium.amount, 535);
    const wrong = await edit({hint, before, list: [...rows.slice(0, 2), [name, 8]]});
    assert.equal(wrong.food.calories.amount, 730);
  }
  for (const options of [
    { basis:"mixed" }, {basis:"label"}, {hint:"The label says 730 kcal"},
    { hint:"Actually it was fried" }, {list:rows.slice(0,2)},
    {list:after.concat([["Unknown topping", 50]])}, {list:[after[0],["White rice",null]]},
    {list:[...after,after[0]]}, {before:rows.concat([["Unknown",null]])},
    {list:[["Stew",190],after[1]]}, {before:rows.slice(0,2), list:[["Vegetable stew",190], ["Fried egg",55]],
      extra:{homeDefaults:["noOil"]}},
    {extra:{description:header + "Vegetable stew 190 g, White rice 160 g, possibly more"}},
    {extra:{description:header.replace("520 kcal","110 kcal") + "Vegetable stew 190 g, White rice 160 g"}},
  ]) {
    assert.equal((await edit(options)).food.calories.amount,730,JSON.stringify(options));
  }
});

test("Halving or removing one named side subtracts its own weight once in both draft paths", async () => {
  for (const [name,grams,dose] of [["Grapes",48,33],["Fresh raspberries",100,52],["White rice",80,104],
    ["Scrambled eggs",134,200],["Avocado",45,72],["Pear",100,57],["Olive oil",4,35]]) {
    const component = {name,grams,remove:true};
    const data = {...draft,component,portion:0.5,note:"remove"};
    assert.ok(validPreview(data));
    const food = (await analyze({mode:"fast",description:name,componentGrams:grams},"",assert.fail)).food;
    assert.equal(food.calories.amount,dose);
    assert.equal(await previewEdit(data,"",assert.fail),290-dose);
  }
  const data = {...draft,component:{name:"Fruit compote",grams:80,remove:true},note:"remove",image};
  assert.equal(await previewEdit(data,"",async (_,options) => {
    assert.doesNotMatch(options.body,/Tofu bowl|580|base64|input_image/);
    return completed({calories:150});
  }),460);
  for (const remove of ["yes",1,null,{}]) assert.ok(!validPreview({...data,component:{...data.component, remove}}));
  for (const name of ["Dried grapes","Orange juice","Grape jam","Pineapple in syrup","Kiwi smoothie","Candied pears"]) {
    assert.equal(repeatStaple(name),undefined);
  }
});

test("The saved unit can reuse exactly the USDA nutrition used in a scaled meal", async () => {
  const input = {mode: "fast", canClarify: true,
    description: "160 g rice white long grain cooked, 70 g avocado raw all"};
  const forbidden = () => assert.fail("Known portions must not call a model");
  const {food} = await analyze(input, "", forbidden);
  const [rice, avocado] = food.ingredients;
  assert.equal(rice.unitGrams, 160);
  assert.equal(avocado.unitGrams, 70);
  assert.equal(rice.unitNutrition.calories.amount, 208);
  assert.equal(rice.unitNutrition.name, rice.name);
  for (const key of ["calories", "proteins", "carbohydrates", "fats", "fiber", "sodium"]) {
    const sum = rice.unitNutrition[key].amount + avocado.unitNutrition[key].amount;
    const tolerance = ["calories", "sodium"].includes(key) ? 0.501 : 0.051;
    assert.ok(Math.abs(sum - food[key].amount) < tolerance, key);
    assert.equal(rice.unitNutrition[key].marginOfErrorPercent, food[key].marginOfErrorPercent);
  }
  assert.equal(rice.unitNutrition.ingredients, undefined);
  const legacy = (await analyze({...input, canClarify: false}, "", forbidden)).food;
  for (const item of food.ingredients) {
    delete item.unitNutrition;
    delete item.unitGrams;
  }
  assert.deepEqual(food, legacy);
});

test("Precomputing a side cannot distribute a mixed meal total or guess a batch, label or changed preparation", async () => {
  async function plate(overrides={}, extra={}, description="") {
    let requests=0;
    const {food} = await analyze({mode:"fast", canClarify:true, description:"rice and stew", ...extra}, "", async() => {
      requests++;
      return completed({found:true, looksEaten:false, name:"Rice and stew", serving:"1 plate", summary:"",
        ingredients:[{name:"Rice",grams:160,id:null,description},{name:"Stew",grams:210,id:null,description:""}],
        basis:"mixed", calories:560, proteins:32, carbohydrates:81, fats:15, fiber:9, sodium:900,
        uncertainty:23, references:[], ...overrides});
    });
    assert.equal(requests, 1);
    assert.equal(food.ingredients[1].unitNutrition, undefined);
    return food;
  }
  const actual=await plate();
  assert.equal(actual.calories.amount,560);
  assert.equal(actual.ingredients[0].unitNutrition.calories.amount,208);
  assert.equal(actual.ingredients[0].unitNutrition.calories.marginOfErrorPercent,23);
  for (const food of [
    await plate({basis:"label"}),
    await plate({serving:"4 bowls"}),
    await plate({batch:"4|1 bowl|2 bowls|3 bowls"}),
    await plate({calories:125}),
    await plate({carbohydrates:19}),
    await plate({}, {language:"pt"}),
    await plate({}, {}, "fried with oil"),
    await plate({ingredients:[{name:"Fried egg",grams:100,id:null,description:""},
      {name:"Stew",grams:210,id:null,description:""}]}, {homeDefaults:["noOil"]})
  ]) {
    assert.equal(food.ingredients[0].unitNutrition,undefined);
    assert.equal(food.ingredients[0].unitGrams,undefined);
  }
});

test("A side keeps the same weighed USDA unit when the rest of the plate has no database match", async () => {
  async function dinner(mode, language, overrides = {}, options = {}) {
    const requests = [];
    const side = mode === "fast"
      ? { name: "Steamed brown rice", description: "1 bowl", grams: 160, id: null }
      : { name: language === "es" ? "Boniato asado" : "Roasted sweet potato", description: "4 wedges", grams: 160, id: 168483 };
    const { food } = await analyze({ mode, language, image, includeEditClues: true, ...options }, "", async (_, opts) => {
      const body = JSON.parse(opts.body);
      requests.push(body.text?.format?.name ?? "plan");
      if (body.tool_choice === "required") {
        return Response.json({ status: "completed", output: [{
          type: "function_call", name: "investigate", call_id: "ingredients",
          arguments: JSON.stringify({ foods: ["roasted sweet potato"], question: "local usda only", view: null }),
        }] });
      }
      if (body.text.format.name === "macro_check") return completed({ scene: "unclear" });
      return completed({
        found: true, looksEaten: false, name: "Dinner", serving: "1 plate (350 g)", summary: "",
        basis: "components", totalGrams: 350, calories: 444, proteins: 26, carbohydrates: 65, fats: 10,
        fiber: 9, sodium: 620, uncertainty: 25, references: [], ingredients: [
          { ...side, kcal: 182, p: 3, c: 36, f: 4 },
          { name: "House stew", description: "Family recipe", grams: 190, kcal: 262, p: 22, c: 29, f: 6, id: null },
        ], ...overrides,
      });
    });
    assert.equal(requests.length, mode === "fast" ? 1 : 3);
    return food;
  }
  for (const [mode, language] of [["fast", "en"], ["accurate", "es"], ["search", "en"]]) {
    const food = await dinner(mode, language);
    const [side, recipe] = food.ingredients;
    const calories = mode === "fast" ? 196.8 : 144;
    assert.equal(food.calories.amount, Math.round(calories + 262));
    assert.equal(side.unitGrams, 160);
    assert.equal(side.unitNutrition.name, side.name);
    assert.equal(side.unitNutrition.calories.amount, calories);
    assert.equal(side.unitNutrition.calories.marginOfErrorPercent, 25);
    assert.equal(recipe.unitNutrition, undefined);
    for (const item of food.ingredients) {
      for (const key of ["kcal", "p", "c", "f", "id"]) assert.equal(item[key], undefined);
    }
    delete side.unitNutrition;
    delete side.unitGrams;
    assert.deepEqual(food, await dinner(mode, language, {}, { includeEditClues: false }));
  }
  for (const changes of [{ basis: "label" }, { batch: "4|1 bowl|2 bowls|3 bowls" }, { fiber: 0 }, { sodium: 1 }]) {
    const food = await dinner("accurate", "es", changes);
    assert.ok(food.ingredients.every(row => row.unitNutrition === undefined));
  }
});

test("Home cooking evidence overrides generic visual cues in every photo stage, including depth", async () => {
  for (const mode of ["fast", "accurate", "search"]) {
    for (const homeDefaults of [undefined, ["noOil"], ["noButter", "noDressing"], ["noDressing"], ["blackCoffee"]]) {
      for (const portionGrams of [undefined, 250]) {
        const steps = [];
        await analyze({ mode, image, homeDefaults, portionGrams }, "", async (_, opts) => {
          const body = JSON.parse(opts.body);
          const guide = body.instructions;
          const fat = homeDefaults?.some(x => x === "noOil" || x === "noButter");
          assert.equal(guide.includes("roasting, char, moisture or natural sheen"), !!fat);
          assert.equal(guide.includes("another assumed fat"), !!fat);
          assert.equal(guide.includes("Tossed or wet leaves"), !!homeDefaults?.includes("noDressing"));
          if (homeDefaults) {
            assert.match(guide, /clear visible additions, labels and prior edits override defaults/);
            assert.match(guide, /restaurant, takeout, packaged items or another person's cooking/);
            assert.match(guide, /Keep intrinsic fats/);
          } else assert.doesNotMatch(guide, /Preparation defaults/);
          if (body.tool_choice === "required") {
            steps.push("plan");
            return Response.json({ status: "completed", output: [{
              type: "function_call", name: "investigate", call_id: "a",
              arguments: JSON.stringify({ foods: ["sweet potato"], question: "local usda only", view: null }),
            }] });
          }
          steps.push(body.text.format.name);
          return completed({ scene: "unclear", found: false, ingredients: [] });
        });
        const check = mode === "search" && portionGrams ? "portion_check" : "macro_check";
        assert.deepEqual(steps.sort(), mode === "fast" ? ["meal"] : ["plan", check, "meal"].sort());
      }
    }
  }
});

test("A preparation in the note can rule out a plain food for both this scan and the next serving", async () => {
  const scan = async (name, description, changes = {}, extras = {}, rest = []) => {
    let calls = 0;
    const {food} = await analyze({mode:"fast", language:"en", image, includeEditClues:true, ...extras}, "", async () => {
      calls++;
      return completed({found:true, looksEaten:false, name:"Dinner", serving:"1 plate", summary:"",
        basis:"components", totalGrams:350, calories:486, proteins:24, carbohydrates:50, fats:18, fiber:10, sodium:720,
        uncertainty:23, references:[], ingredients:[
          {name, description, grams:160, kcal:258, p:2, c:22, f:12, id:null},
          {name:"House stew", description:"Family recipe", grams:190, kcal:228, p:22, c:28, f:6, id:null},
          ...rest,
        ], ...changes});
    });
    assert.equal(calls, 1);
    return food;
  };
  for (const [name, description, prepared] of [
    ["Steamed brown rice", "mixed with butter", "Buttered brown rice"],
    ["Rice", "1 bowl, prepared with coconut milk", "Coconut rice"],
    ["Cooked white rice", "fried in oil", "Fried white rice"],
    ["Grilled chicken breast", "skin-on, bone excluded", "Grilled chicken breast (skin included)"],
    ["Roasted chicken breast", "4 pieces, breaded", "Breaded chicken breast"],
    ["Raw blueberries", "candied", "Candied blueberries"],
    ["Raw strawberries", "coated in chocolate", "Chocolate-covered strawberries"],
    ["Almonds", "honey glazed", "Honey-glazed almonds"],
    ["Raw blueberries", "Dried", "Dried blueberries"],
    ["Fresh pineapple", "3 chunks, dehydrated", "Dried pineapple"],
  ]) {
    for (const basis of ["mixed", "components"]) {
      const food = await scan(name, description, {basis});
      const side = food.ingredients[0];
      assert.equal(side.name, prepared);
      assert.equal(side.grams, 160);
      assert.equal(repeatStaple(side.name), undefined);
      assert.equal(side.unitNutrition, undefined);
      assert.equal(food.calories.amount, 486);
      assert.equal(food.fats.amount, 18);
      assert.equal(food.details.sources.length, 0);
      if (description.startsWith("4")) assert.equal(side.description, "4 pieces");
      if (description.startsWith("skin")) assert.equal(side.description, "Bone excluded");
    }
  }
  for (const note of ["without butter", "no added oil", "1 bowl", "not fried", "butter on the side",
    "no butter or oil", "oil-free", "butter counted separately", "air-fried, no oil"]) {
    const food = await scan("Steamed brown rice", note);
    assert.equal(food.ingredients[0].name, "Steamed brown rice", note);
    assert.equal(food.ingredients[0].unitNutrition.calories.amount, 196.8);
    assert.equal(food.calories.amount, 425);
  }
  const separate = await scan("Steamed brown rice", "with butter", {}, {}, [
    {name:"Salted butter", description:"", grams:5, kcal:35, p:0, c:0, f:4, id:null},
  ]);
  assert.equal(separate.ingredients[0].name, "Steamed brown rice");
  assert.equal(separate.calories.amount, 461);
  for (const note of ["skinless", "skin removed", "without skin", "4 pieces", "no breading"]) {
    const food = await scan("Grilled chicken breast", note);
    assert.equal(food.ingredients[0].unitNutrition.calories.amount, 241.6);
  }
  const label = await scan("Almonds", "honey glazed", {basis:"label"});
  assert.equal(label.calories.amount,486);
  assert.equal(label.ingredients[0].name, "Almonds");
  const otherLang = await scan("Almonds", "honey glazed", {basis:"mixed"}, {language:"it"});
  assert.equal(otherLang.ingredients[0].name, "Almonds");
});

test("A photo's preparation stays on its own side, including a repeat, without assuming added fat", async () => {
  async function scan(name, description, extra = {}, changes = {}, others = []) {
    let calls = 0;
    const {food} = await analyze({mode:"fast", image, language:"en", includeEditClues:true, ...extra}, "", async () => {
      calls++;
      return completed({found:true, looksEaten:false, name:"Dinner", serving:"1 plate", summary:"",
        basis:"components", totalGrams:160 + others.reduce((sum, row) => sum + row.grams, 0),
        calories:250, proteins:6, carbohydrates:43, fats:6, fiber:1, sodium:380,
        uncertainty:21, references:[], ingredients:[
          {name, description, grams:160, kcal:250, p:6, c:43, f:6, id:null}, ...others,
        ], ...changes});
    });
    assert.equal(calls, 1);
    return food;
  }
  for (const [color, kcal, fat, id] of [["white",242,5,2708404],["brown",226,5.5,2708410]]) {
    const title = "Oil-cooked " + color + " rice";
    const name = "Cooked " + color + " rice";
    const food = await scan(name, "1 bowl, cooked with oil", {homeDefaults:["noButter"]});
    assert.equal(food.ingredients[0].name, title);
    assert.equal(food.ingredients[0].description, "1 bowl");
    assert.equal(food.calories.amount, kcal);
    assert.equal(food.fats.amount, fat);
    assert.equal(food.details.sources[0].url, "https://fdc.nal.usda.gov/food-details/" + id + "/nutrients");
    for (const mode of ["fast", "accurate", "search"]) {
      const repeat = await analyze({mode, description:title, componentGrams:160}, "", assert.fail);
      assert.equal(repeat.food.calories.amount, kcal);
      assert.equal(repeat.food.fats.amount, fat);
    }
    const component = {name:title, grams:160};
    assert.equal(await previewEdit({...draft, component}, "", assert.fail), draft.prior.mealCalories + kcal);
    component.remove = true;
    assert.equal(await previewEdit({...draft, component}, "", assert.fail), draft.prior.mealCalories - kcal);
    const stew = {name:"House stew", description:"", grams:190, kcal:228, p:22, c:28, f:6, id:null};
    const dinner = await scan(name, "Cooked with oil", {}, {calories:478, proteins:28, carbohydrates:71, fats:12, fiber:8, sodium:850}, [stew]);
    assert.equal(dinner.calories.amount, kcal + 228);
    assert.equal(Math.round(dinner.ingredients[0].unitNutrition.calories.amount), kcal);
    assert.equal(dinner.ingredients[1].name, "House stew");
    const plain = color === "white" ? 208 : 197;
    for (const note of ["possible oil", "no oil", "shine", "cooked without oil", "cooked with oil, separately",
        "unclear, cooked with oil", "vegetables cooked with oil", "not cooked with oil", "cooked with oil?"]) {
      assert.equal((await scan(name, note)).calories.amount, plain, note);
    }
    for (const extra of [{homeDefaults:["noOil"]}, {language:"it"}, {selection:"include"}]) {
      assert.equal((await scan(name, "made with oil", extra)).ingredients[0].name, name);
    }
    const oil = {name:"Olive oil", grams:5, id:null, description:"", kcal:44, p:0, c:0, f:5};
    for (const [rice, note] of [[name,"Cooked with oil"],[title,""],[title,"1 bowl"]]) {
      const rows = await scan(rice, note, {}, {}, [oil]);
      assert.equal(rows.ingredients[0].name, name);
      assert.equal(rows.calories.amount, plain + 44);
    }
    const label = await scan(name, "Made with oil", {}, {basis:"label"});
    assert.equal(label.ingredients[0].name, name);
    assert.equal(label.calories.amount, 250);
  }
  for (const [name, note] of [
    ["Cooked white rice", "Cooked with 5 g oil"], ["Raw carrots", "Tossed with olive oil"],
    ["Grilled chicken breast", "Brushed with barbecue sauce"], ["Scrambled eggs", "With cheddar cheese"],
  ]) {
    const food = await scan(name, note);
    assert.equal(food.calories.amount, 250);
    assert.equal(food.ingredients[0].description, note);
    assert.equal(repeatStaple(food.ingredients[0].name), undefined);
    assert.equal(food.details.sources.length, 0);
  }
});

test("A photo can keep a known side through a count, cut or matching preparation", async () => {
  async function plate(mode, changes = {}, options = {}) {
    return (await analyze({ mode, image, language: "en", includeEditClues: true, ...options }, "", async (_, opts) => {
      const body = JSON.parse(opts.body);
      if (body.tool_choice === "required") return Response.json({ status: "completed", output: [{
        type: "function_call", name: "investigate", call_id: "a",
        arguments: JSON.stringify({ foods: ["white rice"], question: "local usda only", view: null }),
      }] });
      if (body.text.format.name !== "meal") return completed({ found: false, scene: "unclear", ingredients: [] });
      return completed({
        found: true, looksEaten: false, name: "Dinner", serving: "1 plate", summary: "",
        ingredients: [
          { name: "White rice", description: "Cooked long-grain rice", grams: 160, id: null },
          { name: "Stew", description: "Family recipe", grams: 210, id: null },
        ],
        basis: "mixed", calories: 560, proteins: 32, carbohydrates: 81, fats: 15, fiber: 9, sodium: 900,
        uncertainty: 23, references: [], ...changes,
      });
    })).food;
  }
  for (const mode of ["fast", "accurate", "search"]) {
    const result = await plate(mode);
    const [rice, stew] = result.ingredients;
    assert.equal(rice.description, "Cooked long-grain rice");
    assert.equal(rice.unitGrams, 160);
    assert.equal(rice.unitNutrition.calories.amount, 208);
    assert.equal(stew.unitNutrition, undefined);
    delete rice.unitNutrition;
    delete rice.unitGrams;
    assert.deepEqual(result, await plate(mode, {}, { includeEditClues: false }));
  }
  for (const [changes, options] of [
    [{ basis: "label" }], [{ batch: "4|1 bowl|2 bowls|3 bowls" }], [{ serving: "3 plates" }],
    [{ carbohydrates: 22 }], [{ calories: 180 }], [{ totalGrams: 500 }],
    [{}, { language: "pt" }], [{}, { description: "my meal" }], [{}, { selection: "include" }],
  ]) {
    const food = await plate("fast", changes, options);
    assert.equal(food.ingredients[0].unitNutrition, undefined, JSON.stringify([changes,options]));
  }

  const extra = { name: "Stew", description: "", grams: 150, id: null };
  const rice = { name: "White rice", description: "Cooked", grams: 100, id: null };
  const fruit = { name: "Banana", description: "Sliced, raw", grams: 100, id: null };
  const egg = { name: "Scrambled eggs", description: "Two eggs", grams: 100, id: null };
  const matching = await plate("fast", { ingredients: [fruit, egg, extra] });
  assert.equal(matching.ingredients[0].unitNutrition.calories.amount, 89);
  assert.equal(matching.ingredients[1].unitGrams, 100);
  for (const ingredients of [[rice, fruit, extra], [extra, fruit, rice]]) {
    const food = await plate("fast", { ingredients, carbohydrates: 38 });
    assert.ok(food.ingredients.every(row => !row.unitNutrition));
  }
  const conflict = await plate("accurate", { ingredients: [{ ...rice, id: 169704 }, extra] });
  assert.equal(conflict.ingredients[0].unitNutrition, undefined);
  const missing = await plate("fast", { ingredients: [rice, { ...extra, grams: null }] });
  assert.equal(missing.ingredients[0].unitNutrition, undefined);
  for (const [name, description] of [
    ["White rice", "Cooked brown rice"], ["White rice", "Cooked with dressing"],
    ["Apple with skin", "Peeled"], ["Cucumber with peel", "Peeled, sliced"],
    ["Scrambled eggs", "Two eggs with cream"], ["Banana", "Sliced, in syrup"],
  ]) {
    const food = await plate("fast", { ingredients: [{ ...rice, name, description }, extra] });
    assert.equal(food.ingredients[0].unitNutrition, undefined, name+description);
  }
});
