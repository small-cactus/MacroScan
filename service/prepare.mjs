// Offline adapter for the exported Worker. Never overwrite a newer deployment.
import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";

let code = readFileSync(process.argv[2], "utf8");
if (createHash("sha256").update(code).digest("hex") !== "eb4a3cbe470198f9fd5dc7aedc10f84c631920fef4bab11618dfdc5288450e0e")
  throw new Error("Service source changed. Reconcile access.mjs with the current Worker.");

function splice(begin, end, replacement) {
  const start = code.indexOf(begin);
  const finish = code.indexOf(end, start + begin.length);
  if (start < 0 || finish < 0) throw new Error("Missing integration point " + begin);
  code = code.slice(0, start) + replacement + code.slice(finish);
}
const access = readFileSync(new URL("access.mjs", import.meta.url), "utf8")
  .replaceAll("export ", "").replace("const dayMs = 86400000;", "");
code = code.replace("async function entitlement(token, now) {", access + "\nasync function applePayload(token, now) {");
splice("    const t = JSON.parse(new TextDecoder().decode(verified.payload));", '__name(entitlement,', [
  "    return JSON.parse(new TextDecoder().decode(verified.payload));",
  "  } catch { return null; }",
  "}",
  "async function entitlement(token, now) {",
  "  const t = await applePayload(token, now);",
  '  return t?.bundleId === bundle && products.includes(t.productId) && ["Sandbox", "Production"].includes(t.environment)',
  "    && !t.revocationDate && !t.isUpgraded && t.expiresDate > now && t.purchaseDate <= now && t.transactionId ? t.productId : null;",
  "}", ""
].join("\n"));
code = code.replace("      id = crypto.randomUUID();", [
  "      const download = downloadIdentity(await applePayload(data.appTransaction), now);",
  '      if (!download) return fail("app_verification", 401);',
  "      id = await hash(download);"
].join("\n"));
if (!code.includes('fail("app_verification"')) throw new Error("Missing guest identity check");
code = code
  .replace("      scans: today ?", "      introUntil: account.created + dayMs,\n      scans: today ?");
splice('  const plus = product === "macroscan_plus";\n  const unlimited = !!product', "  let ok = false;", [
  "  const refund = await reserve(db, account, now, product, data.mode, data.selection);",
  '  if (!refund) return fail("upgrade", 402);', ""
].join("\n"));
splice("    if (!ok)\n      await statement(", '\n  }\n}\n__name(handler', "    if (!ok) await refund();");
writeFileSync(process.argv[3], code, {flag: "wx"});
