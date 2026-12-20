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
