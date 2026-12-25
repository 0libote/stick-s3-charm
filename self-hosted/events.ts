import { boundedText, eventName, owner as soleOwner, seconds } from "./store";

const encoder = new TextEncoder();
const eventDefinition = {
  name: eventName,
  description: "A transcript from the owner's Stick S3 Charm. Use charm_reply with this requestId to return a short answer.",
  delivery: ["webhook"],
  inputSchema: { type: "object", additionalProperties: false },
  payloadSchema: {
    type: "object",
    properties: { requestId: { type: "string" }, text: { type: "string" } },
    required: ["requestId", "text"],
    additionalProperties: false,
  },
};

interface Subscription {
  id: string;
  callback_url: string;
  secret: string;
}

type WebhookPayload =
  | { type: "verification"; challenge: string }
  | { eventId: string; name: string; timestamp: string; data: { requestId: string; text: string }; cursor: null };

function isRecord(value: unknown): value is Record<string, unknown> {
  return !!value && typeof value === "object" && !Array.isArray(value);
}

function result(id: unknown, value: unknown) {
  return Response.json({ jsonrpc: "2.0", id, result: value });
}

function failure(id: unknown, code: number, message: string, data?: unknown) {
  return Response.json({ jsonrpc: "2.0", id, error: { code, message, data } });
}

function callbackURL(value: unknown) {
  if (typeof value !== "string" || value.length > 4096) throw new Error("Invalid callback URL");
  const url = new URL(value);
  const host = url.hostname;
  // Restrict this private bridge to OpenAI-operated callback domains.
  const openAIHost = host === "chatgpt.com" || host.endsWith(".chatgpt.com") ||
    host === "api.openai.com" || host.endsWith(".api.openai.com");
  if (url.protocol !== "https:" || url.port || url.username || url.password || url.hash || !openAIHost) {
    throw new Error("Callback origin is not on the OpenAI allowlist");
  }
  return url.href;
}

function signingBytes(secret: string) {
  if (typeof secret !== "string" || !secret.startsWith("whsec_")) throw new Error("Invalid secret");
  const bytes = Uint8Array.from(atob(secret.slice(6)), character => character.charCodeAt(0));
  if (bytes.length < 24 || bytes.length > 64) throw new Error("Invalid key length");
  return bytes;
}

async function sendWebhook(subscription: Subscription, id: string, payload: WebhookPayload) {
  const url = callbackURL(subscription.callback_url);
  const body = JSON.stringify(payload);
  const timestamp = String(Math.floor(Date.now() / 1000));
  const key = await crypto.subtle.importKey(
    "raw", signingBytes(subscription.secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"],
  );
  const mac = new Uint8Array(await crypto.subtle.sign("HMAC", key, encoder.encode(id + "." + timestamp + "." + body)));
  return fetch(url, {
    method: "POST",
    redirect: "manual",
    signal: AbortSignal.timeout(5000),
    headers: {
      "Content-Type": "application/json",
      "webhook-id": id,
      "webhook-timestamp": timestamp,
      "webhook-signature": "v1," + btoa(String.fromCharCode(...mac)),
      "X-MCP-Subscription-Id": subscription.id,
    },
    body,
  });
}

async function currentSubscription(db: D1Database, owner: string) {
  return db.prepare("SELECT id,callback_url,secret,expiry FROM subscription WHERE owner=? AND expiry>?")
    .bind(owner, seconds()).first<Subscription>();
}

async function changeSubscription(db: D1Database, owner: string, method: "events/subscribe" | "events/unsubscribe",
  params: Record<string, unknown>, id: unknown) {
  const stage = (value: string) => console.log("Charm subscription", { method, stage: value });
  stage("received");
  const reject = (value: string, code = -32602, data?: unknown) => {
    stage(value);
    return failure(id, code, value, data);
  };
  const delivery = params.delivery;
  const args = params.arguments ?? {};
  if (params.name !== eventName || typeof args !== "object" || Array.isArray(args) ||
      Object.keys(args).length || !isRecord(delivery) || delivery.mode !== "webhook") return reject("invalid_event_or_arguments");
  let url;
  try { url = callbackURL(delivery.url); }
  catch { return reject("callback_origin_rejected", -32015, { reason: "callback_not_allowed" }); }
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", encoder.encode(JSON.stringify([owner, eventName, url]))));
  const subID = "sub_" + Array.from(digest, byte => byte.toString(16).padStart(2, "0")).join("");
  if (method === "events/unsubscribe") {
    stage("deleting");
    await db.batch([
      db.prepare("DELETE FROM subscription WHERE owner=? AND id=?").bind(owner, subID),
      db.prepare("UPDATE requests SET state='failed',transcript=NULL,lease=NULL WHERE state='queued' AND subscription_id=?")
        .bind(subID),
    ]);
    stage("unsubscribe_completed");
    return result(id, {});
  }
  try {
    if (typeof delivery.secret !== "string") throw new Error("Missing secret");
    signingBytes(delivery.secret);
  }
  catch { return reject("invalid_signing_secret"); }
  if (params.ttlMs != null && (typeof params.ttlMs !== "number" || !Number.isSafeInteger(params.ttlMs) || params.ttlMs < 1000)) {
    return reject("invalid_lifetime");
  }
  stage("checking_existing_subscription");
  const previous = await currentSubscription(db, owner);
  if (previous && previous.id !== subID) return reject("unsubscribe_previous_dot_first");
  const expiry = seconds() + Math.floor(Math.min(params.ttlMs ?? 3600000, 86400000) / 1000);
  if (!previous || previous.secret !== delivery.secret) {
    stage("verifying_callback");
    try {
      const challenge = crypto.randomUUID();
      const response = await sendWebhook({ id: subID, callback_url: url, secret: delivery.secret },
        "verify_" + crypto.randomUUID(), { type: "verification", challenge });
      if (!response.ok) {
        await response.body?.cancel();
        throw new Error("verification_rejected");
      }
      const reply: unknown = JSON.parse(await boundedText(response, 4096));
      const answer = encoder.encode(isRecord(reply) && typeof reply.challenge === "string" ? reply.challenge : "");
      const expected = encoder.encode(challenge);
      let diff = answer.length ^ expected.length;
      for (let n = 0; n < expected.length; n++) diff |= expected[n] ^ (answer[n] ?? 0);
      if (diff) throw new Error("challenge_mismatch");
    } catch {
      return reject("callback_verification_failed", -32015, { reason: "challenge_failed" });
    }
    stage("callback_verified");
  }
  stage("saving");
  const write = await db.prepare(`INSERT INTO subscription VALUES (?,?,?,?,?)
    ON CONFLICT(owner) DO UPDATE SET id=excluded.id,callback_url=excluded.callback_url,
      secret=excluded.secret,expiry=excluded.expiry WHERE subscription.id=excluded.id OR subscription.expiry<=?`)
    .bind(owner, subID, url, delivery.secret, expiry, seconds()).run();
  if (!write.meta.changes) return reject("unsubscribe_previous_dot_first");
  stage("subscribe_completed");
  return result(id, { id: subID, refreshBefore: new Date(expiry * 1000).toISOString(), cursor: null, truncated: false });
}

export async function deliverQueued(db: D1Database, requestID?: string) {
  const subscription = await currentSubscription(db, soleOwner);
  if (!subscription) return;
  const now = seconds();
  const { results } = requestID
    ? { results: [{ id: requestID }] }
    : await db.prepare("SELECT id FROM requests WHERE state='queued' AND device_id!='owner-smoke' AND next_attempt<=? AND expires>? ORDER BY next_attempt LIMIT 4")
        .bind(now, now).all<{ id: string }>();
  for (const { id } of results) {
    const lease = crypto.randomUUID();
    const current = seconds();
    const row = await db.prepare(`UPDATE requests SET lease=?,next_attempt=?,attempts=attempts+1,subscription_id=?
      WHERE id=? AND state='queued' AND next_attempt<=? AND expires>? AND attempts<5
      AND (subscription_id IS NULL OR subscription_id=?)
      AND EXISTS (SELECT 1 FROM devices WHERE devices.id=requests.device_id)
      AND EXISTS (SELECT 1 FROM subscription WHERE owner=? AND id=? AND expiry>?)
      RETURNING *`).bind(lease, current + 30, subscription.id, id, current, current, subscription.id, soleOwner, subscription.id, current).first<{ created: number; transcript: string; attempts: number }>();
    if (!row) continue;
    let status = 503;
    try {
      const eventId = "evt_" + id;
      const response = await sendWebhook(subscription, eventId, {
        eventId, name: eventName, timestamp: new Date(row.created * 1000).toISOString(),
        data: { requestId: id, text: row.transcript }, cursor: null,
      });
      status = response.status;
      await response.body?.cancel();
    } catch { /* Retry with the same event ID on a transient transport failure. */ }
    const accepted = status >= 200 && status < 300;
    const retryable = status === 408 || status === 429 || status >= 500;
    const state = accepted ? "delivered" : retryable && row.attempts < 5 ? "queued" : "failed";
    await db.prepare(`UPDATE requests SET state=?,transcript=CASE WHEN ?='queued' THEN transcript ELSE NULL END,
      next_attempt=?,lease=NULL WHERE id=? AND lease=?`)
      .bind(state, state, seconds() + 30 * 2 ** row.attempts, id, lease).run();
    console.log("Charm event delivery", { stage: state });
  }
}
export async function handleMCP(request: Request, db: D1Database, owner: string) {
  let message: unknown;
  try { message = JSON.parse(await boundedText(request)); }
  catch { return failure(null, -32700, "Invalid JSON"); }
  const { id = null, method, params = {}, jsonrpc } = isRecord(message) ? message : {};
  if (jsonrpc !== "2.0" || typeof method !== "string" || !isRecord(params)) return failure(id, -32600, "Invalid request");
  switch (method) {
    case "server/discover":
      return result(id, { resultType: "complete", supportedVersions: ["2026-07-28"],
        capabilities: { tools: {}, events: {} } });
    case "initialize":
      return result(id, { protocolVersion: "2025-03-26", capabilities: { tools: {}, events: {} },
        serverInfo: { name: "charm-link-bridge", version: "0.1.0" } });
    case "notifications/initialized":
      return new Response(null, { status: 202 });
    case "ping":
      return result(id, {});
    case "tools/list":
      return result(id, { tools: [{
        name: "charm_reply",
        description: "Return one short, non-sensitive answer to a delivered Charm voice request. It may appear on a public display.",
        securitySchemes: [{ type: "oauth2", scopes: ["charm.events"] }],
        inputSchema: { type: "object", properties: { requestId: { type: "string" },
          text: { type: "string", minLength: 1, maxLength: 72, pattern: "^[ -~]+$" } },
          required: ["requestId", "text"], additionalProperties: false },
        annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: true, idempotentHint: true },
      }, { name: "charm_bridge_status", description: "Check whether a Dot has subscribed to Charm voice requests.",
        securitySchemes: [{ type: "oauth2", scopes: ["charm.events"] }],
        inputSchema: { type: "object", additionalProperties: false },
        annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false, idempotentHint: true } }] });
    case "tools/call":
      if (params.name === "charm_reply") {
        const args = params.arguments;
        if (!isRecord(args) || typeof args.requestId !== "string" || typeof args.text !== "string" ||
            !args.text.trim() || !/^[ -~]{1,72}$/.test(args.text) || Object.keys(args).length !== 2) {
          return failure(id, -32602, "Use 1 to 72 printable ASCII characters");
        }
        const text = args.text.trim();
        const saved = await db.prepare(`UPDATE requests SET reply=? WHERE id=? AND state='delivered'
          AND expires>? AND device_id!='owner-smoke' AND (reply IS NULL OR reply=?)
          AND EXISTS (SELECT 1 FROM devices WHERE devices.id=requests.device_id)
          AND subscription_id IN (SELECT id FROM subscription WHERE owner=? AND expiry>?)`)
          .bind(text, args.requestId.toLowerCase(), seconds(), text, owner, seconds()).run();
        return result(id, { isError: !saved.meta.changes, content: [{ type: "text",
          text: saved.meta.changes ? "Reply ready for the phone." : "Request unavailable or already answered." }] });
      }
      if (params.name !== "charm_bridge_status") return failure(id, -32602, "Unknown tool");
      return result(id, { content: [{ type: "text", text: await currentSubscription(db, owner)
        ? "A Charm voice subscription is active." : "No Charm voice subscription is active." }] });
    case "events/list":
      return result(id, { events: [eventDefinition] });
    case "events/subscribe":
    case "events/unsubscribe":
      return changeSubscription(db, owner, method, params, id);
    default:
      return failure(id, -32601, "Method not found");
  }
}
