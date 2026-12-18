// The app download proves access to the introductory day. It never proves a subscription.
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

export function accessFor(created, now, product) {
  const intro = now >= created && now < created + dayMs;
  const plus = product === "macroscan_plus";
  const unlimited = intro || (!!product && !plus);
  return {
    unlimited, circle: unlimited || plus, limit: plus ? 20 : 3, special: plus ? 20 : 1,
    // Scans before the anniversary must not consume the next three.
    window: intro ? "intro" : new Date(now).toISOString().slice(0, 10)
  };
}

export async function reserve(db, account, now, product, mode, selection) {
  const rule = accessFor(account.created, now, product);
  if (selection && selection !== "all" && !rule.circle) return null;
  const accurate = Number(mode === "accurate"), search = Number(mode === "search");
  const args = [account.id, rule.window];
  // D1 executes the reset and conditional increment in one transaction.
  const [, result] = await db.batch([
    db.prepare("UPDATE accounts SET day=?, scans=0, accurate=0, searches=0 WHERE id=? AND day IS NOT ?")
      .bind(rule.window, ...args),
    db.prepare("UPDATE accounts SET scans=scans+1, accurate=accurate+?, searches=searches+?, started=? " +
      "WHERE id=? AND day=? AND (?=1 OR (scans<? AND (?=0 OR accurate<?) AND (?=0 OR searches<?)))")
      .bind(accurate, search, now, ...args, Number(rule.unlimited), rule.limit, accurate, rule.special, search, rule.special)
  ]);
  if (!result.meta.changes) return null;
  return () => db.prepare("UPDATE accounts SET scans=max(scans-1,0), accurate=max(accurate-?,0), " +
      "searches=max(searches-?,0) WHERE id=? AND day=?")
    .bind(accurate, search, ...args).run();
}
