const eventName = "voice_request.created";
const encoder = new TextEncoder();
const decoder = new TextDecoder();
const eventDefinition = {
    name: eventName,
    description: "A text transcript from the owner's Stick S3 Charm.",
    delivery: ["webhook"],
    inputSchema: { type: "object", additionalProperties: false },
    payloadSchema: {
        type: "object",
        properties: { requestId: { type: "string" }, text: { type: "string" } },
        required: ["requestId", "text"],
        additionalProperties: false,
    },
};
const page = `<!doctype html>
<html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Charm Link Bridge</title>
<style>
:root{color-scheme:dark;background:#101722;color:#edf5ff;font:1rem/1.5 system-ui,sans-serif}
main{max-width:34rem;margin:11vh auto;padding:0 1.25rem}h1{font-size:2rem;line-height:1.2}
input,button{font:inherit;border-radius:.5rem;padding:.65rem .8rem}input{width:100%;box-sizing:border-box;border:1px solid #6c7e8f;background:#192433;color:inherit}
button{margin-top:1rem;background:#a8dfff;color:#101722;border:0;font-weight:650;cursor:pointer}p{color:#becbd9}
</style>
<main><h1>Charm Link Bridge</h1>
<p>Subscribe your Dot to <code>voice_request.created</code> before sending a test.</p>
<form method="post" action="/test">
<label for="phrase">Test phrase</label>
<input id="phrase" name="phrase" maxlength="240" required value="This is a charm voice test.">
<button>Send to subscribed Dot</button>
</form></main></html>`;
function isRecord(value) {
    return !!value && typeof value === "object" && !Array.isArray(value);
}
function result(id, value) {
    return Response.json({ jsonrpc: "2.0", id, result: value });
}
function failure(id, code, message, data) {
    return Response.json({ jsonrpc: "2.0", id, error: { code, message, data } });
}
async function boundedText(request, limit = 16384) {
    const reader = request.body?.getReader();
    if (!reader)
        throw new Error("Missing request body");
    const parts = [];
    let size = 0;
    try {
        for (;;) {
            const { value, done } = await reader.read();
            if (done)
                break;
            size += value.byteLength;
            if (size > limit)
                throw new Error("Request too large");
            parts.push(value);
        }
        const bytes = new Uint8Array(size);
        let offset = 0;
        for (const part of parts) {
            bytes.set(part, offset);
            offset += part.byteLength;
        }
        return decoder.decode(bytes);
    }
    finally {
        await reader.cancel();
    }
}
function callbackURL(value) {
    if (typeof value !== "string" || value.length > 4096)
        throw new Error("Invalid callback URL");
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
function signingBytes(secret) {
    if (typeof secret !== "string" || !secret.startsWith("whsec_"))
        throw new Error("Invalid secret");
    const bytes = Uint8Array.from(atob(secret.slice(6)), character => character.charCodeAt(0));
    if (bytes.length < 24 || bytes.length > 64)
        throw new Error("Invalid key length");
    return bytes;
}
async function sendWebhook(subscription, id, payload) {
    const url = callbackURL(subscription.callback_url);
    const body = JSON.stringify(payload);
    const timestamp = String(Math.floor(Date.now() / 1000));
    const key = await crypto.subtle.importKey("raw", signingBytes(subscription.secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
    const mac = new Uint8Array(await crypto.subtle.sign("HMAC", key, encoder.encode(id + "." + timestamp + "." + body)));
    return fetch(url, {
        method: "POST",
        redirect: "error",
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
async function activeSubscriptions(db, owner) {
    const { results } = await db.prepare("SELECT id, callback_url, secret FROM subscriptions WHERE owner = ? AND expiry > ? LIMIT 6").bind(owner, new Date().toISOString()).all();
    return results;
}
async function changeSubscription(db, owner, method, params, id) {
    const stage = (outcome) => console.log("Charm subscription", { method, stage: outcome });
    stage("received");
    let url;
    const delivery = params.delivery;
    const args = params.arguments ?? {};
    if (params.name !== eventName || typeof args !== "object" || Array.isArray(args) ||
        Object.keys(args).length !== 0 || !isRecord(delivery) || delivery.mode !== "webhook") {
        stage("invalid_event_or_arguments");
        return failure(id, -32602, "Expected voice_request.created with webhook delivery");
    }
    try {
        url = callbackURL(delivery.url);
    }
    catch {
        stage("callback_origin_rejected");
        return failure(id, -32015, "Callback origin not allowed", { reason: "callback_not_allowed" });
    }
    const hash = new Uint8Array(await crypto.subtle.digest("SHA-256", encoder.encode(JSON.stringify([owner, eventName, url]))));
    const subID = "sub_" + Array.from(hash, byte => byte.toString(16).padStart(2, "0")).join("");
    if (method === "events/unsubscribe") {
        stage("deleting");
        await db.prepare("DELETE FROM subscriptions WHERE id = ? AND owner = ?").bind(subID, owner).run();
        stage("unsubscribe_completed");
        return result(id, {});
    }
    try {
        if (typeof delivery.secret !== "string")
            throw new Error("Missing secret");
        signingBytes(delivery.secret);
    }
    catch {
        stage("invalid_signing_secret");
        return failure(id, -32602, "Invalid signing secret");
    }
    if (params.ttlMs != null && (typeof params.ttlMs !== "number" || !Number.isSafeInteger(params.ttlMs) || params.ttlMs <= 0)) {
        stage("invalid_lifetime");
        return failure(id, -32602, "Invalid subscription lifetime");
    }
    const now = new Date().toISOString();
    const expiry = new Date(Date.now() + Math.min(params.ttlMs ?? 3600000, 86400000)).toISOString();
    stage("checking_existing_subscription");
    const previous = await db.prepare("SELECT secret, expiry FROM subscriptions WHERE id = ? AND owner = ?")
        .bind(subID, owner).first();
    if (previous?.secret !== delivery.secret || previous.expiry <= now) {
        if (!previous && (await activeSubscriptions(db, owner)).length >= 5) {
            stage("subscription_limit");
            return failure(id, -32602, "Unsubscribe an existing event before adding another");
        }
        stage("verifying_callback");
        try {
            const challenge = crypto.randomUUID();
            const response = await sendWebhook({ id: subID, callback_url: url, secret: delivery.secret }, "verify_" + crypto.randomUUID(), { type: "verification", challenge });
            if (!response.ok) {
                await response.body?.cancel();
                throw new Error("Callback verification rejected");
            }
            const reply = JSON.parse(await boundedText(response, 4096));
            const answer = encoder.encode(isRecord(reply) && typeof reply.challenge === "string" ? reply.challenge : "");
            const expected = encoder.encode(challenge);
            let difference = answer.length ^ expected.length;
            for (let i = 0; i < expected.length; i++)
                difference |= expected[i] ^ (answer[i] ?? 0);
            if (difference !== 0)
                throw new Error("Callback verification challenge did not match");
        }
        catch {
            stage("callback_verification_failed");
            return failure(id, -32015, "Could not verify callback", { reason: "challenge_failed" });
        }
        stage("callback_verified");
    }
    stage("saving");
    await db.prepare("INSERT INTO subscriptions VALUES (?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET secret = excluded.secret, expiry = excluded.expiry").bind(subID, owner, url, delivery.secret, expiry).run();
    stage("subscribe_completed");
    return result(id, { id: subID, refreshBefore: expiry, cursor: null, truncated: false });
}
async function handleMCP(request, db, owner) {
    let message;
    try {
        message = JSON.parse(await boundedText(request));
    }
    catch {
        return failure(null, -32700, "Invalid JSON");
    }
    const { id = null, method, params = {}, jsonrpc } = isRecord(message) ? message : {};
    if (jsonrpc !== "2.0" || typeof method !== "string" || !isRecord(params))
        return failure(id, -32600, "Invalid request");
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
            return result(id, { tools: [{ name: "charm_bridge_status", description: "Check whether a Dot has subscribed to Charm voice requests.",
                        inputSchema: { type: "object", additionalProperties: false },
                        annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false, idempotentHint: true } }] });
        case "tools/call":
            if (params.name !== "charm_bridge_status")
                return failure(id, -32602, "Unknown tool");
            return result(id, { content: [{ type: "text", text: (await activeSubscriptions(db, owner)).length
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
async function publishTest(request, db, owner, origin) {
    if (request.headers.get("Origin") !== origin)
        return new Response("Open the private bridge page to send a test.", { status: 403 });
    let text;
    try {
        text = new URLSearchParams(await boundedText(request, 2048)).get("phrase")?.trim();
    }
    catch {
        return new Response("Invalid test phrase", { status: 400 });
    }
    if (!text || text.length > 240)
        return new Response("Enter a test phrase of up to 240 characters.", { status: 400 });
    const subscriptions = await activeSubscriptions(db, owner);
    if (!subscriptions.length)
        return new Response("No Dot subscription yet. Subscribe to voice_request.created first.", { status: 409 });
    const requestId = crypto.randomUUID();
    const eventId = "evt_" + requestId;
    const event = { eventId, name: eventName, timestamp: new Date().toISOString(), data: { requestId, text }, cursor: null };
    const deliveries = await Promise.allSettled(subscriptions.map(async (subscription) => {
        const response = await sendWebhook(subscription, eventId, event);
        await response.body?.cancel();
        return response.ok;
    }));
    const accepted = deliveries.filter(delivery => delivery.status === "fulfilled" && delivery.value).length;
    console.log("Charm test callback result", { accepted, subscriptions: subscriptions.length });
    return new Response(accepted === subscriptions.length
        ? "ChatGPT accepted the test event. Check your subscribed Dot conversation for the result."
        : "Some or all callbacks rejected the test. Check the Dot subscription before retrying.", { status: accepted === subscriptions.length ? 200 : 502, headers: { "Content-Type": "text/plain; charset=utf-8" } });
}
export default {
    async fetch(request, env) {
        const url = new URL(request.url);
        const owner = request.headers.get("oai-authenticated-user-id");
        if (!owner)
            return new Response("Sign in with the owner's ChatGPT account.", { status: 401 });
        if (url.pathname === "/" && request.method === "GET") {
            return new Response(page, { headers: { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" } });
        }
        try {
            if (request.method === "POST" && url.pathname === "/mcp")
                return await handleMCP(request, env.DB, owner);
            if (request.method === "POST" && url.pathname === "/test")
                return await publishTest(request, env.DB, owner, url.origin);
        }
        catch (error) {
            console.error("Charm bridge operation failed", { route: url.pathname, name: error instanceof Error ? error.name : "Unknown" });
            return new Response("Bridge operation failed.", { status: 500 });
        }
        return new Response("Not found", { status: 404 });
    },
};
