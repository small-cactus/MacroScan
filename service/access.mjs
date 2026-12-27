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
// These builds must be exported with testFlightInternalTestingOnly. Remove
// expired entries rather than widening the match to a marketing version.
const internalBuilds = new Map([["25", Date.UTC(2027, 2, 21)], ["26", Date.UTC(2027, 2, 21)], ["27", Date.UTC(2027, 2, 21)], ["28", Date.UTC(2027, 2, 21)], ["29", Date.UTC(2027, 2, 22)], ["30", Date.UTC(2027, 2, 22)], ["31", Date.UTC(2027, 2, 22)], ["32", Date.UTC(2027, 2, 22)], ["33", Date.UTC(2027, 2, 23)], ["34", Date.UTC(2027, 2, 23)], ["35", Date.UTC(2027, 2, 23)], ["36", Date.UTC(2027, 2, 23)], ["37", Date.UTC(2027, 2, 23)], ["38", Date.UTC(2027, 2, 23)], ["39", Date.UTC(2027, 2, 23)], ["40", Date.UTC(2027, 2, 23)], ["41", Date.UTC(2027, 2, 23)], ["42", Date.UTC(2027, 2, 23)], ["43", Date.UTC(2027, 2, 23)], ["44", Date.UTC(2027, 2, 23)], ["45", Date.UTC(2027, 2, 23)], ["46", Date.UTC(2027, 2, 23)], ["47", Date.UTC(2027, 2, 23)], ["48", Date.UTC(2027, 2, 23)], ["49", Date.UTC(2027, 2, 23)], ["50", Date.UTC(2027, 2, 23)], ["51", Date.UTC(2027, 2, 24)], ["52", Date.UTC(2027, 2, 24)], ["53", Date.UTC(2027, 2, 24)], ["54", Date.UTC(2027, 2, 24)], ["55", Date.UTC(2027, 2, 25)], ["56", Date.UTC(2027, 2, 25)], ["57", Date.UTC(2027, 2, 26)], ["58", Date.UTC(2027, 2, 27)]]);

export function isInternalDownload(proof, now, scopedBuild) {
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

export async function reserve(db, account, now, product, mode, selection) {
  const rule = accessFor(now, product);
  if (mode !== "fast" && !rule.detailed) return null;
  if (selection && selection !== "all" && !rule.circle) return null;
  const accurate = Number(mode === "accurate"), search = Number(mode === "search");
  const args = [account.id, rule.window];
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
