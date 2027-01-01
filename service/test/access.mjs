import test from "node:test";
import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import { isInternalDownload, downloadIdentity, dayMs, reserve, accessFor, bundleID } from "../access.mjs";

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

test("three scans from the first session, concurrent requests, refunds and UTC reset", async () => {
  const db = setup();
  const first = {...guest, created: now};
  assert.equal(await reserve(db,first,now,null,"fast","include"), null);
  const scan = time => reserve(db,first,time,null,"fast","all");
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
  for (const mode of ["accurate", "search"]) {
    assert.equal(await use(mode),null);
    assert.equal(await reserve(db,guest,now+dayMs,null,mode,"all"),null);
  }
  const release=await use("fast");
  await release();
  for(let i=0;i<3;i++) assert.ok(await use("fast"));
  assert.equal(await use("fast"),null);
  for(let i=3;i<20;i++) assert.ok(await use(i%2 ? "accurate" : "search","macroscan_plus","include"));
  assert.equal(await use("fast","macroscan_plus"),null);
  for(const id of ["macroscan_app_monthly","macroscan_app_yearly","unlimited_yearly","macroscan_unlimited","macroscan_plusplus","macroscan_plusplus_yearly"])
    assert.ok(await use("accurate",id,"include"));
  assert.equal(accessFor(now,null).unlimited,false);
});

test("midnight resets the quota even within the first 24 hours, but the download anniversary does not", async () => {
  const db = setup();
  const midnight = Date.UTC(2026, 11, 17);
  const use = at => reserve(db, {...guest, created: now}, at, null, "fast", "all");
  assert.ok(await use(now));
  assert.ok(await use(midnight - 1));
  assert.ok(await use(midnight));
  assert.ok(await use(midnight + 1));
  assert.ok(await use(midnight + 2));
  assert.equal(await use(now + dayMs), null);
});

for (const build of ["61", "62"]) test("external TestFlight " + build + " requires the scoped beta service and a valid sandbox download", () => {
  const proof = { applicationVersion: build, receiptType: "Sandbox", bundleId: "com.macroscan.app",
    appAppleId: 6848914305, receiptCreationDate: now };
  assert.equal(isInternalDownload(proof, now, "60," + build), true);
  for (const scope of [undefined, "", "60", build + "0", build === "61" ? "62" : "61"]) {
    assert.equal(isInternalDownload(proof, now, scope), false);
  }
  for (const change of [{ receiptType: "Production" }, { environment: "Production" },
    { applicationVersion: "63" }, { bundleId: bundleID }, { appAppleId: 6496864219 },
    { receiptCreationDate: now - 91 * dayMs }]) {
    assert.equal(isInternalDownload({ ...proof, ...change }, now, "60,61,62,63"), false);
  }
  const sunset = Date.UTC(2027, 3, 2);
  assert.equal(isInternalDownload({ ...proof, receiptCreationDate: sunset - 1 }, sunset, build), false);
});

test("only recent sandbox downloads for the exact internal build qualify", () => {
  const proof = {applicationVersion:"25", receiptType:"Sandbox", bundleId:"com.macroscan.app", receiptCreationDate:now};
  assert.equal(isInternalDownload(proof, now), true);
  assert.equal(isInternalDownload({...proof,applicationVersion:"26"},now),true);
  assert.equal(isInternalDownload({...proof,applicationVersion:"27"},now),true);
  assert.equal(isInternalDownload({...proof,applicationVersion:"28"},now),true);
  const build60 = {...proof, applicationVersion:"60"};
  assert.equal(isInternalDownload(build60,now,"59,60"),true);
  assert.equal(isInternalDownload(build60,now,"59"),false);
  assert.equal(isInternalDownload({...build60, receiptType:"Production"},now,"60"),false);
  const build59 = {...proof, applicationVersion:"59"};
  assert.equal(isInternalDownload(build59,now,"58,59"),true);
  assert.equal(isInternalDownload(build59,now,"58"),false);
  assert.equal(isInternalDownload({...build59, receiptType:"Production"},now,"59"),false);
  const build29 = {...proof, applicationVersion:"29"};
  const build30 = {...proof, applicationVersion:"30"};
  const build31 = {...proof, applicationVersion:"31"};
  const build32 = {...proof, applicationVersion:"32"};
  const build35 = {...proof, applicationVersion:"35"};
  assert.equal(isInternalDownload(build29, now, "29"), true);
  assert.equal(isInternalDownload(build30, now, "29,30"), true);
  assert.equal(isInternalDownload(build31, now, "29,30,31"), true);
  assert.equal(isInternalDownload(build32, now, "29,30,31,32"), true);
  assert.equal(isInternalDownload(build35, now, "29,30,31,32,33,34,35"), true);
  assert.equal(isInternalDownload(build35, now, "29,30,31,32"), false);
  assert.equal(isInternalDownload(build29, now, "29,30,31,32"), true);
  assert.equal(isInternalDownload(build32, now, "29,30,31"), false);
  assert.equal(isInternalDownload(build31, now, "29,30"), false);
  assert.equal(isInternalDownload(build30, now, "29"), false);
  assert.equal(isInternalDownload(build29, now, "28"), false);
  assert.equal(isInternalDownload(proof, now, "29"), false);
  assert.equal(isInternalDownload({...build29,receiptType:"Production"}, now, "29"), false);
  const end29 = Date.UTC(2027,2,22);
  assert.equal(isInternalDownload({...build29,receiptCreationDate:end29-1}, end29-1, "29"),true);
  assert.equal(isInternalDownload({...build29,receiptCreationDate:end29}, end29, "29"),false);
  assert.equal(isInternalDownload({...proof, appAppleId:6848914305}, now), true);
  assert.equal(isInternalDownload(null, now), false);
  assert.equal(isInternalDownload(proof, now + 91 * dayMs), false);
  const expiry = Date.UTC(2027,2,21);
  assert.equal(isInternalDownload({...proof,receiptCreationDate:expiry}, expiry), false);
  for (const change of [
    {applicationVersion:"1.0"}, {applicationVersion:"24"}, {applicationVersion:"61"},
    {applicationVersion:undefined}, {appAppleId:6496864219}, {bundleId:bundleID},
    {receiptType:"Production"}, {environment:"Production"}, {receiptType:"Xcode"},
    {receiptCreationDate:undefined}, {receiptCreationDate:now+300001},
    {transactionId:"1"}, {productId:"macroscan_plus"}
  ]) assert.equal(isInternalDownload({...proof,...change}, now),false);
});

function recoverableAccount() {
  const sql = new DatabaseSync(":memory:");
  sql.exec("CREATE TABLE accounts (id TEXT PRIMARY KEY, day TEXT, scans INTEGER, accurate INTEGER, searches INTEGER, started INTEGER); " +
    "CREATE TABLE throttles (bucket TEXT PRIMARY KEY,n INTEGER,expires INTEGER); " +
    "INSERT INTO accounts VALUES ('test','',0,0,0,0)");
  const db = {
    prepare: q => ({ bind: (...args) => () => ({ results: sql.prepare(q).all(...args) }) }),
    batch: statements => statements.map(s => s())
  };
  return {
    scan: (key, tutorial = false, at = now) => reserve(db, guest, at, null, "fast", "all", { key, tutorial }),
    count: () => sql.prepare("SELECT scans FROM accounts").get().scans,
    db,
  };
}

test("only one tutorial gift, then three regular checks regardless of retries or UTC reset", async () => {
  const {scan, count, db} = recoverableAccount();
  for (const [mode, selection] of [["search","all"],["accurate","all"],["fast","include"]])
    assert.equal(await reserve(db, guest, now, null, mode, selection, {key:"locked", tutorial:true}), null);
  const results = await Promise.all(Array.from({length:6}, (_, i) => scan(String(i), true)));
  assert.equal(results.filter(r => r?.gifted).length, 1);
  assert.equal(results.filter(Boolean).length, 4);
  assert.equal(count(), 3);
  assert.equal((await scan("0",true)).gifted, true);
  assert.equal((await scan("1")).gifted, false);
  assert.equal(count(), 3);
  assert.equal(await scan("new",true), null);
  assert.equal((await scan("0",true,now+dayMs)).gifted, false);
  assert.equal(count(), 1);
});

test("failed tutorial is returned, canceled stream cannot refund a recovery in progress", async () => {
  const {scan,count} = recoverableAccount();
  const first = await scan("a",true);
  await first();
  assert.equal((await scan("b",true)).gifted,true);
  const lost = await scan("c");
  const retry = await scan("c");
  assert.ok(retry);
  await lost();
  assert.equal(count(),1);
  assert.ok(await scan("c"));
  assert.equal(await scan("c"),null);
  assert.equal(count(),1);
  const failed = await scan("d");
  await failed();
  assert.equal(count(),1);
  assert.equal((await scan("e",true)).gifted,false);
});

test("a returning account cannot request a free tutorial after using a normal scan", async () => {
  const {scan,count} = recoverableAccount();
  assert.ok(await scan("ordinary"));
  assert.equal((await scan("tutorial",true)).gifted,false);
  assert.equal(count(),2);
});
