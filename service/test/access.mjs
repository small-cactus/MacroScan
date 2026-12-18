import test from "node:test";
import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import { downloadIdentity, dayMs, reserve, accessFor, bundleID } from "../access.mjs";

const now = Date.UTC(2026, 11, 16, 18);
const guest = {id: "test", created: now - dayMs};
function setup() {
  const sqlite = new DatabaseSync(":memory:");
  sqlite.exec("CREATE TABLE accounts (id TEXT PRIMARY KEY, day TEXT, scans INTEGER, accurate INTEGER, searches INTEGER, started INTEGER); INSERT INTO accounts(id) VALUES ('test')");
  return {
    prepare: q => ({ bind: (...params) => ({run: () => ({meta:sqlite.prepare(q).run(...params)})}) }),
    batch: statements => statements.map(s => s.run())
  };
}

test("only verified download fields scoped to this app can be used as an account key", () => {
  const proof = {receiptType:"Production", bundleId:bundleID, appAppleId:6496864219, originalPurchaseDate:now-100, appTransactionId:"1234"};
  const id = downloadIdentity(proof, now);
  assert.ok(id);
  assert.equal(downloadIdentity({...proof, receiptCreationDate:now}, now+dayMs), id);
  const newAppProof = {receiptType:"Production", bundleId:"com.macroscan.app", appAppleId:6848914305, originalPurchaseDate:now-100, appTransactionId:"5678"};
  assert.equal(downloadIdentity(newAppProof, now), "download:Production:5678");
  assert.equal(downloadIdentity({...newAppProof, appAppleId:6496864219}, now), null);
  for (const changes of [{appAppleId:1},{appTransactionId:""},{receiptType:"Xcode"},{bundleId:"other"},{originalPurchaseDate:now+dayMs}])
    assert.equal(downloadIdentity({...proof, ...changes}, now), null);
  assert.equal(downloadIdentity(null, now), null);
});

test("24 hours including the old 250 boundary, then three, then next UTC day", async () => {
  const db = setup();
  for (let i=0;i<251;i++) assert.ok(await reserve(db,guest,now-1,null,"accurate","include"));
  const scan = time => reserve(db,guest,time,null,"fast","all");
  const results = await Promise.all(Array.from({length:7}, () => scan(now)));
  assert.equal(results.filter(Boolean).length,3);
  await results[0]();
  assert.ok(await scan(now));
  assert.equal(await scan(now),null);
  assert.ok(await scan(now+dayMs));
  await results[1]();
  assert.ok(await scan(now+dayMs));
  assert.ok(await scan(now+dayMs));
  assert.equal(await scan(now+dayMs),null);
});

test("mode reservations, failure rollback, legacy Plus and paid access",async()=>{
  const db=setup();
  const use=(mode, product=null, mask="all")=>reserve(db,guest,now,product,mode,mask);
  assert.equal(await use("fast",null,"include"),null);
  const release=await use("search");
  assert.equal(await use("search"),null);
  await release();
  assert.ok(await use("search"));
  assert.ok(await use("accurate"));
  assert.ok(await use("fast"));
  for(let i=3;i<20;i++) assert.ok(await use("accurate","macroscan_plus","include"));
  assert.equal(await use("fast","macroscan_plus"),null);
  for(const id of ["macroscan_app_monthly","macroscan_app_yearly","unlimited_yearly","macroscan_unlimited","macroscan_plusplus","macroscan_plusplus_yearly"])
    assert.ok(await use("accurate",id,"include"));
  assert.equal(accessFor(now+dayMs,now,null).unlimited,false);
});
