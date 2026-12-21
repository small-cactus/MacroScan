import { createRemoteJWKSet, jwtVerify } from "jose";

const jwksCache = new Map();
const fail = (error, status) =>
  Response.json({ error }, { status, headers: { "Cache-Control": "no-store" } });

function getJWKS(teamDomain) {
  let jwks = jwksCache.get(teamDomain);
  if (!jwks) {
    jwks = createRemoteJWKSet(new URL(`${teamDomain}/cdn-cgi/access/certs`));
    jwksCache.set(teamDomain, jwks);
  }
  return jwks;
}

export async function verifyAccess(request, env, ctx, keyResolver = getJWKS) {
  const aud = typeof env?.ACCESS_EVAL_AUD === "string" ? env.ACCESS_EVAL_AUD.trim() : "";
  const rawDomain = typeof env?.ACCESS_TEAM_DOMAIN === "string" ? env.ACCESS_TEAM_DOMAIN.trim() : "";
  const teamDomain = rawDomain.replace(/\/+$/, "");
  if (!aud || !teamDomain) return { ok: false, error: "access_unconfigured" };

  if (ctx?.access?.aud && ctx.access.aud !== aud) {
    return { ok: false, error: "access_audience_mismatch" };
  }

  const token = request.headers.get("cf-access-jwt-assertion");
  if (!token) return { ok: false, error: "access_required" };

  try {
    const jwks = keyResolver(teamDomain);
    const { payload } = await jwtVerify(token, jwks, {
      issuer: teamDomain,
      audience: aud,
    });
    return { ok: true, payload };
  } catch {
    return { ok: false, error: "access_invalid" };
  }
}

export async function handleRequest(request, env, ctx, keyResolver = getJWKS) {
  const auth = await verifyAccess(request, env, ctx, keyResolver);
  if (!auth.ok) return fail(auth.error, 403);
  if (!env?.SCAN_SERVICE?.fetch) return fail("unavailable", 503);
  return env.SCAN_SERVICE.fetch(request);
}

export default {
  async fetch(request, env, ctx) {
    try {
      return await handleRequest(request, env, ctx);
    } catch {
      return fail("unavailable", 503);
    }
  },
};
