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
// Integrate the source modules into the offline export without a bundler.
// Keep the pinned export's schema, validation, lookup, Apple and USDA code.
const source = name => readFileSync(new URL(name, import.meta.url), "utf8")
  .replace(/^import\s+\{[^}]+\}\s+from\s+"[^"]+";$/gm, "").replace(/^export /gm, "");
splice("// tools.mjs", "// scan-profile.json", "");
splice("async function analyze(", "// worker.mjs", [
  'import { Buffer } from "node:buffer";',
  source("camera-geometry.mjs"), source("image-tools.mjs"), source("evidence.mjs"), source("meal-copy.mjs"), source("portion-evidence.mjs"), source("estimator.mjs"), source("progress.mjs"),
  "function analyze(input, key, fetcher = fetch, profile = defaultProfile, images, progress, signal) {",
  "  const config = {...profile, prompts:profile.prompts ?? defaultProfile.prompts};",
  "  return estimate(input, key, fetcher, config, {validate, directions, lookup, packaged, portionTool, scalePortions, formatResult}, images, progress, signal);",
  "}", ""
].join("\n"));
const route = "await analyze(data, env.OPENAI_API_KEY, void 0, activeProfile(account.profile))";
if (!code.includes(route)) throw Error("Missing scan route");
code = code.replace(route, route.slice(0,-1) + ", env.IMAGES)");
const reservation = '  if (!refund) return fail("upgrade", 402);';
if (!code.includes(reservation)) throw Error("Missing quota reservation");
code = code.replace(reservation, [
  reservation,
  '  if (data.mode !== "fast" && request.headers.get("Accept") === "application/x-ndjson") {',
  '    return streamScan((progress, signal) => analyze(data, env.OPENAI_API_KEY, void 0,',
  '      activeProfile(account.profile), env.IMAGES, progress, signal), refund, ctx);',
  '  }'
].join("\n"));
writeFileSync(process.argv[3], code, {flag: "wx"});
