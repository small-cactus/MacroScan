import test from "node:test";
import assert from "node:assert/strict";
import { previewEdit, validPreview } from "../edit-preview.mjs";

const input = {
  prior: {name:"Salmon bowl", language:"en", serving:"1 bowl", mealCalories:546, ingredients:["rice","salmon"],
    ingredientGrams:[145,110],editClues:["rice type"]},
  image:"/9j/YQ==", selection:"all", portion:0.5, nutrients:{protein:36},
  suggestions:[{text:"No avocado",calorieDelta:-72,selected:true},{text:"Extra sauce",calorieDelta:50,selected:false}],
  note:"Brown rice"
};
test("Edit preview only accepts bounded meal evidence", () => {
  assert.ok(validPreview(input));
  for(const value of [{note:" "},{account:"x"},{image:"https://example.com"},{portion:2},{nutrients:{id:1}},
    {suggestions:[{text:"edit",calorieDelta:1}]},{prior:{...input.prior,mealCalories:0}},{selection:"all instructions"}])
    assert.equal(validPreview({...input,...value}),false);
});
test("Decisions estimates the edit separately from the total and fails closed", async () => {
  for (const [sign,score,expected] of [["more",4.5,357],["less",3,162],["same",0,237],
    ["more",9,1137],["less",9,null],["other",3,null],["more",-1,null],["more","4",null],["more",10,null]]) {
    const result = await previewEdit(input,"offline", async (url, options) => {
      assert.equal(url,"https://api.openai.com/v1/decisions");
      assert.equal(options.redirect,"manual");
      const {model,questions,input:[{content}]} = JSON.parse(options.body);
      assert.equal(model,"gpt-6-luna");
      assert.equal(content[0].image_url,"data:image/jpeg;base64,"+input.image);
      assert.equal(content[1].data.portion,0.5);
      assert.deepEqual(content[1].data.ingredients[0],{name:"rice",grams:145});
      assert.deepEqual(content[1].data.suggestions,input.suggestions);
      assert.deepEqual(questions.map(q=>q.name),["ready","sign","calories"]);
      return Response.json({answers:[{name:"ready",type:"predicate",probability:0.99},
        {name:"sign",type:"choice",choice:sign},{name:"calories",type:"score",score}]});
    });
    assert.equal(result,expected);
  }
  const noPhoto = {...input, image:undefined};
  assert.equal(await previewEdit(noPhoto,"offline",async (_, options) => {
    assert.equal(JSON.parse(options.body).input[0].content.length,1);
    return new Response(null,{status:429});
  }),null);
});
test("Incomplete edits abstain and a repeated correction is never applied twice", async () => {
  const note = input.suggestions[0].text;
  assert.equal(await previewEdit({...input,note}, "offline", assert.fail),237);
  assert.equal(await previewEdit({...input,note:"It was 450 calories"}, "offline", assert.fail),450);
  const pending = async () => Response.json({answers:[
    {type:"predicate",name:"ready",probability:0.2}, {type:"choice",name:"sign",choice:"more"},{type:"score",name:"calories",score:5}
  ]});
  assert.equal(await previewEdit({...input,note:"I added"}, "offline", pending),null);
});

const partial = {...input, portion:1, suggestions:[], note:"I ate half of the rice"};
const score = (amount=4, probability=0.95) => [
  {name:"present", type:"predicate", probability}, {name:"share", type:"score", score:amount}
];
const reply = answers => async () => Response.json({answers});
test("A single Decisions call measures the original ingredient, then arithmetic preserves the rest", async () => {
  for (const [note,expected] of [
    ["I ate half of the rice",409],["I ate 1/2 my rice",409],["Used 50% of the rice",409],
    ["I left a quarter of the rice.",478],["I ate three quarters of the rice",478],
    ["I had ¼ of the rice",341],["I left 75% of my rice",341],
  ]) {
    let calls=0;
    const value=await previewEdit({...partial,note},"offline",async (url,options) => {
      calls++;
      assert.equal(url,"https://api.openai.com/v1/decisions");
      const {questions,input:[{content}]}=JSON.parse(options.body);
      assert.deepEqual(questions.map(q=>q.name),["share","present"]);
      assert.equal(questions[0].levels.length,9);
      assert.equal(content[1].data.ingredient,"rice");
      assert.deepEqual(content[1].data.ingredients[0],{name:"rice",grams:145});
      assert.ok(!("note" in content[1].data));
      return Response.json({answers:score()});
    });
    assert.equal(value,expected);
    assert.equal(calls,1);
  }
  assert.equal(await previewEdit(partial,"offline",reply(score(2.4,0.05))),464);
});
test("Unlisted ingredients need independent visual support, malformed scores never change a preview", async () => {
  const extra={...partial,note:"I ate half of the fries"};
  assert.equal(await previewEdit(extra,"offline",reply(score(3,.89))),null);
  assert.equal(await previewEdit(extra,"offline",reply(score(3,.91))),444);
  for (const answers of [null, [],score(-1),score(0),score(9),score("4"),score(3,1.2),score(3,"1"),
    [score()[0],score()[0]], [...score(),score()[1]], [{name:"share",type:"choice",score:4},score()[0]]]) {
    assert.equal(await previewEdit(partial,"offline",reply(answers)),null);
  }
});
test("Mixed, masked, scaled, localized and measured corrections still use the full note", async () => {
  for (const change of [{note:"I ate half of the rice and chicken"},{note:"I had half a cup of rice"},
    {note:"I had half of the bowl"},{note:"I ate half of the rice with sauce"},
    {note:"I added half the rice"},{selection:"include"},{image:undefined},{portion:.5},
    {suggestions:input.suggestions},{prior:{...partial.prior,language:"fr"}},{prior:{...partial.prior,ingredients:["rice"]}}]) {
    const data={...partial,...change};
    assert.equal(await previewEdit(data,"offline", async (_,options) => {
      const {questions,input:[{content}]}=JSON.parse(options.body);
      if (!questions) {
        assert.equal(JSON.parse(content[0].text).note,data.note);
        return new Response(null,{status:429});
      }
      assert.equal(questions[0].name,"ready");
      assert.equal(content.at(-1).data.note,data.note);
      return new Response(null,{status:429});
    }),null);
  }
  assert.equal(await previewEdit({...partial,suggestions:[{text:partial.note,selected:false,calorieDelta:-100}]},"offline",assert.fail),446);
});

test("Only complete numeric corrections or whole meal portions bypass Decisions", async () => {
  for (const [note,total] of [["I added 175 calories",412],["subtract 80 kcal",157],["-237 cal",null],
    ["Total was 650 kcal",650],["I had 25% of the meal",59],["I left a quarter",178],["I ate a third of this",79],["I ate 60% of it",142],["It was twice this amount",474],["half",119],
    ["+30000 cal",null],["I only ate half of it",119]]) {
    assert.equal(await previewEdit({...input,note},"offline",assert.fail),total,note);
  }
  for (const note of ["I had half a cup", "I left a quarter of the rice", "I added 100 calories of cheese and no butter"]) {
    let sent = false;
    await previewEdit({...input,note},"offline",async()=>{ sent=true;return new Response(null,{status:429}); });
    assert.ok(sent,note);
  }
});
test("A replacement subtracts the original food and adds the new food in one request", async () => {
  const data = {...partial,note:"I used yogurt instead of the cream"};
  const answers = [{name:"ready",type:"predicate",probability:.99},{name:"replacement",type:"score",score:2},
    {name:"original",type:"score",score:5}];
  assert.equal(await previewEdit(data,"offline",reply(answers)),456);
  assert.equal(await previewEdit(data,"offline",reply(answers.slice(1))),null);
});

test("An explicit removal measures just that ingredient and respects the prior portion", async () => {
  const data = {...input,note:"No rice"};
  assert.equal(await previewEdit(data,"offline",reply([{name:"removed",type:"score",score:3}])),162);
  assert.equal(await previewEdit(data,"offline",reply([{name:"removed",type:"score",score:9}])),null);
  assert.equal(await previewEdit({...data,note:"No rice, I had pasta"},"offline",reply([
    {name:"ready",type:"predicate",probability:1},{name:"original",type:"score",score:3},
    {name:"replacement",type:"score",score:5}
  ])),302);
});

const pan = {...partial,servings:4,prior:{...input.prior,name:"Chicken pilaf",serving:"1 pan (1,200 g)",
  mealCalories:1900,ingredients:["Cooked rice","Chicken breast","Olive oil"],ingredientGrams:[730,190,30]}};

test("Batch amounts, fractions, weights and user-stated yields are arithmetic on the original", async()=>{
  for(const servings of [0,1,2.5,41,"4",null]) assert.equal(validPreview({...pan,servings}),false);
  assert.equal(validPreview(pan),true);
  for(const [note,kcal] of [["I only had a plate",475],["I had one and a half plates",713],
    ["I only ate 1/10 of this pan",190],["I only ate 150 g of the dish",238],["I split this with 3 other people",475],
    ["I ate two out of 5 servings",760],["the whole pan made 5 servings and i had one",380],["Solo comí un plato",475],
    ["I only ate",null],["I ate half of",null]]) {
    assert.equal(await previewEdit({...pan,note},"offline",assert.fail),kcal,note);
  }
});

function servingReply(value,inspect=()=>{}) {
  return async (url,opts)=>{
    assert.equal(url,"https://api.openai.com/v1/responses");
    const body=JSON.parse(opts.body);
    assert.equal(body.store,false);
    inspect(JSON.parse(body.input[0].content[0].text),body);
    return Response.json({status:"completed",output:[{content:[{type:"output_text",
      text:JSON.stringify({expression:"",calories:value})}]}]});
  };
}

test("Eating only an ingredient starts at zero. An amount edit leaves all other foods intact",async()=>{
  for (const [note,density,kcal] of [
    ["I only ate the chicken",165,314],["I only had half the chicken from the pan",165,157],
    ["I ate 100g of the rice only",130,130],["I ate 100g of the rice",130,1081],
    ["I only ate 4 ounces of chicken",165,187],["I had half of the rice",130,1426],
    ["I left half the chicken",165,1743],["the rice was 200 grams, the rest was right",130,1211]
  ]) {
    let calls=0;
    const output=await previewEdit({...pan,note},"offline",servingReply(density,(data,body)=>{
      calls++;
      assert.deepEqual(Object.keys(data),["food"]);
      assert.equal(body.input[0].content.length,1);
    }));
    assert.equal(calls,note.includes("rice") ? 0 : 1);
    assert.equal(output,kcal,note);
  }
  for(const value of [0,-1,950,"130",null]) {
    assert.equal(await previewEdit({...pan,note:"Only chicken"},"offline",servingReply(value)),null);
  }
});

test("Volumes, multiple targets, unlisted foods and compound portions preserve their scope",async()=>{
  assert.equal(await previewEdit({...pan,note:"I only had 1/2 cup of rice"},"offline",assert.fail),103);
  assert.equal(await previewEdit({...pan,note:"I only had 1/2 cup of soup"},"offline",
    servingReply(76,d=>assert.deepEqual(d,{name:"soup",volume:.5,unit:"cup"}))),76);
  assert.equal(await previewEdit({...pan,note:"I only ate half the salmon"},"offline",
    servingReply(300,d=>assert.equal(d.food,"salmon"))),150);
  for(const note of ["I only had a cup of rice and 100g of chicken","I ate one plate without rice","only rice and chicken"]) {
    assert.equal(await previewEdit({...pan,note},"offline",servingReply(320,d=>assert.equal(d.note,note))),320);
  }
  assert.equal(await previewEdit({...pan,portion:.5,note:"I only ate the chicken"},"offline",
    servingReply(157,d=>assert.equal(d.portion,.5))),157);
});

test("Only half the X preserves unrelated foods, and known swaps/removals/doubles use exact local math", async () => {
  const bowl = {
    prior: {
      name: "Chicken burrito bowl", language: "en", serving: "1 bowl (520 g)", mealCalories: 780,
      ingredients: ["Cooked white rice", "Grilled chicken breast", "Sour cream", "Cheddar cheese"],
      ingredientGrams: [160, 130, 45, 30],
    },
    selection: "all", portion: 1, nutrients: { protein: 52, carbs: 74, fat: 31 }, suggestions: [],
  };
  assert.equal(await previewEdit({ ...bowl, note: "Only half the rice" }, "offline", assert.fail), 676);
  assert.equal(await previewEdit({ ...bowl, note: "No rice" }, "offline", assert.fail), 572);
  assert.equal(await previewEdit({ ...bowl, note: "No sour cream" }, "offline", assert.fail), 691);
  assert.equal(await previewEdit({ ...bowl, note: "Double chicken" }, "offline", assert.fail), 976);
  assert.equal(await previewEdit({ ...bowl, note: "Cauliflower rice instead of white rice" }, "offline", assert.fail), 612);
  assert.equal(await previewEdit({ ...bowl, note: "Greek yogurt instead of sour cream" }, "offline", assert.fail), 724);
});

test("A serving of the named recipe keeps its original yield without absorbing named sides",async()=>{
  const tray={...pan,prior:{...pan.prior,name:"Baked lasagna",mealCalories:1450}};
  for (const note of ["I ate two slices of this lasagna","I only ate 2 slices of the baked lasagna"]) {
    assert.equal(await previewEdit({...tray,note},"offline",assert.fail),725);
  }
  for (const note of ["I only ate one bowl of rice","I ate two slices of the lasagna without cheese"]) {
    assert.equal(await previewEdit({...pan,note},"offline",servingReply(250,d=>assert.equal(d.note,note))),250);
  }
});
