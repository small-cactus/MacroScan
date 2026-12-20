import { test } from "node:test";
import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import { readFileSync } from "node:fs";
import worker from "../worker.mjs";
import { validBatch } from "../metrics.mjs";

const example = () => ({
  channel: "release", build: 24, batch: crypto.randomUUID(),
  counts: { "note.applied.swap": 1, "suggestion.shown.2.milk": 2, "scan.camera.fast.succeeded": 1 }
});
const schema = readFileSync(new URL("../metrics-schema.sql", import.meta.url), "utf8");

test("Metrics accept only the fixed vocabulary, small counts and random receipts", () => {
  assert(validBatch(example()));
  for (const change of [
    { note:"private" }, { build: "user" }, { batch: "account-id" }, { channel:"user" },
    {counts:{"ingredient.detail":1}}, {counts:{"suggestion.shown.1.unknown":1}},
    {counts:{"offer.other.started.private":1}}, {counts:{launch: 1.5}}, {counts:{launch:-1}},
    {counts:{launch:256}}, {counts:{launch:"private"}}, {counts:{launch:true}}, {counts:{}}
  ]) assert(!validBatch({...example(), ...change}));
  const swift = readFileSync(new URL("../../MacroScan/Services/Engagement.swift", import.meta.url), "utf8");
  const events = swift.split("enum Event: String {")[1].split("}")[0].replaceAll(/\bcase\s+/g,"").split(/[,\s]+/).filter(Boolean);
  assert(events.length > 20);
  for (const e of events) assert(validBatch({...example(),counts:{[e]:1}}), e);
});

test("Analytics transactions merge counts without keeping per-batch activity, deduplicate and cap writes", async t => {
  const db = new DatabaseSync(":memory:");
  t.after(()=>db.close());
  db.exec(schema);
  const env = {
    METRICS_LIMIT:{ limit:async ({key})=>({success:key==="counts"}) },
    METRICS:{
      prepare(sql){return { bind(...args){return ()=>{const stmt=db.prepare(sql.replaceAll(/\?(\d+)/g,":n$1"));
        const params = Object.fromEntries(args.map((v,i)=>["n"+(i+1),v]));
        return {results:stmt.all(params)};
      }}}},
      batch(statements){ db.exec("BEGIN");try {const results=statements.map(f=>f());db.exec("COMMIT");return results}
        catch(e){db.exec("ROLLBACK");throw e}}
    }
  };
  const send=async(data,extra={})=>{
    const body=JSON.stringify(data);
    return (await worker.fetch(new Request("https://example.invalid/metrics",{method:"POST",body,
      headers:{"Content-Type":"application/json","Content-Length":String(Buffer.byteLength(body)),...extra}}),env,{})).status
  };
  const data=example(), read=()=>db.prepare("SELECT * FROM totals WHERE channel='release'").get();
  assert.equal(await send(data,{Authorization:"Bearer private"}),400);
  assert.equal(await send({...data,counts:{"notes.raw":1}}),400);
  assert.equal(read(),undefined);
  assert.equal(await send(data),204);
  assert.equal(await send(data),204);
  assert.equal(await send({...example(),counts:{"note.applied.swap":2,launch:1}}),204);
  assert.deepEqual(JSON.parse(read().counts),{...data.counts,"note.applied.swap":3,launch:1});
  assert.equal(read().batches,2);
  assert.equal(await send({...example(),channel:"beta"}),204);
  assert.equal(read().batches,2);
  assert.deepEqual(Object.keys(db.prepare("SELECT * FROM receipts LIMIT 1").get()),["batch","day","attempt"]);
  db.exec("UPDATE totals SET day=0; UPDATE receipts SET day=0");
  assert.equal(await send(example()),204);
  assert.equal(db.prepare("SELECT count(*) AS n FROM receipts").get().n,1);
  assert.equal(db.prepare("SELECT count(*) AS n FROM totals").get().n,1);
  db.exec("UPDATE totals SET batches=2000");
  assert.equal(await send(example()),429);
  assert.equal(read().batches,2000);
});

test("Quota summary counts active accounts by threshold without mixing days or counting refunds", () => {
  const db = new DatabaseSync(":memory:");
  try {
    db.exec(`CREATE TABLE accounts(created INTEGER, day TEXT, scans INTEGER, accurate INTEGER, searches INTEGER);
      INSERT INTO accounts VALUES (1,date('now'),0,0,0),(2,date('now'),1,0,0),
        (3,date('now'),3,1,1),(4,date('now'),4,2,0),(5,date('now','-1 day'),6,3,2);`);
    const sql = readFileSync(new URL("../usage-report.sql", import.meta.url), "utf8");
    const totals = db.prepare(sql).get();
    assert.deepEqual({...totals}, {
      accounts_examined:5,truncated:0,first_day_accounts:0,accounts_with_usage_today:3,
      accounts_at_two_today:2,accounts_at_three_today:2,accounts_past_three_today:1,
      scans_today:8,accurate_today:3,searches_today:1
    });
  } finally { db.close(); }
});
