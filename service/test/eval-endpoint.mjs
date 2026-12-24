import { test } from "node:test";
import assert from "node:assert/strict";
import { generateKeyPair, SignJWT } from "jose";
import { handleEvalRequest } from "../worker.mjs";
import { handleRequest, verifyAccess } from "../eval-worker.mjs";

const teamDomain = "https://example-team.cloudflareaccess.com";
const aud = "test-eval-audience-tag";

function makeDB(profile = null) {
  return {
    prepare(sql) {
      return {
        all: async () => ({ success: true, results: [] }),
        first: async () => (sql.includes("scan_profiles") ? (profile ? { profile } : null) : null),
      };
    },
  };
}

test("eval-worker fails closed without valid Cloudflare Access JWT", async () => {
  const { publicKey, privateKey } = await generateKeyPair("RS256");
  const { privateKey: wrongKey } = await generateKeyPair("RS256");
  const keyResolver = () => publicKey;

  const sign = (claims, key = privateKey) =>
    new SignJWT(claims)
      .setProtectedHeader({ alg: "RS256" })
      .setIssuedAt()
      .setExpirationTime("5m")
      .sign(key);

  const env = {
    ACCESS_EVAL_AUD: aud,
    ACCESS_TEAM_DOMAIN: teamDomain,
    SCAN_SERVICE: {
      fetch: async (req) => Response.json({ forwarded: new URL(req.url).pathname }),
    },
  };

  // Missing config fails closed
  const noConfig = await handleRequest(new Request("https://eval.example/health"), {}, {}, keyResolver);
  assert.equal(noConfig.status, 403);
  assert.deepEqual(await noConfig.json(), { error: "access_unconfigured" });

  // Missing JWT header fails closed
  const noJwt = await handleRequest(new Request("https://eval.example/health"), env, {}, keyResolver);
  assert.equal(noJwt.status, 403);
  assert.deepEqual(await noJwt.json(), { error: "access_required" });

  // Wrong signing key fails closed
  const badSig = await sign({ iss: teamDomain, aud: [aud], sub: "svc" }, wrongKey);
  const badSigRes = await handleRequest(
    new Request("https://eval.example/health", { headers: { "Cf-Access-Jwt-Assertion": badSig } }),
    env,
    {},
    keyResolver,
  );
  assert.equal(badSigRes.status, 403);
  assert.deepEqual(await badSigRes.json(), { error: "access_invalid" });

  // Wrong audience fails closed
  const badAud = await sign({ iss: teamDomain, aud: ["other-aud"], sub: "svc" });
  const badAudRes = await handleRequest(
    new Request("https://eval.example/health", { headers: { "Cf-Access-Jwt-Assertion": badAud } }),
    env,
    {},
    keyResolver,
  );
  assert.equal(badAudRes.status, 403);

  // Mismatched ctx.access.aud fails closed even with valid JWT
  const validJwt = await sign({ iss: teamDomain, aud: [aud], common_name: "svc.access" });
  const ctxMismatch = await verifyAccess(
    new Request("https://eval.example/health", { headers: { "Cf-Access-Jwt-Assertion": validJwt } }),
    env,
    { access: { aud: "wrong-aud" } },
    keyResolver,
  );
  assert.equal(ctxMismatch.ok, false);
  assert.equal(ctxMismatch.error, "access_audience_mismatch");

  // Valid Cloudflare Access JWT forwards to SCAN_SERVICE
  const okRes = await handleRequest(
    new Request("https://eval.example/scan", {
      method: "POST",
      headers: { "Cf-Access-Jwt-Assertion": validJwt },
    }),
    env,
    { access: { aud } },
    keyResolver,
  );
  assert.equal(okRes.status, 200);
  assert.deepEqual(await okRes.json(), { forwarded: "/scan" });
});

test("handleEvalRequest serves /health and /scan via the same analysis pipeline without quota checks", async () => {
  const env = {
    OPENAI_API_KEY: "offline-only",
    INTERNAL_BUILD: "29,30",
    DB: makeDB(),
  };

  const health = await handleEvalRequest(new Request("https://eval.example/health"), env, {});
  assert.equal(health.status, 200);
  assert.deepEqual(await health.json(), { database: true, configured: true, eval: true });

  const notFound = await handleEvalRequest(new Request("https://eval.example/usage", { method: "POST" }), env, {});
  assert.equal(notFound.status, 404);

  const body = JSON.stringify({ mode: "fast", description: "45 g egg whole hard boiled" });
  const scan = await handleEvalRequest(
    new Request("https://eval.example/scan", {
      method: "POST",
      headers: { "Content-Type": "application/json", "Content-Length": String(body.length) },
      body,
    }),
    env,
    {},
  );
  assert.equal(scan.status, 200);
  const result = await scan.json();
  assert.equal(result.food.name, "Hard-boiled egg");
  assert.ok(result.food.calories.amount > 60 && result.food.calories.amount < 80);

  const badInput = await handleEvalRequest(
    new Request("https://eval.example/scan", {
      method: "POST",
      headers: { "Content-Type": "application/json", "Content-Length": "2" },
      body: "{}",
    }),
    env,
    {},
  );
  assert.equal(badInput.status, 400);

  // Bare-VLM eval-only ablation ignores text-only requests and falls through cleanly to normal analysis
  const bareBody = JSON.stringify({ mode: "fast", description: "45 g egg whole hard boiled" });
  const bareNoImg = await handleEvalRequest(
    new Request("https://eval.example/scan", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "Content-Length": String(bareBody.length),
        "X-Eval-Ablation": "bare_vlm",
      },
      body: bareBody,
    }),
    env,
    {},
  );
  assert.equal(bareNoImg.status, 200);

  // Content-Encoding: gzip POST payloads decompress transparently with identical results
  const { gzipSync } = await import("node:zlib");
  const gz = gzipSync(Buffer.from(body));
  const gzScan = await handleEvalRequest(
    new Request("https://eval.example/scan", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "Content-Encoding": "gzip",
        "Content-Length": String(gz.byteLength),
      },
      body: gz,
    }),
    env,
    {},
  );
  assert.equal(gzScan.status, 200);
  const gzRes = await gzScan.json();
  assert.equal(gzRes.food.name, "Hard-boiled egg");
  assert.equal(gzRes.food.calories.amount, result.food.calories.amount);
});
