// Aggregate usage only. The endpoint has no account, meal or model access.
const allowed = new Set(`launch onboardingComplete camera gallery typed circle barcode scanStarted scanFailed scanSucceeded
previewDiscarded mealSaved corrected deleted weightSaved history paywall purchaseStarted purchased purchaseCancelled
purchasePending purchaseFailed restoreStarted restored restoreEmpty restoreFailed reviewRequested remindersScheduled
reminderError editorOpened editorPreview editorSaved editorEmpty editBlocked editCancelled editFailed suggestionsReady
suggestionsWait suggestionsSlow galleryDecodeFailed`.split(/\s+/));

function expand(...groups) {
  let keys = [""];
  for (const group of groups) keys = keys.flatMap(k => group.split(" ").map(v => k ? k + "." + v : v));
  for (const k of keys) allowed.add(k);
}
const intents = "portion count brand swap prep sauce oil sweetener milk crust side add remove other";
const surfaces = "feature firstMeal scanLimit onboarding other";
const modes = "fast accurate search";
expand("suggestion", "shown selected removed submitted applied", "1 2", intents);
expand("note", "submitted applied alone alongside", intents);
expand("edit", "submitted applied", "typed suggestion combined portion");
expand("offer", surfaces, "shown closed");
expand("offer", surfaces, "started verified cancelled failed pending", "annual monthly");
expand("scan", "camera gallery barcode circle typed edit photo", modes, "started succeeded failed cancelled blocked");
expand("speed", modes, "under3 under6 under10 under20 longer");
expand("portion", "quarter half threeQuarters pieces reset");
expand("reached paused", "welcome accuracy labels practice privacy gender age body activity goal pace loading blueprint");
expand("tab", "home insights profile");

export function validBatch(data) {
  if (!data || typeof data !== "object" || Object.keys(data).sort().join(",") !== "batch,build,channel,counts" ||
      typeof data.batch !== "string" || !/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(data.batch) ||
      !Number.isInteger(data.build) || data.build < 1 || data.build > 9999 ||
      !["release", "beta"].includes(data.channel) || !data.counts || typeof data.counts !== "object" ||
      Array.isArray(data.counts)) return false;
  const entries = Object.entries(data.counts);
  return entries.length > 0 && entries.length <= 80 &&
    entries.every(([k,v]) => allowed.has(k) && Number.isInteger(v) && v > 0 && v <= 255);
}

// A single transaction. A retry after a lost response cannot add the same counts twice.
// Keep only daily totals and temporary random receipts with no activity attached.
export async function storeBatch(db, data, now) {
  const day = Math.floor(now / 86400000);
  const stmt = (sql, ...args) => db.prepare(sql).bind(...args);
  const attempt = crypto.randomUUID();
  // The server-generated attempt distinguishes this insert from a replay, even
  // on a different connection. A receipt never stores the activity or build.
  const results = await db.batch([
    stmt(`INSERT OR IGNORE INTO receipts(batch,day,attempt)
          SELECT ?1, ?2, ?3 WHERE (SELECT coalesce(sum(batches),0) FROM totals WHERE day=?2) < 2000`,
          data.batch, day, attempt),
    stmt(`INSERT INTO totals(day,channel,build,batches,counts)
      SELECT ?1, ?2, ?3, 1, ?4
      WHERE EXISTS (SELECT 1 FROM receipts WHERE batch=?5 AND attempt=?6)
      ON CONFLICT(day,channel,build) DO UPDATE SET batches=batches+1,
        counts=json_patch(totals.counts, (SELECT json_group_object(key,
          value + coalesce(json_extract(totals.counts, '$."' || key || '"'), 0)) FROM json_each(excluded.counts)))`,
      day, data.channel, data.build, JSON.stringify(data.counts), data.batch, attempt),
    stmt("SELECT 1 FROM receipts WHERE batch=?1", data.batch),
    stmt("DELETE FROM receipts WHERE day < ?1", day - 2),
    stmt("DELETE FROM totals WHERE day < ?1", day - 89)
  ]);
  return results[2].results.length === 1;
}

export async function ingestMetrics(request, env) {
  const response = status => new Response(null, { status, headers: { "Cache-Control": "no-store" } });
  if (!env.METRICS || !env.METRICS_LIMIT) return response(503);
  if (request.method !== "POST" || request.headers.has("authorization") || request.headers.has("cookie") ||
      new URL(request.url).search || request.headers.get("content-type") !== "application/json") return response(400);
  const length = Number(request.headers.get("content-length"));
  if (!length || length > 8192) return response(413);
  const data = await request.json().catch(() => null);
  if (!validBatch(data)) return response(400);
  // Anonymous global edge budget. Do not use an IP or account as a key.
  if (!(await env.METRICS_LIMIT.limit({ key: "counts" })).success) return response(429);
  return response(await storeBatch(env.METRICS, data, Date.now()) ? 204 : 429);
}
