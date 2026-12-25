import OAuthProvider, { AuthorizationError, type OAuthHelpers } from "@cloudflare/workers-oauth-provider";
import { deliverQueued, handleMCP } from "./events";
import { authenticateDevice, boundedText, createPairing, enqueue, isTranscript, json, owner, pair, revokeDevice,
  maxTranscriptBodyBytes, randomToken, sameSecret, seconds, sha256, sweep, tokenFormat } from "./store";

const scope = "charm.events";
const bridgeVersion = "1.2.0";

interface BridgeEnv extends Env {
  OWNER_KEY: string;
  // Injected by the OAuth provider before dispatching handlers.
  OAUTH_PROVIDER?: OAuthHelpers;
}

function allowedRedirect(raw: string | undefined) {
  if (!raw) return false;
  try {
    const url = new URL(raw);
    return url.origin === "https://chatgpt.com" && !url.search && !url.hash && !url.username &&
      !url.password && (url.pathname === "/connector_platform_oauth_redirect" ||
        /^\/connector\/oauth\/[A-Za-z0-9_-]+$/.test(url.pathname));
  } catch { return false; }
}

const escape = (value: string) => String(value).replace(/[&<>"']/g, char =>
  ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[char] ?? char);

function page(title: string, content: string, status = 200, referrerPolicy = "no-referrer") {
  return new Response(`<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>${title}</title>
<main><h1>${title}</h1>${content}</main></html>`, {
    status, headers: {
      "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store",
      "Referrer-Policy": referrerPolicy,
      "Content-Security-Policy": "default-src 'none'; form-action 'self' https://chatgpt.com; frame-ancestors 'none'; base-uri 'none'",
    },
  });
}

const password = '<label>Bridge owner key <input type="password" name="ownerKey" autocomplete="off" required></label>';
const defaultHandler = {
  async fetch(request: Request, env: BridgeEnv, ctx: ExecutionContext) {
    if (!env.OAUTH_PROVIDER) throw new Error("Missing OAuth provider");
    const url = new URL(request.url);
    const { pathname, origin } = url;
    if (pathname === "/") return page("Charm private bridge", '<p><a href="/owner">Pair or revoke a phone</a></p>');
    if (pathname === "/owner" || pathname === "/authorize") {
      if (!tokenFormat(env.OWNER_KEY)) return new Response("Set the bridge owner key first.", { status: 503 });
      const authorizing = pathname === "/authorize";
      let authorization;
      if (authorizing) {
        try {
          authorization = await env.OAUTH_PROVIDER.parseAuthRequest(new Request(url));
          if (authorization.responseType !== "code" || authorization.codeChallengeMethod !== "S256" ||
              !authorization.codeChallenge || !allowedRedirect(authorization.redirectUri) ||
              (authorization.resource ?? []).toString() !== origin + "/mcp" ||
              authorization.scope.some(value => value !== scope)) throw new Error("unsupported_authorization");
        } catch (error) {
          if (error instanceof AuthorizationError && error.redirectTo && allowedRedirect(error.redirectUri)) {
            return Response.redirect(error.redirectTo, 302);
          }
          return page("Unsupported OAuth request", "<p>Reconnect the custom plugin using OAuth discovery.</p>", 400);
        }
      }
      if (request.method === "GET") {
        // no-referrer makes browsers send Origin: null on native form POSTs.
        // strict-origin preserves the HTTPS origin without exposing the OAuth query.
        if (authorizing) {
          return page("Connect ChatGPT", `<p>Allow ChatGPT to manage the Dot event subscription for this bridge.</p>
            <form method="post" action="${escape(url.pathname + url.search)}">${password}<button>Approve ChatGPT</button></form>`, 200, "strict-origin");
        }
        return page("Manage Charm phones", `<form method="post" action="/owner">${password}
          <button name="action" value="pair">Create phone pairing code</button>
          <button name="action" value="list">List paired phones</button>
          <p><label>Device ID to revoke <input name="device"></label>
          <button name="action" value="revoke">Revoke phone</button></p>
          <p><label>Benign test phrase <input name="phrase" maxlength="120"></label>
          <button name="action" value="smoke">Send typed test to the subscribed Dot</button></p></form>`, 200, "strict-origin");
      }
      if (request.method !== "POST" || request.headers.get("Origin") !== origin) {
        return new Response("Origin or method not allowed.", { status: 403 });
      }
      const form = new URLSearchParams(await boundedText(request, 2048));
      if (!(await sameSecret(form.get("ownerKey"), env.OWNER_KEY))) {
        return page("Access denied", "<p>The bridge owner key did not match.</p>", 403);
      }
      if (authorization) {
        const { redirectTo } = await env.OAUTH_PROVIDER.completeAuthorization({
          request: authorization, userId: owner, metadata: {}, scope: [scope], props: { owner },
        });
        return Response.redirect(redirectTo, 302);
      }
      if (form.get("action") === "pair") {
        const code = await createPairing(env.DB);
        return page("Pair a phone", `<p>Enter this one-time code in Charm Link within ten minutes.</p><pre>${code}</pre>`);
      }
      if (form.get("action") === "list") {
        const { results } = await env.DB.prepare("SELECT id FROM devices WHERE id!='owner-smoke'").all<{ id: string }>();
        return page("Paired phones", results.length
          ? "<ul>" + results.map(({ id }) => `<li><code>${escape(id)}</code></li>`).join("") + "</ul>"
          : "<p>No phones have paired yet.</p>");
      }
      if (form.get("action") === "smoke") {
        const text = form.get("phrase")?.trim();
        if (!text || text.length > 120) return page("Enter a short test phrase", "<p>Use at most 120 characters.</p>", 400);
        const active = await env.DB.prepare("SELECT id FROM subscription WHERE owner=? AND expiry>?")
          .bind(owner, seconds()).first();
        if (!active) return page("No active Dot subscription", "<p>Complete the subscription in ChatGPT first.</p>", 409);
        const requestId = crypto.randomUUID();
        await env.DB.prepare("INSERT OR IGNORE INTO devices VALUES (?,?)").bind("owner-smoke", await sha256(randomToken())).run();
        const accepted = await enqueue(env.DB, { requestId, text }, "owner-smoke");
        if (accepted.status !== 202) return page("Test not queued", "<p>The bridge could not accept the test.</p>", 409);
        await deliverQueued(env.DB, requestId);
        const outcome = await env.DB.prepare("SELECT state FROM requests WHERE id=?").bind(requestId).first();
        if (outcome?.state === "delivered") {
          return page("ChatGPT accepted the test event", "<p>Check the subscribed Dot conversation for its acknowledgement.</p>");
        }
        // A deliberate smoke test gets one attempt, without later surprise delivery.
        await env.DB.prepare("UPDATE requests SET state='failed',transcript=NULL,lease=NULL WHERE id=? AND state='queued'")
          .bind(requestId).run();
        return page("The test callback did not succeed", "<p>Check the subscription and bridge stage logs.</p>", 502);
      }
      if (form.get("action") === "revoke") {
        await revokeDevice(env.DB, form.get("device")?.trim() ?? "");
        return page("Revocation complete", "<p>Any matching phone credential was revoked.</p>");
      }
      return new Response("Unknown action.", { status: 400 });
    }

    if (!["/device/pair", "/device/revoke", "/device/version", "/device/result", "/transcripts"].includes(pathname)) return json({ error: "not_found" }, 404);
    if (request.method !== "POST") return json({ error: "method_not_allowed" }, 405);
    if (pathname === "/device/pair") {
      const data: unknown = JSON.parse(await boundedText(request, 1024));
      const code = data && typeof data === "object" && "code" in data ? data.code : null;
      const credential = await pair(env.DB, code);
      return credential ? json(credential) : json({ error: "pairing_code_invalid" }, 401);
    }

    const device = await authenticateDevice(env.DB, request);
    if (!device) return json({ error: "device_unauthorized" }, 401);
    if (pathname === "/device/version") return json({ version: bridgeVersion });
    if (pathname === "/device/result") {
      const data: unknown = JSON.parse(await boundedText(request, 256));
      if (!data || typeof data !== "object" || !("requestId" in data) || typeof data.requestId !== "string") {
        return json({ error: "invalid_request" }, 400);
      }
      const row = await env.DB.prepare("SELECT state,reply FROM requests WHERE id=? AND device_id=? AND expires>?")
        .bind(data.requestId.toLowerCase(), device.id, seconds()).first();
      return row ? json(row) : json({ error: "unavailable" }, 404);
    }
    if (pathname === "/device/revoke") {
      await revokeDevice(env.DB, device.id);
      return json({ revoked: true });
    }
    if (request.headers.get("Content-Type")?.split(";")[0] !== "application/json") {
      return json({ error: "json_required" }, 415);
    }
    let body;
    try { body = await boundedText(request, maxTranscriptBodyBytes); }
    catch (error) {
      if (error instanceof Error && error.message === "body_too_large") return json({ error: "transcript_too_large" }, 413);
      throw error;
    }
    const input: unknown = JSON.parse(body);
    if (!isTranscript(input)) return json({ error: "invalid_transcript" }, 400);
    const response = await enqueue(env.DB, input, device.id);
    if (response.status === 202) ctx.waitUntil(deliverQueued(env.DB, input.requestId.toLowerCase()).catch(() => {
      console.error("Charm delivery", { stage: "worker_error" });
    }));
    return response;
  },
};

function oauth(origin: string) {
  return new OAuthProvider<BridgeEnv>({
    apiRoute: origin + "/mcp",
    resourceMetadata: { resource: origin + "/mcp", authorization_servers: [origin] },
    clientIdMetadataDocumentEnabled: false,
    apiHandler: { async fetch(request, env, ctx) {
      const { props } = ctx;
      if (!props || typeof props !== "object" || !("owner" in props) || props.owner !== owner ||
          !("auth" in ctx) || !ctx.auth || typeof ctx.auth !== "object" || !("scope" in ctx.auth) ||
          !Array.isArray(ctx.auth.scope) || !ctx.auth.scope.includes(scope)) return json({ error: "owner_required" }, 403);
      if (new URL(request.url).pathname !== "/mcp") return json({ error: "not_found" }, 404);
      if (request.method !== "POST") return json({ error: "method_not_allowed" }, 405);
      return handleMCP(request, env.DB, owner);
    } },
    defaultHandler,
    authorizeEndpoint: "/authorize",
    tokenEndpoint: "/token",
    clientRegistrationEndpoint: "/register",
    scopesSupported: [scope],
    requiredScopes: [scope],
    clientRegistrationCallback({ clientMetadata }) {
      const redirects = clientMetadata.redirect_uris;
      if (!Array.isArray(redirects) || !redirects.length || !redirects.every(allowedRedirect)) {
        return { code: "invalid_redirect_uri", description: "Expected a documented ChatGPT callback." };
      }
    },
  });
}

export default {
  async fetch(request, env, ctx) {
    const origin = new URL(request.url).origin;
    if (origin !== env.BRIDGE_ORIGIN) return json({ error: "wrong_bridge_origin" }, 421);
    try { return await oauth(origin).fetch(request, env, ctx); }
    catch (error) {
      if (error instanceof SyntaxError) return json({ error: "invalid_request" }, 400);
      console.error("Charm request", { stage: "worker_error" });
      return json({ error: "bridge_error" }, 500);
    }
  },
  async scheduled(_controller, env) {
    await sweep(env.DB);
    await deliverQueued(env.DB);
  },
} satisfies ExportedHandler<BridgeEnv>;
