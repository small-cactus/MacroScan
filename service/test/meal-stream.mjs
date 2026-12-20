import test from "node:test";
import assert from "node:assert/strict";
import { readMealStream } from "../meal-stream.mjs";
import { streamScan } from "../progress.mjs";

const packet = (event) => "event: " + event.type + "\r\ndata: " + JSON.stringify(event) + "\r\n\r\n";
const text = (delta) => packet({type:"response.output_text.delta", delta, output_index:1, content_index:0});
const result = {status:"completed", output:[]};
const end = packet({type:"response.completed",response:result});

test("Title is delivered before completion, once, across arbitrary UTF-8 and escaped quote splits", async () => {
  const gate = Promise.withResolvers();
  let input;
  const provider = new Response(new ReadableStream({start(c) { input = c; }}));
  const write = (s) => {
    for (const byte of new TextEncoder().encode(s)) input.enqueue(new Uint8Array([byte]));
  };
  const titles = [];
  const final = readMealStream(provider, name => { titles.push(name); gate.resolve(name); });
  write(text('{"found":true,"name":"**salade \\"Ni'));
  write(text('çoise\\"**",'));
  assert.equal(await gate.promise, 'Salade "Niçoise"');
  write(text('"ingredients":[{"name":"other"}]}') + end);
  assert.deepEqual(await final, result);
  assert.equal(titles.length, 1);
});

test("Tool arguments, reasoning, nested names, negative and malformed results never become titles", async () => {
  for (const prefix of [
    '{"found":false,"name":"none",', '{"ingredients":[{"name":"salt",',
    '{"found":true,"name":"unterminated', '{"found":true,"name":"unknown",',
    '{"found":true,"name":"https://example.com",', '{"found":true,"name":"a\\nb",',
    '{"found":true,"name":"\\ud800",', '{"found":true,"name":"' + "a".repeat(1200) + '",',
  ]) {
    const noise = packet({type:"response.function_call_arguments.delta",delta:'{"found":true,"name":"query",'});
    assert.deepEqual(await readMealStream(new Response(noise + text(prefix) + end), assert.fail),result);
  }
});

test("A title followed by a disconnect is refunded, never a successful scan", async () => {
  let refunds = 0;
  const tasks = [];
  const response = streamScan(
    report => readMealStream(new Response(text('{"found":true,"name":"焼き魚",')), report.title),
    () => { refunds++; }, {waitUntil(p) { tasks.push(p); }}, true);
  const events = (await response.text()).trim().split("\n").map(x => JSON.parse(x));
  await Promise.all(tasks);
  assert.deepEqual(events,[{title:"焼き魚"},{error:"analysis_failed"}]);
  assert.equal(refunds,1);
});

test("Streaming labels require opt-in and only expose short meal fields in the selected structured output", async () => {
  const meal = JSON.stringify({found:true,name:"Rice bowl",serving:"1 bowl",summary:'"name":"noise"',
    unrelated:[{name:"Noise"}],ingredients:[{name:"rice, steamed"},{name:"egg"},{name:"egg"},
      {name:"https://example.com"},{name:"tomato"},{name:"胡瓜"},{name:"sesame"},{name:"salt"}]});
  const encoded = Array.from(meal).map(text).join("") + end;
  for(const labels of [true,false]){
    const stream = streamScan(async progress => {
      await readMealStream(new Response(encoded), progress.title, progress.label);
      return {food:{name:"Rice bowl"}};
    },assert.fail,{waitUntil(){}},true,labels);
    const lines=(await stream.text()).trim().split("\n").map(l=>JSON.parse(l));
    assert.deepEqual(lines.filter(l=>l.label).map(l=>l.label),
      labels?["1 bowl","Rice, steamed","Egg","Tomato","胡瓜","Sesame"]:[]);
    assert.equal(lines.at(-1).result.food.name,"Rice bowl");
  }
});
