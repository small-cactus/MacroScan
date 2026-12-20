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

const partial = {...input, portion:1, suggestions:[], note:"I only ate half of the rice"};
const score = (amount=4, probability=0.95) => [
  {name:"present", type:"predicate", probability}, {name:"share", type:"score", score:amount}
];
const reply = answers => async () => Response.json({answers});
test("A single Decisions call measures the original ingredient, then arithmetic preserves the rest", async () => {
  for (const [note,expected] of [
    ["I only ate half of the rice",409],["I ate 1/2 my rice",409],["Used 50% of the rice",409],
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
