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
test("Decisions sees the portion once, original photo and each candidate, with strict output checks", async () => {
  for (const [choice, expected] of [["237 kcal",237],["hold",null],["-1",null],["hello",null],["100000",null]]) {
    const result = await previewEdit(input,"offline", async (url, options) => {
      assert.equal(url,"https://api.openai.com/v1/decisions");
      assert.equal(options.redirect,"manual");
      const {model,questions,input:[{content}]} = JSON.parse(options.body);
      assert.equal(model,"gpt-6-luna");
      assert.equal(content[0].image_url,"data:image/jpeg;base64,"+input.image);
      assert.equal(content[1].data.currentCalories,237);
      assert.deepEqual(content[1].data.suggestions,input.suggestions);
      const values=questions[1].choices.map(c=>c.value);
      assert.ok(values.length<=255 && values.includes("237 kcal") && values.includes("262 kcal"));
      assert.equal(values.length,new Set(values).size);
      return Response.json({answers:[{name:"ready",type:"predicate",probability:0.99},{name:"calories",type:"choice",choice}]});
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
    {type:"predicate",name:"ready",probability:0.2}, {type:"choice",name:"calories",choice:"237 kcal"}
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
