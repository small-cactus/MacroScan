// A verified download provides a stable guest identity, never a subscription.
export const dayMs = 86400000;
export const bundleID = "com.smallcactus.MacroScan";
export const appIdentities = {
  "com.smallcactus.MacroScan": 6496864219,
  "com.macroscan.app": 6848914305,
};

export function downloadIdentity(payload, now) {
  const environment = payload?.receiptType ?? payload?.environment;
  const id = payload?.appTransactionId;
  const expectedAppleId = appIdentities[payload?.bundleId];
  if (!expectedAppleId || !["Production", "Sandbox"].includes(environment) ||
      (environment === "Production" && Number(payload.appAppleId) !== expectedAppleId) ||
      typeof id !== "string" || !/^[0-9]{1,80}$/.test(id) ||
      !Number.isSafeInteger(payload.originalPurchaseDate) || payload.originalPurchaseDate <= 0 ||
      payload.originalPurchaseDate > now + 300000) return null;
  return ["download", environment, id].join(":");
}

// Only accept the decoded result of applePayload, never the request body.
// Builds 61 and 62 also go to external TestFlight. Require the beta Worker's
// explicit build scope in addition to the signed sandbox receipt for it.
const internalBuilds = new Map([["25", Date.UTC(2027, 2, 21)], ["26", Date.UTC(2027, 2, 21)], ["27", Date.UTC(2027, 2, 21)], ["28", Date.UTC(2027, 2, 21)], ["29", Date.UTC(2027, 2, 22)], ["30", Date.UTC(2027, 2, 22)], ["31", Date.UTC(2027, 2, 22)], ["32", Date.UTC(2027, 2, 22)], ["33", Date.UTC(2027, 2, 23)], ["34", Date.UTC(2027, 2, 23)], ["35", Date.UTC(2027, 2, 23)], ["36", Date.UTC(2027, 2, 23)], ["37", Date.UTC(2027, 2, 23)], ["38", Date.UTC(2027, 2, 23)], ["39", Date.UTC(2027, 2, 23)], ["40", Date.UTC(2027, 2, 23)], ["41", Date.UTC(2027, 2, 23)], ["42", Date.UTC(2027, 2, 23)], ["43", Date.UTC(2027, 2, 23)], ["44", Date.UTC(2027, 2, 23)], ["45", Date.UTC(2027, 2, 23)], ["46", Date.UTC(2027, 2, 23)], ["47", Date.UTC(2027, 2, 23)], ["48", Date.UTC(2027, 2, 23)], ["49", Date.UTC(2027, 2, 23)], ["50", Date.UTC(2027, 2, 23)], ["51", Date.UTC(2027, 2, 24)], ["52", Date.UTC(2027, 2, 24)], ["53", Date.UTC(2027, 2, 24)], ["54", Date.UTC(2027, 2, 24)], ["55", Date.UTC(2027, 2, 25)], ["56", Date.UTC(2027, 2, 25)], ["57", Date.UTC(2027, 2, 26)], ["58", Date.UTC(2027, 2, 27)], ["59", Date.UTC(2027, 3, 1)], ["60", Date.UTC(2027, 3, 1)], ["61", Date.UTC(2027, 3, 2)], ["62", Date.UTC(2027, 3, 2)]]);

export function isInternalDownload(proof, now, scopedBuild) {
  if (scopedBuild === undefined && ["61", "62"].includes(proof?.applicationVersion)) return false;
  if (scopedBuild !== undefined) {
    const allowed = String(scopedBuild).split(",").map((v) => v.trim()).filter(Boolean);
    if (!allowed.includes(proof?.applicationVersion)) return false;
  }
  const end = internalBuilds.get(proof?.applicationVersion);
  return !!end && now < end && proof.bundleId === "com.macroscan.app" &&
    proof.receiptType === "Sandbox" && (!proof.environment || proof.environment === "Sandbox") &&
    (proof.appAppleId == null || proof.appAppleId === appIdentities[proof.bundleId]) &&
    Number.isSafeInteger(proof.receiptCreationDate) &&
    proof.receiptCreationDate > now - 90 * dayMs && proof.receiptCreationDate <= now + 300000 &&
    !proof.productId && !proof.transactionId;
}

export function accessFor(now, product) {
  const plus = product === "macroscan_plus";
  const unlimited = !!product && !plus;
  return {
    unlimited, circle: unlimited || plus, limit: plus ? 20 : 3, detailed: unlimited || plus,
    window: new Date(now).toISOString().slice(0, 10)
  };
}

export async function reserve(db, account, now, product, mode, selection, recovery) {
  const rule = accessFor(now, product);
  if (mode !== "fast" && !rule.detailed) return null;
  if (selection && selection !== "all" && !rule.circle) return null;
  const accurate = Number(mode === "accurate"), search = Number(mode === "search");
  const args = [account.id, rule.window];
  if (recovery && !rule.unlimited) {
    return reserveRecoverable(db, account.id, now, rule, accurate, search, recovery, !product);
  }
  // D1 executes the reset and conditional increment in one transaction.
  const [, result] = await db.batch([
    db.prepare("UPDATE accounts SET day=?, scans=0, accurate=0, searches=0 WHERE id=? AND day IS NOT ?")
      .bind(rule.window, ...args),
    db.prepare("UPDATE accounts SET scans=scans+1, accurate=accurate+?, searches=searches+?, started=? " +
      "WHERE id=? AND day=? AND (?=1 OR scans<?)")
      .bind(accurate, search, now, ...args, Number(rule.unlimited), rule.limit)
  ]);
  if (!result.meta.changes) return null;
  return () => db.prepare("UPDATE accounts SET scans=max(scans-1,0), accurate=max(accurate-?,0), " +
      "searches=max(searches-?,0) WHERE id=? AND day=?")
    .bind(accurate, search, ...args).run();
}

// A recoverable scan uses an opaque, account- and input-bound key in the
// existing expiring throttle store. No meals or results are stored here.
// n = 0 (ordinary) or 1 (introductory) before reservation. Adding two per
// attempt preserves that bit. Only the first attempt increments the counter.
// D1 serializes all four statements together, including concurrent first scans.
async function reserveRecoverable(db, id, now, rule, accurate, search, recovery, free) {
  const day = rule.window;
  const bucket = "scan:" + recovery.key;
  const statement = (sql, ...args) => db.prepare(sql).bind(...args);
  const gift = Number(free && recovery.tutorial && !accurate && !search);
  const [, , , receipt] = await db.batch([
    statement("UPDATE accounts SET day=?, scans=0, accurate=0, searches=0 WHERE id=? AND day IS NOT ?", day, id, day),
    statement("INSERT INTO throttles(bucket,n,expires) " +
      "SELECT ?, CASE WHEN ?=1 AND started=0 AND scans=0 THEN 1 ELSE 0 END, ? " +
      "FROM accounts WHERE id=? AND scans<? ON CONFLICT(bucket) DO UPDATE " +
      "SET n=excluded.n, expires=excluded.expires WHERE throttles.expires<=?", bucket, gift, now + dayMs, id, rule.limit, now),
    statement("UPDATE accounts SET scans=scans+1-(SELECT n FROM throttles WHERE bucket=?), " +
      "accurate=accurate+?, searches=searches+?, started=? WHERE id=? AND " +
      "EXISTS (SELECT 1 FROM throttles WHERE bucket=? AND n IN (0,1))",
      bucket, accurate, search, now, id, bucket),
    statement("UPDATE throttles SET n=n+2 WHERE bucket=? AND n<6 AND expires>? RETURNING n",
      bucket, now)
  ]);
  const n = receipt.results?.[0]?.n;
  if (!n) return null;
  const gifted = n % 2 === 1;
  const refund = async () => {
    // A disconnected first stream may finish after its replacement. The
    // replacement still owns the reservation. Never refund a delivered retry.
    if (n >= 4) return;
    await db.batch([
      statement("UPDATE accounts SET scans=max(scans-?,0), accurate=max(accurate-?,0), " +
        "searches=max(searches-?,0), started=CASE WHEN ?=1 AND started=? THEN 0 ELSE started END " +
        "WHERE id=? AND day=? AND EXISTS (SELECT 1 FROM throttles WHERE bucket=? AND n=?)",
        Number(!gifted), accurate, search, Number(gifted), now, id, day, bucket, n),
      statement("DELETE FROM throttles WHERE bucket=? AND n=?", bucket, n)
    ]);
  };
  refund.gifted = gifted;
  return refund;
}
