import test from "node:test";
import assert from "node:assert/strict";
import {streamScan} from "../progress.mjs";

function fixture(run) {
  const tasks = [];
  let refunds = 0;
  const response = streamScan(run, () => { refunds++ }, {waitUntil(task) {tasks.push(task)}});
  return {response, async refunds() {await Promise.all(tasks);return refunds}};
}

test("Scan streams only public stage names before the result without a second request", async () => {
  const pending = Promise.withResolvers();
  const {response,refunds} = fixture(async report => {
    report("inspect");report("inspect");report("untrusted");report("web");
    return pending.promise;
  });
  assert.match(response.headers.get("Content-Type"), /ndjson/);
  const reader = response.body.pipeThrough(new TextDecoderStream()).getReader();
  assert.deepEqual(JSON.parse((await reader.read()).value),{stage:"inspect"});
  assert.deepEqual(JSON.parse((await reader.read()).value),{stage:"web"});
  pending.resolve({food:{name:"Test"}});
  assert.deepEqual(JSON.parse((await reader.read()).value),{result:{food:{name:"Test"}}});
  assert.equal((await reader.read()).done,true);
  assert.equal(await refunds(),0);
});

test("Errors and no-food scans close cleanly and refund exactly once", async () => {
  for(const [run,expected] of [
    [async()=>{throw Error("provider_429_private")},{error:"busy"}],
    [async()=>{throw Error("private")},{error:"analysis_failed"}],
    [async()=>({food:null}),{result:{food:null}}]
  ]) {
    const {response,refunds}=fixture(run);
    assert.deepEqual(JSON.parse(await response.text()),expected);
    assert.equal(await refunds(),1);
  }
});

test("Canceled streams abort work and refund even if a result arrives late", async()=>{
  const pending=Promise.withResolvers();
  let signal;
  const {response,refunds}=fixture(async(report,s)=>{signal=s;report("usda");return pending.promise});
  await response.body.cancel();
  assert.ok(signal.aborted);
  pending.resolve({food:{name:"Late"}});
  assert.equal(await refunds(),1);
});
