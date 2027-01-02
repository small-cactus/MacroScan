import { test } from "node:test";
import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import { analyze, validate } from "../analysis.mjs";
import { staples } from "../estimator.mjs";
import foods from "../sr.json" with { type: "json" };
import worker, { runScan } from "../worker.mjs";
test("Worker, full food index and HTTP contract", async (t) => {
  const names = ["calories", "proteins", "carbohydrates", "fats", "fiber", "sodium"];
  const rows = new Map(foods.map((r) => [r[0], r]));
  const cases = [...staples];
  const assertPortion = async (parts) => {
    const description = parts.map(([name, id, g]) => g + " g " + name).join(" + ");
    const { food } = await analyze({ description, mode: "fast" }, "", () => {
      throw Error("unexpected network");
    });
    assert.equal(food.ingredients.length, parts.length);
    assert.equal(food.details.sources.length, new Set(parts.map((p) => p[1])).size);
    assert.deepEqual(
      food.ingredients.map((i) => i.grams),
      parts.map((p) => p[2]),
    );
    assert.ok(food.ingredients.every((i) => i.name && !i.wikipediaLink && i.id === undefined));
    for (const [i, k] of names.entries()) {
      const exact = parts.reduce((sum, [, id, g]) => sum + (rows.get(id)[i + 2] * g) / 100, 0);
      const tolerance = i === 0 || i === 5 ? 0.50001 : 0.05001;
      assert.ok(Math.abs(food[k].amount - exact) <= tolerance, description + " " + k);
    }
    return food;
  };
  await t.test("Each staple at nine weights and every ordered pair with fractional quantities", async () => {
    for (const item of cases) {
      for (const g of [1, 12.5, 55, 100, 140, 170, 300, 500, 1000]) await assertPortion([[...item, g]]);
      for (const other of cases)
        await assertPortion([
          [...item, 47.5],
          [...other, 68.25],
        ]);
    }
    assert.equal((await assertPortion([["egg whole hard boiled", 173424, 45]])).name, "Hard-boiled egg");
  });
  await t.test("Invalid selection, invalid image and oversize data are rejected before provider work", () => {
    const jpeg = "/9j/YQ==";
    for (const mode of ["fast", "accurate", "search"]) {
      for (const selection of ["all", "include", "exclude", "exclude+include"]) {
        assert.ok(validate({ mode, image: jpeg, selection }));
        assert.equal(validate({ mode, image: jpeg, selection, tiles: Array(4).fill(jpeg) }), mode !== "fast");
        assert.equal(validate({ mode, description: "apple", selection }), selection === "all");
      }
      for (const fields of [
        {},
        { description: " " },
        { description: "a".repeat(801) },
        { image: "file://photo" },
        { image: jpeg, tiles: [jpeg] },
        { image: jpeg, barcode: "bad" },
        { image: jpeg, hint: "a".repeat(401) },
      ])
        assert.equal(validate({ mode, ...fields }), false);
    }
  });
  const db = new DatabaseSync(":memory:");
  t.after(() => db.close());
  db.exec(`CREATE TABLE accounts(id TEXT PRIMARY KEY,created INTEGER,day TEXT,scans INTEGER,accurate INTEGER,searches INTEGER,started INTEGER);
    CREATE TABLE throttles(bucket TEXT PRIMARY KEY, n INTEGER, expires INTEGER);
    INSERT INTO accounts VALUES('guest',0,NULL,0,0,0,0)`);
  const env = {
    OPENAI_API_KEY: "offline-only",
    DB: {
      prepare(sql) {
        return {
          bind(...args) {
            return {
              first() {
                if (sql.includes("FROM sessions")) return db.prepare("SELECT * FROM accounts").get();
                return { n: 1 };
              },
              run() {
                if (sql.includes("RETURNING n")) return { results: db.prepare(sql).all(...args) };
                return { meta: db.prepare(sql).run(...args) };
              },
            };
          },
        };
      },
      batch: (statements) => statements.map((s) => s.run()),
    },
  };
  let behavior = "ok",
    requests = 0;
  const old = globalThis.fetch;
  t.after(() => {
    globalThis.fetch = old;
  });
  globalThis.fetch = async (url, options) => {
    assert.equal(url, "https://api.openai.com/v1/responses");
    requests++;
    if (behavior === "busy") return Response.json({ error: { code: "throttle" } }, { status: 429 });
    if (behavior === "broken") return Response.json({ status: "incomplete" });
    const body = JSON.parse(options.body);
    const complete = (...output) => Response.json({ status: "completed", output });
    if (body.tools?.[0].type === "web_search") return complete({ type: "web_search_call", status: "completed" });
    if (body.tool_choice === "required")
      return complete({
        type: "function_call",
        name: "investigate",
        call_id: "a",
        arguments: JSON.stringify({ foods: ["raw banana"], question: "edible serving weight", view: null }),
      });
    const food = {
      found: behavior !== "none",
      name: "Banana",
      summary: behavior === "none" ? "Which dish did you mean?" : "",
      serving: "100 g",
      basis: "mixed",
      looksEaten: false,
      ingredients: [{ name: "Banana", grams: 100, description: "", id: null }],
      references: [],
      uncertainty: 10,
      calories: 89,
      proteins: 1,
      carbohydrates: 23,
      fats: 0,
      fiber: 3,
      sodium: 1,
    };
    const answer = { type: "message", content: [{ type: "output_text", text: JSON.stringify(food) }] };
    if (body.stream) {
      const events = [
        {type: "response.output_text.delta", content_index: 0, output_index: 1, delta: JSON.stringify(food)},
        {type: "response.completed", response: {status: "completed", output: [answer]}},
      ];
      return new Response(events.map(e => "data: " + JSON.stringify(e) + "\n\n").join(""),
                          {headers: {"Content-Type":"text/event-stream"}});
    }
    return complete(answer);
  };
  async function submit(mode, stream = true, description = "banana", token = "a".repeat(72), titles = false, product = null, headers = {}) {
    const body = JSON.stringify(typeof description === "string" ? { mode, description } : { mode, ...description });
    const r = new Request("http://localhost/scan", {
      method: "POST",
      body,
      headers: {
        "Content-Length": String(Buffer.byteLength(body)),
        Authorization: "Bearer " + token,
        ...headers,
        ...(titles && {"X-Scan-Title": "1"}),
        Accept: stream ? "application/x-ndjson" : "application/json",
      },
    });
    const tasks = [];
    const ctx = {waitUntil: p => tasks.push(p)};
    const res = product
      ? await runScan(r, env, ctx, {id: "guest"}, Date.now(), product, JSON.parse(body))
      : await worker.fetch(r, env, ctx);
    const events = (await res.text())
      .trim()
      .split("\n")
      .map((s) => JSON.parse(s));
    await Promise.all(tasks);
    return { status: res.status, events, last: events.at(-1) };
  }
  await t.test("first guided Fast response carries a real credit and a retry is bound to the same input", async () => {
    const headers = {"X-Scan-Request":crypto.randomUUID(), "X-Scan-Tutorial":"1"};
    const run = text => submit("fast", true, text, undefined, true, null, headers);
    const count = () => db.prepare("SELECT scans FROM accounts").get().scans;
    for (let i = 0; i < 2; i++) {
      const response = await run("100g raw banana");
      assert.equal(response.status, 200);
      assert.equal(response.last.result.tutorialGift, true);
      assert.equal(count(), 0);
    }
    const different = await run("130g raw banana");
    assert.equal(different.last.result.tutorialGift, undefined);
    assert.equal(count(), 1);
    await run("130g raw banana");
    assert.equal(count(), 1);
    db.exec("DELETE FROM throttles; UPDATE accounts SET started=0,day=NULL,scans=0");
    requests = 0;
  });
  await t.test("internal testing needs an Apple signature and preserves free usage", async () => {
    const proof = {bundleId:"com.macroscan.app", receiptType:"Sandbox", applicationVersion:"25", receiptCreationDate:Date.UTC(2026,11,21)};
    const description = "100g raw banana";
    for (const token of [true, null, proof, JSON.stringify(proof), "invalid.jws.proof"]) {
      const denied = await submit("accurate",true,{description,testFlightAppTransaction:token});
      assert.equal(denied.status,403);
      assert.equal(denied.last.error,"testflight_unavailable");
    }
    assert.equal((await submit("accurate",true,{description,verifiedDownload:proof,unlimited:true})).status,402);
    assert.equal(requests,0);
    // Exercise the post-verification path without creating an Apple signature.
    for (const mode of ["fast","fast","fast","accurate","search"]) {
      const r = await runScan(new Request("https://example.invalid/scan"),env,{}, {id:"guest"},
        proof.receiptCreationDate,null,{mode,description},proof);
      assert.equal(r.status,200);
      assert.equal((await r.json()).food.calories.amount,89);
    }
    assert.equal(db.prepare("SELECT scans FROM accounts").get().scans,0);
    requests = 0; // Subsequent tests count their own mock model requests.
  });
  await t.test("calculation receipts isolate per-stage estimates from private debug fields", async () => {
    try {
      const photo = { image: "/9j/YQ==", cameraEvidence: { optics: {}, neuralPrior: {
        source: "rgb", grams: 160, calories: 149, sigma: 0.19,
      } } };
      for (const stream of [true, false]) {
        const r = await submit("fast", stream, photo, undefined, true, null, { "X-Scan-Receipt": "1" });
        const result = stream ? r.last.result : r.last;
        assert.equal(result.depthDebug, undefined);
        const record = result.scanReceipt;
        assert.equal(record.version, 2);
        assert.ok(record.startedAtMS > 0 && record.durationMS >= 0);
        assert.equal(record.calls.length, 1);
        const [call] = record.calls;
        assert.equal(call.status, "completed");
        assert.ok(call.startedAtMS >= record.startedAtMS && call.durationMS >= 0);
        assert.equal(call.streamed, stream);
        assert.equal(JSON.parse(call.outputs[0].text).serving, "100 g");
        assert.equal(record.primary.calories, 89);
        assert.equal(record.primary.ingredients[0].grams, 100);
        assert.equal(record.afterDatabase.calories, record.afterPeers.calories);
        assert.ok(record.neuralReconcile.weights.neuralMass > 0);
        assert.ok(record.afterPhysics.grams > record.primary.grams);
        assert.equal(record.afterRecentMatch.calories, result.food.calories.amount);
        assert.doesNotMatch(JSON.stringify(record), /usage|authorization|base64|YQ==|transaction/i);
      }
      const legacy = await submit("fast", false, photo);
      assert.equal(legacy.last.scanReceipt, undefined);
      behavior = "busy";
      for (const stream of [false, true]) {
        const failure = await submit("fast", stream, photo, undefined, true, "macroscan_app_yearly", { "X-Scan-Receipt": "1" });
        assert.equal(failure.last.error, "busy");
        const [failed] = failure.last.scanReceipt.calls;
        assert.equal(failed.httpStatus, 429);
        assert.equal(failed.status, "failed");
        assert.ok(failed.durationMS >= 0);
        assert.doesNotMatch(JSON.stringify(failure.last), /throttle|authorization|base64|YQ==|transaction/i);
      }
    } finally {
      behavior = "ok";
      db.exec("UPDATE accounts SET scans=0, accurate=0, searches=0, day=NULL");
      requests = 0;
    }
  });
  await t.test("X-Scan-Debug emits depthDebug only on internal builds when requested", async () => {
    const proof = {bundleId:"com.macroscan.app", receiptType:"Sandbox", applicationVersion:"30", receiptCreationDate:Date.UTC(2026,11,21)};
    const cameraEvidence = {
      optics: { equivalent35MM: 24 },
      depth: { columns: 16, rows: 12, fx: 13.5, fy: 13.5, zMM: Array(192).fill(420) },
    };
    const payload = { mode: "accurate", image: "/9j/YQ==", selection: "all", cameraEvidence };
    const debugReq = () => new Request("https://example.invalid/scan", { headers: { "X-Scan-Debug": "1" } });
    const plainReq = () => new Request("https://example.invalid/scan");

    try {
      // 1. Production env (no INTERNAL_BUILD): X-Scan-Debug is ignored
      const prodRes = await runScan(debugReq(), env, {}, { id: "guest" }, proof.receiptCreationDate, "macroscan_app_yearly", payload);
      assert.equal(prodRes.status, 200);
      assert.equal((await prodRes.json()).depthDebug, undefined);

      // 2. Internal build env without X-Scan-Debug header: depthDebug omitted
      const internalEnv = { ...env, INTERNAL_BUILD: "29,30" };
      const quietRes = await runScan(plainReq(), internalEnv, {}, { id: "guest" }, proof.receiptCreationDate, null, payload, proof);
      assert.equal(quietRes.status, 200);
      assert.equal((await quietRes.json()).depthDebug, undefined);

      // 3. Internal build env WITH X-Scan-Debug: 1: depthDebug included
      const debugRes = await runScan(debugReq(), internalEnv, {}, { id: "guest" }, proof.receiptCreationDate, null, payload, proof);
      assert.equal(debugRes.status, 200);
      const body = await debugRes.json();
      assert.ok(body.depthDebug);
      assert.equal(body.depthDebug.depthToolOffered, true);
      assert.equal(Array.isArray(body.depthDebug.fovDegreesXY), true);
      assert.equal(body.depthDebug.fovDegreesXY.length, 2);
    } finally {
      db.exec("UPDATE accounts SET scans=0, accurate=0, searches=0, day=NULL");
      requests = 0;
    }
  });
  await t.test("Quota and refunds across JSON, partial streams, no food, and retries", async () => {
    assert.equal((await submit("fast", false, "apple", "bad")).status, 401);
    assert.equal((await submit("wrong")).status, 400);
    assert.equal(requests, 0);
    for (const mode of ["accurate","search"]) {
      for (const stream of [true,false]) {
        const denial = await submit(mode, stream, "100g raw banana", undefined, true);
        assert.equal(denial.status,402);
        assert.equal(denial.last.error,"upgrade");
        assert.equal((await submit(mode,stream)).status,402);
      }
    }
    assert.equal(requests,0);
    assert.equal(db.prepare("SELECT scans FROM accounts").get().scans,0);
    const paid = "macroscan_app_yearly";
    for (const state of ["none", "busy", "broken"]) {
      behavior = state;
      for (const stream of [false, true]) {
        const { last } = await submit("accurate", stream, "banana", undefined, false, paid);
        if (state === "none") assert.equal((last.result ?? last).food, null);
        else assert.equal(last.error, state === "busy" ? "busy" : "analysis_failed");
        assert.equal(db.prepare("SELECT scans FROM accounts").get().scans, 0);
      }
    }
    behavior = "ok";
    const first = await submit("accurate", true, "banana", undefined, false, paid);
    assert.deepEqual(
      first.events.slice(0, -1).map((e) => e.stage),
      ["analyze", "usda", "web", "analyze"],
    );
    assert.equal(first.last.result.food.name, "Banana");
    assert.equal((await submit("accurate")).status, 402);
    assert.equal((await submit("search", false, "banana", undefined, false, paid)).last.food.name, "Banana");
    db.exec("UPDATE accounts SET scans=0,accurate=0,searches=0");
    for(let i=0;i<2;i++) assert.equal((await submit("fast",true,"100g raw banana")).status,200);
    assert.equal((await submit("fast", true, "100g raw banana")).last.food.calories.amount, 89);
    const before = requests;
    assert.equal((await submit("fast", true, "100g raw banana")).status, 402);
    assert.equal((await submit("fast")).status, 402);
    assert.equal(requests, before);
    assert.deepEqual([...Object.values(db.prepare("SELECT scans,accurate,searches FROM accounts").get())], [3, 0, 0]);
  });
  await t.test("Typed meals and photos share three daily Fast scans, including local staple matches", async () => {
    const photo = {image: "/9j/YQ==", selection: "all"};
    for (const inputs of [["100g raw banana", photo, "banana"], [photo, "banana", photo]]) {
      db.exec("UPDATE accounts SET scans=0,accurate=0,searches=0");
      for (const [i, input] of inputs.entries()) {
        assert.equal((await submit("fast", i !== 0, input)).status, 200);
        assert.equal(db.prepare("SELECT scans FROM accounts").get().scans, i + 1);
      }
      const before = requests;
      for (const input of [photo, "banana", "100g raw banana"]) {
        assert.equal((await submit("fast", true, input)).status, 402);
      }
      assert.equal(requests, before);
      assert.equal(db.prepare("SELECT scans FROM accounts").get().scans, 3);
    }
  });
  await t.test("Clarifications are refunded. Typed repeats still reserve one scan and respect the paywall", async () => {
    for (const stream of [false, true]) {
      db.exec("UPDATE accounts SET scans=0,accurate=0,searches=0");
      behavior = "none";
      const {last} = await submit("fast", stream, {description:"my usual", canClarify:true}, undefined, true);
      assert.equal((last.result ?? last).question,"Which dish did you mean?");
      assert.equal(db.prepare("SELECT scans FROM accounts").get().scans, 0);
      behavior = "ok";
      const before = requests;
      const saved = {useSavedPortion:true};
      assert.equal((await submit("accurate",stream,saved,undefined,true)).status,402);
      assert.equal((await submit("search",stream,saved,undefined,true)).status,402);
      const repeat = await submit("fast",stream,saved,undefined,true);
      assert.deepEqual(repeat.last.result ?? repeat.last, {reused:true});
      for (let n = 1; n <= 2; n++) {
        const entry = await submit("fast",stream,{description:"Cooked rice",componentGrams:150},undefined,true);
        assert.equal((entry.last.result ?? entry.last).food.calories.amount,195);
      }
      assert.equal((await submit("fast",stream,saved,undefined,true)).status,402);
      assert.equal(db.prepare("SELECT scans FROM accounts").get().scans,3);
      assert.equal(requests, before);
    }
  });
  await t.test("Opt-in title across all modes uses one reservation and no extra inference", async () => {
    for (const mode of ["fast","accurate","search"]) {
      db.exec("UPDATE accounts SET scans=0,accurate=0,searches=0");
      const before = requests;
      const {events, last} = await submit(mode, true, "banana", undefined, true, mode === "fast" ? null : "macroscan_plus");
      assert.deepEqual(events.slice(0,-1).filter(x => x.title), [{title:"Banana"}]);
      assert.equal(last.result.food.name, "Banana");
      if (mode === "fast") assert.equal(requests - before, 1);
      assert.equal(db.prepare("SELECT scans FROM accounts").get().scans, 1);
    }
  });
  await t.test("expired intro flags and migration of today's existing scans", async () => {
    const usage = async () => {
      const response = await worker.fetch(new Request("http://localhost/usage", {
        method:"POST", headers:{"Content-Length":"2", Authorization:"Bearer " + "b".repeat(72)}, body:"{}"
      }), env, {});
      return response.json();
    };
    const now = Date.now();
    const seed = db.prepare("UPDATE accounts SET created=?, day='intro', scans=2, accurate=1, searches=0, started=?");
    seed.run(now - 2000, now);
    const today = await usage();
    assert.equal(today.introUntil, 1);
    assert.equal(today.scans, 2);
    assert.equal((await submit("fast", true, "100g raw banana")).last.food.calories.amount, 89);
    assert.equal((await usage()).scans, 3);
    assert.equal((await submit("fast")).status, 402);
    seed.run(now - 86400000, now - 86400000);
    assert.equal((await usage()).scans, 0);
    assert.equal((await submit("fast", true, "100g raw banana")).last.food.calories.amount, 89);
    assert.equal((await usage()).scans, 1);
    seed.run(now - 100, now);
    assert.equal((await submit("fast", true, "100g raw banana")).last.food.calories.amount, 89);
    assert.equal((await usage()).scans, 3);
    assert.equal((await submit("fast")).status, 402);
  });
  await t.test("Editor questions use a small authenticated request without consuming a scan", async () => {
    const summary = { name: "Banana", serving: "100 g", ingredients: ["Banana"], language: "es" };
    const ask = (payload, auth = true) => {
      const body = JSON.stringify(payload);
      const headers = { "Content-Length": String(Buffer.byteLength(body)) };
      if (auth) headers.Authorization = "Bearer " + "b".repeat(72);
      return worker.fetch(new Request("http://localhost/edit-suggestions", { method: "POST", headers, body }), env, {});
    };
    const before = db.prepare("SELECT * FROM accounts").get();
    const calls = requests;
    assert.equal((await ask(summary, false)).status, 401);
    for (const bad of [{ image: "abc" }, { hint: "private" }, { assumption: "x".repeat(201) }, { editClues: ["a", "b", "c"] },
                       { editClues: [42] }, { editClues: ["x".repeat(121)] }, { language: "en prompt" },
                       { mealCalories: "200" }, { mealCalories: -1 }, { ingredientGrams: [1] },
                       { mealCalories: 200, ingredientGrams: [] }, { mealCalories: 200, ingredientGrams: [-1] },
                       { ingredients: [1] }, { name: "a".repeat(97) }]) {
      assert.equal((await ask({ ...summary, ...bad })).status, 400);
    }
    assert.equal(requests, calls);
    const questions = ["Lo comí frito", "Le puse miel"];
    let targets = ["Banana", "Honey"], deltas = [];
    let sent, redirect;
    globalThis.fetch = async (url, options) => {
      redirect = options.redirect;
      sent = JSON.parse(options.body);
      return Response.json({ status: "completed", output: [
        { content: [{ type: "output_text", text: JSON.stringify({ edits: questions.map((text, i) => ({ text, target: targets[i], calorieDelta: deltas[i] })) }) }] }
      ] });
    };
    const response = await ask(summary);
    assert.deepEqual(await response.json(), { questions });
    assert.equal(redirect, "manual");
    assert.equal(sent.store, false);
    assert.equal(sent.tools, undefined);
    assert.match(sent.instructions, /What would someone actually type/);
    assert.match(sent.instructions, /Spanish/);
    assert.match(sent.instructions, /use measurements/);
    assert.match(sent.instructions, /change the serving count/);
    const editClues = ["Yellow fruit: banana vs plantain"];
    await ask({ ...summary, assumption: "Assumed plain banana.", editClues });
    assert.deepEqual(JSON.parse(sent.input).editClues, editClues);
    assert.match(sent.instructions, /editClues as fallible hints/);
    assert.match(sent.instructions, /first-person edits/);
    assert.equal(JSON.parse(sent.input).assumption, "Assumed plain banana.");
    assert.match(sent.instructions, /homemade, packed, custom or build-your-own/);
    assert.match(sent.instructions, /mixed or blended dish/);
    assert.match(sent.instructions, /outer crust of pizza/);
    assert.match(sent.instructions, /itemized order, label or explicit customization outranks the picture/);
    assert.match(sent.instructions, /unknown origin, use the same default/);
    assert.doesNotMatch(sent.instructions, /Prefer an identifiable part a diner might leave behind/);
    questions[0] = "Eran 160 g";
    assert.deepEqual((await (await ask(summary)).json()).questions, [questions[1]]);
    assert.deepEqual(JSON.parse(sent.input), { name: "Banana", serving: "100 g", ingredients: ["Banana"] });
    questions.splice(0, 2, "Did you add syrup?", "I added honey");
    assert.deepEqual((await (await ask({ ...summary, language: "en" })).json()).questions, [questions[1]]);
    const bowl = { name: "Chipotle bowl", serving: "1 bowl", ingredients: ["Rice", "Chicken"], language: "en" };
    assert.deepEqual(sent.text.format.schema.properties.edits.items.required, ["target", "text"]);
    targets = [" Rice ", "rice."];
    questions.splice(0, 2, "I skipped the rice", "I had half the rice");
    assert.deepEqual((await (await ask(bowl)).json()).questions, ["I skipped the rice"]);
    targets = ["Chicken", "Rice"];
    questions.splice(0, 2, "I had tofu instead of chicken", "I had half the rice");
    assert.deepEqual((await (await ask(bowl)).json()).questions, questions);
    for (const extra of ["I ate half", "I had a quarter of the meal", "My avocado was whole", "I had less rice", "I had two Chipotle bowls", "I had a second bowl", "I ate twice as much", "I had another burrito", "I ate six ounces of steak", "I ate double the portion", "What if I had the dressing?"]) {
      questions.splice(0, 2, extra, "I ate half the rice");
      assert.deepEqual((await (await ask(bowl)).json()).questions, [questions[1]]);
    }
    const measured = { ...bowl, mealCalories: 520, ingredientGrams: [125, null] };
    questions.splice(0, 2, "I cooked it in butter", "I left the outer crust");
    deltas = [45, -80];
    const pair = questions.map((text, i) => ({ text, calorieDelta: deltas[i] }));
    assert.deepEqual(await (await ask(measured)).json(), { questions, suggestions: pair });
    assert.deepEqual(JSON.parse(sent.input).ingredientGrams, [125, null]);
    assert.equal(JSON.parse(sent.input).mealCalories, 520);
    assert.deepEqual(sent.text.format.schema.properties.edits.items.required, ["target", "text", "calorieDelta"]);
    deltas = [-520, -80];
    assert.deepEqual((await (await ask(measured)).json()).suggestions, [pair[1]]);
    deltas = [-450, -80];
    assert.equal((await (await ask(measured)).json()).suggestions.length, 1);
    deltas = [0, 55];
    assert.deepEqual((await (await ask(measured)).json()).suggestions, []);
    deltas = [-5, -10];
    questions.splice(0, 2, "My spread was almond butter", "My bread was whole wheat");
    assert.deepEqual((await (await ask(measured)).json()).suggestions, []);
    deltas = [-60, -80];
    questions.splice(0, 2, "My sauce was lighter", "I left the outer crust");
    assert.deepEqual((await (await ask(measured)).json()).suggestions, [{ text: "I left the outer crust", calorieDelta: -80 }]);
    globalThis.fetch = async () => { throw Error("offline"); };
    assert.deepEqual(await (await ask(summary)).json(), { questions: [] });
    assert.deepEqual(db.prepare("SELECT * FROM accounts").get(), before);
  });
});
