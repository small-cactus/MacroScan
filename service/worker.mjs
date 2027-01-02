import { ingestMetrics } from "./metrics.mjs";
import { createRemoteJWKSet, jwtVerify, compactVerify, decodeProtectedHeader } from "jose";
import { X509Certificate } from "node:crypto";
import { Buffer } from "node:buffer";
import { activeProfile } from "./profile.mjs";
import { analyze, validate } from "./analysis.mjs";
import { page } from "./pages.mjs";
import { reserve, dayMs, downloadIdentity, isInternalDownload, appIdentities } from "./access.mjs";
import { validEditSummary, editSuggestions } from "./edit-suggestions.mjs";
import { validPreview, previewEdit } from "./edit-preview.mjs";
import { streamScan } from "./progress.mjs";
const bundles = new Set(Object.keys(appIdentities));
const keys = createRemoteJWKSet(new URL("https://appleid.apple.com/auth/keys"));
const root = new X509Certificate(
  "-----BEGIN CERTIFICATE-----\nMIICQzCCAcmgAwIBAgIILcX8iNLFS5UwCgYIKoZIzj0EAwMwZzEbMBkGA1UEAwwS\nQXBwbGUgUm9vdCBDQSAtIEczMSYwJAYDVQQLDB1BcHBsZSBDZXJ0aWZpY2F0aW9u\nIEF1dGhvcml0eTETMBEGA1UECgwKQXBwbGUgSW5jLjELMAkGA1UEBhMCVVMwHhcN\nMTQwNDMwMTgxOTA2WhcNMzkwNDMwMTgxOTA2WjBnMRswGQYDVQQDDBJBcHBsZSBS\nb290IENBIC0gRzMxJjAkBgNVBAsMHUFwcGxlIENlcnRpZmljYXRpb24gQXV0aG9y\naXR5MRMwEQYDVQQKDApBcHBsZSBJbmMuMQswCQYDVQQGEwJVUzB2MBAGByqGSM49\nAgEGBSuBBAAiA2IABJjpLz1AcqTtkyJygRMc3RCV8cWjTnHcFBbZDuWmBSp3ZHtf\nTjjTuxxEtX/1H7YyYl3J6YRbTzBPEVoA/VhYDKX1DyxNB0cTddqXl5dvMVztK517\nIDvYuVTZXpmkOlEKMaNCMEAwHQYDVR0OBBYEFLuw3qFYM4iapIqZ3r6966/ayySr\nMA8GA1UdEwEB/wQFMAMBAf8wDgYDVR0PAQH/BAQDAgEGMAoGCCqGSM49BAMDA2gA\nMGUCMQCD6cHEFl4aXTQY2e3v9GwOAEZLuN+yRhHFD/3meoyhpmvOwgPUnPWTxnS4\nat+qIxUCMG1mihDK1A3UT82NQz60imOlM27jbdoXt2QfyFMm+YhidDkLF1vLUagM\n6BgD56KyKA==\n-----END CERTIFICATE-----\n",
);

const hash = async (s) =>
  Buffer.from(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s))).toString("hex");
const json = (body, status = 200) => Response.json(body, { status, headers: { "Cache-Control": "no-store" } });
const fail = (error, status) => json({ error }, status);
const products = [
  "macroscan_app_monthly",
  "macroscan_app_yearly",
  "macroscan_unlimited",
  "unlimited_yearly",
  "macroscan_plusplus_yearly",
  "macroscan_plusplus",
  "macroscan_plus",
];
async function applePayload(token, now) {
  if (!token || typeof token !== "string" || token.length > 18e3) return null;
  try {
    const { x5c, alg } = decodeProtectedHeader(token);
    if (alg !== "ES256" || x5c?.length !== 3) return null;
    const [leaf, ca, authority] = x5c.map((c) => new X509Certificate(Buffer.from(c, "base64")));
    if (
      !authority.raw.equals(root.raw) ||
      !ca.ca ||
      leaf.ca ||
      !ca.verify(root.publicKey) ||
      !leaf.verify(ca.publicKey)
    )
      return null;
    if ([leaf, ca, root].some((c) => Date.parse(c.validFrom) > now || Date.parse(c.validTo) < now)) return null;
    if (
      !leaf.raw.includes(Buffer.from("060a2a864886f76364060b01", "hex")) ||
      !ca.raw.includes(Buffer.from("060a2a864886f76364060201", "hex"))
    )
      return null;
    const verified = await compactVerify(token, leaf.publicKey, { algorithms: ["ES256"] });
    return JSON.parse(new TextDecoder().decode(verified.payload));
  } catch {
    return null;
  }
}
export async function entitlement(token, now) {
  try {
    const t = await applePayload(token, now);
    return bundles.has(t.bundleId) &&
      products.includes(t.productId) &&
      ["Sandbox", "Production"].includes(t.environment) &&
      !t.revocationDate &&
      !t.isUpgraded &&
      t.expiresDate > now &&
      t.purchaseDate <= now &&
      t.transactionId
      ? t.productId
      : null;
  } catch {
    return null;
  }
}

async function readJsonBody(request, maxBytes) {
  const length = Number(request.headers.get("content-length"));
  const isGzip = (request.headers.get("content-encoding") || "").toLowerCase().trim() === "gzip";
  if ((!length && !isGzip) || length > maxBytes) return { error: fail("size", 413) };
  try {
    if (isGzip && request.body) {
      const reader = request.body.pipeThrough(new DecompressionStream("gzip")).getReader();
      const chunks = [];
      let total = 0;
      for (;;) {
        const { done, value } = await reader.read();
        if (done) break;
        total += value.byteLength;
        if (total > maxBytes) return { error: fail("size", 413) };
        chunks.push(value);
      }
      const merged = new Uint8Array(total);
      let off = 0;
      for (const c of chunks) { merged.set(c, off); off += c.byteLength; }
      return { data: JSON.parse(new TextDecoder().decode(merged)) };
    }
    return { data: await request.json() };
  } catch {
    return { error: fail("invalid_json", 400) };
  }
}

async function handler(request, env, ctx) {
  const db = env.DB;
  const statement = (query, ...args) => db.prepare(query).bind(...args);
  const path = new URL(request.url).pathname;
  if (path === "/metrics") return ingestMetrics(request, env);
  if (request.method === "GET" && ["/privacy", "/support"].includes(path)) return page(path);
  if (path === "/health")
    return json({
      database: !!(await db.prepare("SELECT 1 FROM accounts, sessions, throttles, scan_profiles LIMIT 0").all())
        .success,
      configured: !!env.OPENAI_API_KEY,
    });
  if (request.method !== "POST" || !["/session", "/delete", "/usage", "/scan", "/edit-preview", "/edit-suggestions"].includes(path))
    return fail("not_found", 404);
  const maxBytes = path === "/scan" ? 365e4 : path === "/edit-preview" ? 252000 : path === "/edit-suggestions" ? 4096 : 2e4;
  const parsedBody = await readJsonBody(request, maxBytes);
  if (parsedBody.error) return parsedBody.error;
  const data = parsedBody.data;
  if (!data || typeof data !== "object") return fail("invalid_input", 400);
  const now = Date.now(),
    day = new Date(now).toISOString().slice(0, 10);
  const throttle = async (scope, limit2, period) => {
    const bucket = await hash([scope, Math.floor(now / period), request.headers.get("CF-Connecting-IP")].join("|"));
    const hit = await statement(
      "INSERT INTO throttles VALUES (?,1,?) ON CONFLICT(bucket) DO UPDATE SET n=n+1 WHERE n<? RETURNING n",
      bucket,
      now + period,
      limit2,
    ).first();
    return !!hit;
  };
  if (path === "/session") {
    if (!(await throttle("login", 20, 36e5))) return fail("busy", 429);
    let id;
    if (data.apple) {
      try {
        const { payload } = await jwtVerify(data.apple, keys, {
          issuer: "https://appleid.apple.com",
          audience: bundle,
          algorithms: ["RS256"],
          maxTokenAge: "10m",
        });
        if (!payload.sub || !payload.exp) throw new Error();
        id = await hash("apple:" + payload.sub);
      } catch {
        return fail("sign_in", 401);
      }
    } else {
      if (data.guest !== true) return fail("sign_in", 401);
      const identity = downloadIdentity(await applePayload(data.appTransaction, now), now);
      // Keep older clients and devices without a verified AppTransaction working.
      id = identity ? await hash(identity) : crypto.randomUUID();
    }
    const token = crypto.randomUUID() + crypto.randomUUID();
    await db.batch([
      statement("INSERT OR IGNORE INTO accounts(id,created) VALUES (?,?)", id, now),
      statement("INSERT INTO sessions VALUES (?,?,?)", await hash(token), id, now + 90 * dayMs),
    ]);
    ctx.waitUntil(
      db.batch([
        statement("DELETE FROM throttles WHERE expires<?", now),
        statement("DELETE FROM sessions WHERE expires<?", now),
        statement(
          "DELETE FROM accounts WHERE length(id)=36 AND created<? AND NOT EXISTS (SELECT 1 FROM sessions WHERE owner=accounts.id)",
          now - 90 * dayMs,
        ),
      ]),
    );
    // Older builds only accept a positive expiry. Send an already expired timestamp.
    return json({ token, introUntil: 1 });
  }
  const bearer = request.headers.get("Authorization") || "";
  if (!/^Bearer [0-9a-f-]{72}$/.test(bearer)) return fail("sign_in", 401);
  const account = await statement(
    // Snapshot the active schema and routes in the same read as the session.
    "SELECT a.*" +
      (["/scan", "/edit-suggestions"].includes(path) ? ",(SELECT profile FROM scan_profiles ORDER BY revision DESC LIMIT 1) AS profile" : "") +
      " FROM sessions s JOIN accounts a ON a.id=s.owner WHERE token=? AND expires>?",
    await hash(bearer.slice(7)),
    now,
  ).first();
  if (!account) return fail("sign_in", 401);
  // Optional editor-only assistance never reserves a scan or changes the journal.
  if (path === "/edit-preview") {
    if (!validPreview(data)) return fail("invalid_input", 400);
    if (!env.OPENAI_API_KEY || !(await throttle("edit-preview", 36, 6e4))) return json({calories:null});
    const calories = await previewEdit(data, env.OPENAI_API_KEY, fetch, request.signal).catch(() => null);
    return json({calories});
  }
  if (path === "/edit-suggestions") {
    if (!validEditSummary(data)) return fail("invalid_input", 400);
    if (!env.OPENAI_API_KEY || !(await throttle("edit-suggestions", 24, 6e4))) return json({ questions: [] });
    const route = activeProfile(account.profile).routes.fastText;
    const suggestions = await editSuggestions(data, env.OPENAI_API_KEY, route, fetch, request.signal).catch(() => []);
    const questions = suggestions.map(s => s.text);
    return json(data.mealCalories === undefined ? { questions } : { questions, suggestions });
  }
  // Old introductory buckets have a single aggregate and last scan time.
  // Carry it forward only when used today. Never reset an active counter twice.
  if (account.day === "intro" && account.started >= now - (now % dayMs) && path !== "/delete") {
    await statement("UPDATE accounts SET day=? WHERE id=? AND day='intro'", day, account.id).run();
    account.day = day;
  }
  if (path === "/usage") {
    const today = account.day === day;
    return json({
      day,
      introUntil: 1,
      scans: today ? account.scans : 0,
      accurate: today ? account.accurate : 0,
      search: today ? account.searches : 0,
    });
  }
  if (path === "/delete") {
    await statement("DELETE FROM accounts WHERE id=?", account.id).run();
    return json({ deleted: true });
  }
  // Never forward receipt data to a model or accept a client access flag.
  const {testFlightAppTransaction, transaction, ...input} = data;
  if (!validate(input)) return fail("invalid_input", 400);
  if (!env.OPENAI_API_KEY) return fail("unavailable", 503);
  if (!(await throttle("scans", 60, 6e4))) return fail("busy", 429);
  if (testFlightAppTransaction !== undefined) {
    const proof = await applePayload(testFlightAppTransaction, now);
    if (!isInternalDownload(proof, now, env.INTERNAL_BUILD)) return fail("testflight_unavailable", 403);
    return runScan(request, env, ctx, account, now, null, input, proof);
  }
  const product = await entitlement(transaction, now);
  return runScan(request, env, ctx, account, now, product, input);
}

async function executeScan(request, env, ctx, profile, data, refund = async () => {}) {
  const includeDepthDebug = Boolean(env.INTERNAL_BUILD) && request.headers.get("X-Scan-Debug") === "1";
  // A versioned, per-response calculation record for the requesting device.
  // Keep internal diagnostics gated, with no extra storage or model call.
  const receipt = request.headers.get("X-Scan-Receipt") === "1";
  const attempts = [];
  const startedAtMS = Date.now();
  const calculation = (trace, failed = false) => {
    const { primary, afterDatabase, solPreBlend, visualCheck, additionalPeers, afterPeers, neuralReconcile,
      afterPhysics, afterRecentMatch, portionView, partial, documentedMenu, measuredRegions,
      rulerOverlayUsed, relativeDepthUsed, usdaAudit, calls, geometry, databaseRows, barcodeLookup } = trace ?? {};
    const modelCalls = failed ? attempts.flatMap(t => t.calls) : calls ?? [];
    return { version: 2, startedAtMS, durationMS: Date.now() - startedAtMS,
      calls: modelCalls.map(call => ({ ...call, offsetMS: call.startedAtMS - startedAtMS })),
      geometry, databaseRows, barcodeLookup, primary, afterDatabase, solPreBlend, visualCheck, additionalPeers, afterPeers,
      neuralReconcile, afterPhysics, afterRecentMatch, portionView, partial, documentedMenu,
      measuredRegions, rulerOverlayUsed, relativeDepthUsed, usdaAudit };
  };
  // Keep only the same allowlist on failure. Provider errors may contain
  // request details and must never be serialized into an export.
  const failureReceipt = () => receipt ? calculation(attempts.at(-1), true) : undefined;
  const run = async (progress, signal) => {
    const result = await analyze(data, env.OPENAI_API_KEY, fetch, activeProfile(profile), env.IMAGES,
      progress, signal, includeDepthDebug || receipt, receipt ? trace => attempts.push(trace) : undefined);
    if (receipt) {
      result.scanReceipt = { ...calculation(result.depthDebug), reused: result.reused === true };
      if (!includeDepthDebug) delete result.depthDebug;
    }
    return refund.gifted && (result.food || result.reused === true) ? { ...result, tutorialGift: true } : result;
  };
  const titles = request.headers.get("X-Scan-Title") === "1";
  if ((titles || data.mode !== "fast") && request.headers.get("Accept") === "application/x-ndjson")
    return streamScan(run, refund, ctx, titles, request.headers.get("X-Scan-Labels") === "1", failureReceipt);
  let ok = false;
  try {
    const result = await run();
    ok = !!result.food || result.reused === true;
    return json(result);
  } catch (error) {
    const busy = String(error.message).startsWith("provider_429");
    return json({ error: busy ? "busy" : "analysis_failed", scanReceipt: failureReceipt() }, busy ? 429 : 502);
  } finally {
    if (!ok) await refund();
  }
}

// Only the authenticated request handler resolves the StoreKit product.
export async function runScan(request, env, ctx, account, now, product, data, verifiedDownload = null) {
  // A beta scan never touches the tester's real free counter or a subscription.
  const internal = isInternalDownload(verifiedDownload, now, env.INTERNAL_BUILD);
  const requestID = request.headers.get("X-Scan-Request");
  let recovery;
  if (!internal && (!product || product === "macroscan_plus") && /^[a-f0-9-]{36}$/i.test(requestID ?? "")) {
    // Never use a client request ID alone as a credit for a different meal.
    const key = await hash(JSON.stringify([account.id, requestID, data.mode, data.selection, data.image,
      data.description, data.barcode, data.hint, data.componentGrams, data.useSavedPortion]));
    recovery = { key, tutorial: request.headers.get("X-Scan-Tutorial") === "1" };
  }
  const refund = internal ? async () => {} :
    await reserve(env.DB, account, now, product, data.mode, data.selection, recovery);
  if (!refund) return fail("upgrade", 402);
  return executeScan(request, env, ctx, account.profile, data, refund);
}

// Internal-only handler exposed exclusively through a private Service Binding
// entrypoint (never mounted on default.fetch) for Cloudflare Access-gated evals.
export async function handleEvalRequest(request, env, ctx) {
  const path = new URL(request.url).pathname;
  if (request.method === "GET" && path === "/health")
    return json({
      database: !!(await env.DB.prepare("SELECT 1 FROM scan_profiles LIMIT 0").all()).success,
      configured: !!env.OPENAI_API_KEY,
      eval: true,
    });
  if (request.method === "GET" && path === "/models") {
    if (!env.OPENAI_API_KEY) return fail("unavailable", 503);
    const res = await fetch("https://api.openai.com/v1/models", {
      headers: { Authorization: "Bearer " + env.OPENAI_API_KEY },
    });
    if (!res.ok) return fail("provider_" + res.status, 502);
    const body = await res.json();
    const ids = (body.data || []).map((m) => m.id).filter((id) => /^(gpt-|o[1-9]|chatgpt)/i.test(id)).sort();
    return json({ count: ids.length, models: ids });
  }
  if (request.method !== "POST" || path !== "/scan") return fail("not_found", 404);
  const parsedEvalBody = await readJsonBody(request, 365e4);
  if (parsedEvalBody.error) return parsedEvalBody.error;
  const data = parsedEvalBody.data;
  if (!data || typeof data !== "object") return fail("invalid_input", 400);
  const { testFlightAppTransaction: _tf, transaction: _tx, ...input } = data;
  if (!validate(input)) return fail("invalid_input", 400);
  if (!env.OPENAI_API_KEY) return fail("unavailable", 503);
  const row = await env.DB.prepare("SELECT profile FROM scan_profiles ORDER BY revision DESC LIMIT 1").first();
  const evalAblation = request.headers.get("X-Eval-Ablation");
  if ((evalAblation === "bare_vlm" || evalAblation === "astra_only") && input.image) {
    // Strictly private Access-gated eval-only ablation: single-shot bare VLM (Sol or Astra alone, no USDA/LiDAR/MacroNet)
    const prof = activeProfile(row?.profile);
    const route = evalAblation === "astra_only"
      ? { model: "gpt-6.3-astra", effort: "low" }
      : (prof.routes.accurate || { model: "gpt-6.2-sol", effort: "medium" });
    const bareBody = {
      model: route.model,
      reasoning: { effort: route.effort || "medium" },
      store: false,
      input: [
        {
          role: "system",
          content: "Estimate the total nutrition of the pictured food as served. Exclude bones, pits, peels, and vessels. Estimate each visible food's cooked edible grams, then total calories, protein (g), carbohydrates (g), and fat (g). Return valid JSON only matching the schema.",
        },
        {
          role: "user",
          content: [
            { type: "input_text", text: "Estimate this meal's edible grams, calories, protein, carbs, and fat." },
            { type: "input_image", image_url: `data:image/jpeg;base64,${input.image}`, detail: "high" },
          ],
        },
      ],
      text: {
        format: {
          type: "json_schema",
          name: "bare_vlm_meal",
          strict: true,
          schema: {
            type: "object",
            additionalProperties: false,
            required: ["found", "name", "calories", "proteins", "carbohydrates", "fats", "ingredients"],
            properties: {
              found: { type: "boolean" },
              name: { type: "string" },
              calories: { type: "number" },
              proteins: { type: "number" },
              carbohydrates: { type: "number" },
              fats: { type: "number" },
              ingredients: {
                type: "array",
                items: {
                  type: "object",
                  additionalProperties: false,
                  required: ["name", "grams"],
                  properties: { name: { type: "string" }, grams: { type: "number" } },
                },
              },
            },
          },
        },
      },
    };
    try {
      const r = await fetch("https://api.openai.com/v1/responses", {
        method: "POST",
        headers: { Authorization: "Bearer " + env.OPENAI_API_KEY, "Content-Type": "application/json" },
        body: JSON.stringify(bareBody),
        signal: request.signal,
      });
      if (!r.ok) return fail(`openai_${r.status}`, 502);
      const j = await r.json();
      const txt = j.output_text || j.output?.find((o) => o.type === "message")?.content?.find((c) => c.type === "output_text")?.text || "";
      const p = JSON.parse(txt);
      const u = j.usage || {};
      return json({
        food: p.found ? {
          name: p.name,
          calories: { amount: Math.round(p.calories || 0) },
          proteins: { amount: +(Number(p.proteins || 0).toFixed(1)) },
          carbohydrates: { amount: +(Number(p.carbohydrates || 0).toFixed(1)) },
          fats: { amount: +(Number(p.fats || 0).toFixed(1)) },
          ingredients: (p.ingredients || []).map((i) => ({ name: i.name, grams: Math.round(i.grams || 0) })),
        } : null,
        depthDebug: {
          usage: [{
            model: route.model,
            inputTokens: u.input_tokens || 0,
            cachedTokens: u.input_tokens_details?.cached_tokens || 0,
            outputTokens: u.output_tokens || 0,
          }],
        },
      });
    } catch (error) {
      return fail(String(error.message || "bare_vlm_failed"), 502);
    }
  }
  const evalModel = request.headers.get("X-Eval-Model");
  const evalEffort = request.headers.get("X-Eval-Effort");
  const evalPeerEffort = request.headers.get("X-Eval-Peer-Effort");
  const allowedAblations = new Set(["no_peer", "no_ruler", "no_reconcile", "inject_astra_fail", "inject_usda_fail"]);
  if (evalAblation && allowedAblations.has(evalAblation)) {
    input._evalAblation = evalAblation;
  }
  if (evalModel || evalEffort || evalPeerEffort || input._evalAblation) {
    const prof = structuredClone(activeProfile(row?.profile));
    const key = input.mode === "fast" && !input.image && !input.barcode ? "fastText" : input.mode;
    if (evalModel && /^gpt-[a-z0-9.:-]{1,80}$|^o[1-9][a-z0-9.:-]{0,40}$/i.test(evalModel)) {
      prof.routes[key].model = evalModel;
      input._evalModel = evalModel;
    }
    if (evalEffort && ["none", "minimal", "low", "medium", "high", "xhigh"].includes(evalEffort)) {
      prof.routes[key].effort = evalEffort;
      input._evalEffort = evalEffort;
    }
    if (evalPeerEffort && ["none", "minimal", "low", "medium", "high"].includes(evalPeerEffort)) {
      input._evalPeerEffort = evalPeerEffort;
    }
    const includeDepthDebug = Boolean(env.INTERNAL_BUILD) && request.headers.get("X-Scan-Debug") === "1";
    try {
      const result = await analyze(input, env.OPENAI_API_KEY, fetch, prof, env.IMAGES, () => {}, request.signal, includeDepthDebug);
      return json(result);
    } catch (error) {
      return fail(String(error.message || "analysis_failed"), 502);
    }
  }
  return executeScan(request, env, ctx, row?.profile, input);
}
export default {
  async fetch(...args) {
    try {
      return await handler(...args);
    } catch {
      return fail("unavailable", 503);
    }
  },
};
