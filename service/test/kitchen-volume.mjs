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

test("The same half cup can replace rice, add seconds, or be leftovers without changing the entrée", async () => {
  const prior = {
    name: "Stew and rice", language: "en", serving: "Large bowl (460 g)", mealCalories: 700,
    ingredients: ["Homemade stew", "Steamed white rice"], ingredientGrams: [260, 200],
  };
  const description = "Prior estimate for this same meal: Stew and rice · Large bowl (460 g) · " +
    "Prior total 700 kcal · Protein 40 g, carbs 90 g, fat 20 g · Homemade stew 260 g, Steamed white rice 200 g";
  for (const [note, grams, total] of [
    ["I had half a cup of rice", 79, 543], ["I used only ½ cup of rice", 79, 543],
    ["I added ½ cup of rice", 279, 803], ["I had an extra half a cup of rice", 279, 803],
    ["I had another cup of the rice", 358, 905], ["Remove half a cup of rice", 121, 597],
    ["I left only half a cup of rice", 121, 597],
  ]) {
    for (const image of [undefined, "/9j/YQ=="]) {
      const draft = { prior, note, image, portion: 1, suggestions: [], selection: "all", nutrients: {} };
      assert.equal(await previewEdit(draft, "", assert.fail), total, note);
      for (const [received, basis, expected] of [[grams, "mixed", total], [grams, "components", total],
        [grams + 10, "mixed", 880], [grams + 10, "components", 880], [grams, "label", 880]]) {
        const result = await analyze({ description, hint: note, mode: "fast", language: "en", image }, "", async (_, opts) => {
          const { instructions } = JSON.parse(opts.body);
          assert.ok(instructions.includes("replace 200 g with " + grams + " g"));
          assert.ok(instructions.includes("Use " + total + " kcal"));
          const data = {
            found: true, looksEaten: false, name: prior.name, serving: "1 dish", summary: "",
            ingredients: prior.ingredients.map((name, i) => ({name, grams: i ? received : 260, id: null, description: ""})),
            basis, calories: 880, proteins: 48, carbohydrates: 100, fats: 33, fiber: 7, sodium: 411,
            uncertainty: 22, references: [],
          };
          return Response.json({status:"completed", output:[{content:[{type:"output_text",text:JSON.stringify(data)}]}]});
        });
        assert.equal(result.food.calories.amount, expected, note + " " + basis);
        assert.equal(result.food.ingredients[0].grams, 260);
        assert.equal(result.food.sodium.amount, 411);
        assert.equal(result.food.fiber.amount, 7);
      }
    }
  }
});

test("Measured changes preserve ambiguous food, preparation, locale and selection for the full editor", async () => {
  const { draft } = inputs("Steamed white rice", "I had a cup of rice");
  for (const change of [
    {note: "I used one cup of dry rice"}, {note: "I had a cup of rice and a spoonful of curry"},
    {note: "I had one cup of rice instead of potatoes"}, {note: "I didn't have a cup of rice"},
    {note: "I left 10 cups of rice"}, {note: "I had half a bowl of rice"}, {note: "I added 1/0 cup of rice"},
    {prior: {...draft.prior, ingredients: ["Coconut rice", "Shrimp"]}},
    {prior: {...draft.prior, ingredients: ["White rice", "Brown rice"]}},
    {prior: {...draft.prior, ingredientGrams: [null, 400]}}, {prior: {...draft.prior, language:"ja"}},
    {selection:"include"}, {selection:"exclude"}, {portion: 0.5},
    {suggestions:[{text:"I added cheese", selected:true, calorieDelta:70}]},
  ]) {
    let sent = false;
    const calories = await previewEdit({...draft, ...change}, "", async () => {
      sent = true;
      return new Response(null, {status: 429});
    });
    assert.ok(sent, change.note);
    assert.equal(calories, null);
  }
});

test("Dairy measurements use the proper cup weight and the same preparation in an exclusive edit", async () => {
  for (const [name, grams, calories] of [["Whole milk",244,149],["2% milk",244,122],["1% milk",244,102],["Skim milk",245,83]]) {
    for (const query of ["milk", name.toLowerCase()]) {
      const { draft, entry } = inputs(name, "I only had one cup of " + query);
      const kcal = await previewEdit(draft, "", assert.fail);
      const { food } = await analyze(entry, "", assert.fail);
      assert.equal(food.ingredients.length,1);
      assert.equal(food.ingredients[0].grams,grams);
      assert.equal(food.calories.amount,calories);
      assert.equal(kcal,calories);
    }
  }
  for (const [listed, wanted] of [["2% milk","1% milk"], ["Almond milk","milk"], ["Whole milk yogurt","milk"]]) {
    const {draft} = inputs(listed,"I only had a cup of "+wanted);
    assert.equal(await previewEdit(draft,"",async()=>new Response(null,{status:429})), null);
  }
});

test("Saved dairy substitutions require identical quantities and an unchanged remainder", async () => {
  const description = "Prior estimate for this same meal: Breakfast · 1 plate · Prior total 500 kcal · " +
    "Protein 24 g, carbs 56 g, fat 20 g · Whole milk 200 g, Granola 75 g, Berries 45 g";
  const input = {description, image:"/9j/YQ==", mode:"fast", language:"en", hint:"I used skim milk"};
  for (const [substitute,grams,berries,expected] of [
    ["Skim milk",200,45,446], ["Skim milk",190,45,726], ["Soy milk",200,45,726], ["Skim milk",200,60,726]
  ]) {
    const {food} = await analyze(input, "", async (_,opts) => {
      assert.match(JSON.parse(opts.body).instructions,/200 g of skim milk/);
      const data = {
        found:true,looksEaten:false,name:"Breakfast",serving:"1 plate",summary:"",
        ingredients:[[substitute,grams],["Granola",75],["Berries",berries]]
          .map(([name,grams])=>({name,grams,description:"",id:null})),
        basis:"mixed", calories:726, proteins:44, carbohydrates:88, fats:22, fiber:5, sodium:126,
        uncertainty:15,references:[],
      };
      return Response.json({status:"completed", output:[{content:[{type:"output_text",text:JSON.stringify(data)}]}]});
    });
    assert.equal(food.calories.amount,expected);
    assert.equal(food.sodium.amount,126);
    if (expected===446) {
      assert.equal(food.fats.amount,13.7);
      assert.equal(food.proteins.amount,24.4);
      assert.ok(food.details.sources.length);
    }
  }
});

test("Cups of rice cooked with oil use their prepared weight and leave other photographed foods intact", async () => {
  for (const [color, grams, kcal] of [["white",163,151], ["brown",196,141]]) {
    const title = "Oil-cooked " + color + " rice";
    for (const note of ["I only ate half a cup of rice", "I only had ½ cup of " + color + " rice"]) {
      const {draft, entry} = inputs(title, note);
      const amount = Math.round(grams * kcal / 200);
      assert.equal(await previewEdit(draft, "", assert.fail), amount);
      const {food} = await analyze(entry, "", assert.fail);
      assert.equal(food.ingredients.length, 1);
      assert.equal(food.ingredients[0].grams, grams / 2);
      assert.equal(food.ingredients[0].name, title);
      assert.equal(food.calories.amount, amount);
    }
    for (const [note, change] of [
      ["I had half a cup of rice", grams / 2 - 820],
      ["I had another cup of rice", grams],
      ["I left half a cup of rice", -grams / 2],
    ]) {
      const {draft} = inputs(title, note);
      assert.equal(await previewEdit(draft, "", assert.fail), Math.round(1900 + change * kcal / 100));
    }
    // A request for oil alone must not turn into a serving of the rice.
    for (const note of ["I only had a cup of oil", "I added a cup of oil", "I only ate a cup of white"]) {
      const {draft, entry} = inputs(title, note);
      let calls = 0;
      const offline = async () => { calls++; return new Response(null, {status:429}); };
      assert.equal(await previewEdit(draft, "", offline), null);
      assert.ok(calls > 0);
      calls = 0;
      await analyze(entry, "", offline).catch(() => {});
      assert.ok(calls > 0);
    }
  }
});

test("Only a rounding of the changed side can adopt the kitchen measure and the live preview", async () => {
  const {entry, draft} = inputs("Oil-cooked white rice", "I had a quarter cup of rice", "Grilled chicken breast");
  const target = 40.75; // one fourth of 163 g
  const total = Math.round(1900 + (target - 820) * 1.51);
  assert.equal(await previewEdit(draft, "", assert.fail), total);
  for (const [rice, chicken, useMeasure] of [
    [target, 400, true], [41, 400, true], [40.8, 400, true],
    [40, 400, false], [40.9, 400, false], [41, 399, false],
  ]) {
    const {food} = await analyze(entry, "", async () => {
      const data = {
        found:true, looksEaten:false, name:"Chicken and rice", serving:"1 plate", summary:"",
        ingredients:[{name:"Grilled chicken breast", grams:chicken, id:null, description:""},
          {name:"Oil-cooked white rice", grams:rice, id:null, description:""}],
        basis:"components", calories:840, proteins:89, carbohydrates:24, fats:40,
        fiber:7, sodium:411, uncertainty:22, references:[],
      };
      return Response.json({status:"completed",output:[{content:[{type:"output_text", text:JSON.stringify(data)}]}]});
    });
    assert.equal(food.ingredients[1].grams, useMeasure ? target : rice);
    assert.equal(food.calories.amount, useMeasure ? total : 840);
    assert.equal(food.sodium.amount, 411);
    assert.equal(food.fiber.amount, 7);
  }
});

test("Confirming the serving already on the plate preserves its original totals", async () => {
  const description = "Prior estimate for this same meal: Dinner · 1 plate · Prior total 700 kcal · " +
    "Protein 45 g, carbs 78 g, fat 21 g · Oil-cooked white rice 163 g, Grilled chicken breast 125 g";
  for (const [hint, expected] of [
    ["I had a cup of rice", 700], ["I had 163g of rice", 700],
    ["I had 162 g of rice", 840], // the response does not reflect the change
  ]) {
    const entry = {description, hint, image: "/9j/YQ==", language: "en", mode: "fast"};
    const {food} = await analyze(entry, "", async () => {
      const data = {
        found: true, looksEaten: false, name: "Dinner", serving: "1 plate", summary: "",
        ingredients: [
          {name: "Grilled chicken breast", grams: 125, id: null, description: ""},
          {name: "Oil-cooked white rice", grams: 163, id: null, description: ""},
        ],
        basis: "components", calories: 840, proteins: 89, carbohydrates: 24, fats: 40,
        fiber: 7, sodium: 411, uncertainty: 22, references: [],
      };
      return Response.json({status: "completed", output: [{content: [{type: "output_text", text: JSON.stringify(data)}]}]});
    });
    assert.equal(food.calories.amount, expected, hint);
    assert.equal(food.sodium.amount, 411);
    assert.equal(food.fiber.amount, 7);
  }
});
