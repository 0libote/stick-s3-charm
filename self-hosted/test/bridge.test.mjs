import assert from "node:assert/strict";
import { createHash, createHmac, randomBytes, randomUUID } from "node:crypto";
import { readFile } from "node:fs/promises";
import { test } from "node:test";
import { Miniflare, Response, convertV4MiniflareOptions } from "miniflare";

test("private phone pairing, real OAuth library, queued retries, and signed synthetic delivery", async t => {
  const origin = "https://charm-test.workers.dev";
  const redirect = "https://chatgpt.com/connector_platform_oauth_redirect";
  const callback = "https://chatgpt.com/synthetic-callback";
  const ownerKey = randomBytes(32).toString("hex");
  const signingKey = randomBytes(32);
  const signed = [];
  let webhookAvailable = false;
  const mf = new Miniflare(convertV4MiniflareOptions({
    modules: true,
    scriptPath: ".wrangler/build/worker.js",
    compatibilityDate: "2026-12-10",
    compatibilityFlags: ["global_fetch_strictly_public"],
    kvNamespaces: ["OAUTH_KV"],
    d1Databases: ["DB"],
    bindings: { OWNER_KEY: ownerKey, BRIDGE_ORIGIN: origin },
    cf: false,
    outboundService: async request => {

      assert.equal(request.url, callback);
      const body = await request.text();
      const id = request.headers.get("webhook-id");
      const time = request.headers.get("webhook-timestamp");
      assert.equal(request.headers.get("webhook-signature"),
        "v1," + createHmac("sha256", signingKey).update(`${id}.${time}.${body}`).digest("base64"));
      const event = JSON.parse(body);
      if (event.type === "verification") return Response.json({ challenge: event.challenge });
      assert.equal(event.eventId, id);
      signed.push(event);
      return new Response(null, { status: webhookAvailable ? 204 : 503 });
    },
  }));

  t.after(() => mf.dispose());
  const db = await mf.getD1Database("DB");
  for (const name of ["0001_bridge", "0002_replies"]) {
    const migration = await readFile(new URL("../migrations/" + name + ".sql", import.meta.url), "utf8");
    await db.batch(migration.split(";").filter(sql => sql.trim()).map(sql => db.prepare(sql)));
  }
  const fetch = (path, init) => mf.dispatchFetch(origin + path, { ...init, redirect: "manual" });
  const post = (path, data, token) => fetch(path, {
    method: "POST",
    headers: { "Content-Type": "application/json", ...(token ? { Authorization: "Bearer " + token } : {}) },
    body: JSON.stringify(data),
  });
  const form = (path, data, headers = { Origin: origin }) => fetch(path, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded", ...headers },
    body: new URLSearchParams(data).toString(),
  });
  assert.equal((await post("/transcripts", {})).status, 401);
  assert.equal((await form("/owner", { ownerKey: "incorrect", action: "pair" })).status, 403);
  async function phone() {
    const response = await form("/owner", { ownerKey, action: "pair" });
    assert.equal(response.status, 200);
    const code = (await response.text()).match(/<pre>([a-f0-9]{64})<\/pre>/)[1];
    const attempts = await Promise.all([post("/device/pair", { code }), post("/device/pair", { code })]);
    assert.deepEqual(attempts.map(result => result.status).sort(), [200, 401]);
    return attempts.find(result => result.status === 200).json();
  }
  const a = await phone();
  assert.equal((await fetch("/device/version")).status, 405);
  assert.equal((await post("/device/version", {})).status, 401);
  const version = await post("/device/version", {}, a.token);
  assert.equal(version.status, 200);
  assert.deepEqual(await version.json(), { version: "1.2.0" });
  const b = await phone();
  const request = { requestId: randomUUID(), text: "Synthetic Charm test. ".repeat(4000).slice(0, 64000).trim() };
  const oversized = { requestId: randomUUID(), text: "é".repeat(32769) };
  assert.equal((await post("/transcripts", oversized, a.token)).status, 400);
  assert.equal((await post("/transcripts", { ...oversized, text: "a".repeat(131072) }, a.token)).status, 413);
  assert.equal((await post("/transcripts", { ...request, text: 42 }, a.token)).status, 400);
  const arrivals = await Promise.all([post("/transcripts", request, a.token), post("/transcripts", request, a.token)]);
  assert.deepEqual(arrivals.map(response => response.status), [202, 202]);
  assert.equal((await post("/transcripts", request, b.token)).status, 409);
  assert.equal((await post("/transcripts", { ...request, text: "changed" }, a.token)).status, 409);
  assert.equal((await post("/transcripts", { ...request, audio: "fixture" }, a.token)).status, 400);
  assert.equal((await db.prepare("SELECT count(*) AS total FROM requests").first()).total, 1);
  assert.equal((await post("/mcp", { method: "events/list" }, a.token)).status, 401);
  const protectedResource = await (await fetch("/.well-known/oauth-protected-resource/mcp")).json();
  assert.equal(protectedResource.resource, origin + "/mcp");
  const metadata = await (await fetch("/.well-known/oauth-authorization-server")).json();
  assert.equal(metadata.registration_endpoint, origin + "/register");
  assert.ok(metadata.code_challenge_methods_supported.includes("S256"));
  assert.equal((await post("/register", { client_name: "No", redirect_uris: ["https://example.invalid/"] })).status, 400);
  const registration = await post("/register", {
    client_name: "Synthetic ChatGPT",
    redirect_uris: [redirect],
    grant_types: ["authorization_code", "refresh_token"],
    response_types: ["code"],
    token_endpoint_auth_method: "none",
  });
  assert.equal(registration.status, 201);
  const { client_id } = await registration.json();
  const verifier = randomBytes(40).toString("base64url");
  const query = new URLSearchParams({
    client_id, redirect_uri: redirect, response_type: "code", scope: "charm.events",
    code_challenge: createHash("sha256").update(verifier).digest("base64url"),
    code_challenge_method: "S256", state: "synthetic", resource: origin + "/mcp",
  });
  const authorization = "/authorize?" + query.toString();
  const consent = await fetch(authorization);
  assert.equal(consent.status, 200);
  assert.equal(consent.headers.get("Referrer-Policy"), "strict-origin");
  assert.equal((await fetch("/owner")).headers.get("Referrer-Policy"), "strict-origin");
  assert.equal((await fetch("/")).headers.get("Referrer-Policy"), "no-referrer");
  for (const headers of [{}, { Origin: "null" }, { Origin: "https://example.invalid" }]) {
    for (const endpoint of [authorization, "/owner"]) {
      const rejected = await form(endpoint, { ownerKey, action: "list" }, headers);
      assert.equal(rejected.status, 403);
      assert.equal(await rejected.text(), "Origin or method not allowed.");
    }
  }
  assert.equal((await form(authorization, { ownerKey: "incorrect" })).status, 403);
  const approved = await form(authorization, { ownerKey });
  assert.equal(approved.status, 302);
  const location = new URL(approved.headers.get("Location"));
  assert.equal(location.origin + location.pathname, redirect);
  assert.equal(location.searchParams.get("iss"), origin);
  const code = location.searchParams.get("code");
  const exchange = await form("/token", {
    client_id, code, redirect_uri: redirect, grant_type: "authorization_code",
    code_verifier: verifier, resource: origin + "/mcp",
  });
  assert.equal(exchange.status, 200);
  const token = (await exchange.json()).access_token;
  const rpc = async (method, params = {}) => (await post("/mcp", { jsonrpc: "2.0", id: 1, method, params }, token)).json();
  assert.equal((await rpc("events/list")).result.events[0].name, "voice_request.created");
  const subscription = {
    name: "voice_request.created", arguments: {},
    delivery: { mode: "webhook", url: callback, secret: "whsec_" + signingKey.toString("base64") },
  };
  assert.equal((await rpc("events/subscribe", { ...subscription, ttlMs: "1000" })).error.code, -32602);
  assert.equal((await rpc("events/subscribe", { ...subscription, delivery: [] })).error.code, -32602);
  const smoke = { ownerKey, action: "smoke", phrase: "Synthetic typed test" };
  assert.equal((await form("/owner", smoke)).status, 409);
  assert.equal((await form("/owner", { ...smoke, ownerKey: "incorrect" })).status, 403);
  assert.ok((await rpc("events/subscribe", subscription)).result.id);
  const untilAttempts = async count => {
    for (let n = 0; n < 80; n++) {
      const row = await db.prepare("SELECT * FROM requests WHERE id=?").bind(request.requestId).first();
      if (row?.attempts === count && !row.lease) return row;
      await new Promise(resolve => setTimeout(resolve, 25));
    }
    assert.fail("Delivery attempt did not settle");
  };
  assert.equal((await post("/transcripts", request, a.token)).status, 202);
  assert.equal((await untilAttempts(1)).state, "queued");
  webhookAvailable = true;
  await db.prepare("UPDATE requests SET next_attempt=0 WHERE id=?").bind(request.requestId).run();
  await post("/transcripts", request, a.token);
  const delivered = await untilAttempts(2);
  assert.equal(delivered.state, "delivered");
  assert.equal(delivered.transcript, null);
  assert.ok((await rpc("tools/list")).result.tools.some(tool => tool.name === "charm_reply"));
  const result = token => post("/device/result", { requestId: request.requestId }, token);
  const reply = text => rpc("tools/call", { name: "charm_reply", arguments: { requestId: request.requestId, text } });
  assert.equal((await result()).status, 401);
  assert.equal((await result(b.token)).status, 404);
  assert.equal((await reply("x".repeat(73))).error.code, -32602);
  assert.equal((await reply("hello\nworld")).error.code, -32602);
  assert.equal((await reply("All done")).result.isError, false);
  assert.equal((await reply("All done")).result.isError, false);
  assert.equal((await reply("Replacement")).result.isError, true);
  assert.deepEqual(await (await result(a.token)).json(), { state: "delivered", reply: "All done" });
  assert.equal((await result(b.token)).status, 404);
  await db.prepare("UPDATE requests SET expires=0 WHERE id=?").bind(request.requestId).run();
  assert.equal((await result(a.token)).status, 404);
  assert.equal((await reply("All done")).result.isError, true);
  assert.equal(signed.length, 2);
  assert.equal(signed[0].eventId, signed[1].eventId);
  assert.equal(signed[1].data.text, request.text);
  assert.deepEqual(await (await post("/transcripts", request, a.token)).json(), { state: "delivered" });
  assert.equal(signed.length, 2);
  assert.equal((await form("/owner", smoke)).status, 200);
  assert.equal(signed.at(-1).data.text, smoke.phrase);
  const unsubscribe = { ...subscription, delivery: { mode: "webhook", url: callback } };
  assert.deepEqual((await rpc("events/unsubscribe", unsubscribe)).result, {});
  assert.match((await rpc("tools/call", { name: "charm_bridge_status" })).result.content[0].text, /No .* subscription/);
  assert.equal((await post("/device/revoke", {}, a.token)).status, 200);
  assert.equal((await post("/device/version", {}, a.token)).status, 401);
  assert.equal((await post("/transcripts", request, a.token)).status, 401);
});
