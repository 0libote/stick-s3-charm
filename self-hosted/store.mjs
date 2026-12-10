export const owner = "charm-owner";
export const eventName = "voice_request.created";
export const maxTranscriptBytes = 64 * 1024;
export const maxTranscriptBodyBytes = 128 * 1024;
const encoder = new TextEncoder();
export const seconds = () => Math.floor(Date.now() / 1000);
export const json = (value, status = 200) => Response.json(value, {
  status, headers: { "Cache-Control": "no-store" },
});

export async function sha256(value) {
  const bytes = new Uint8Array(await crypto.subtle.digest("SHA-256", encoder.encode(value)));
  return Array.from(bytes, byte => byte.toString(16).padStart(2, "0")).join("");
}

export function randomToken() {
  return Array.from(crypto.getRandomValues(new Uint8Array(32)), byte => byte.toString(16).padStart(2, "0")).join("");
}

export function tokenFormat(value) {
  return typeof value === "string" && /^[a-f0-9]{64}$/.test(value);
}

export async function sameSecret(a, b) {
  if (!tokenFormat(a) || !tokenFormat(b)) return false;
  const left = await sha256(a);
  const right = await sha256(b);
  let diff = 0;
  for (let n = 0; n < left.length; n++) diff |= left.charCodeAt(n) ^ right.charCodeAt(n);
  return diff === 0;
}

export async function boundedText(message, limit = 16384) {
  const reader = message.body?.getReader();
  if (!reader) throw new Error("missing_body");
  const decoder = new TextDecoder();
  let size = 0;
  let text = "";
  try {
    for (;;) {
      const { value, done } = await reader.read();
      if (done) return text + decoder.decode();
      size += value.byteLength;
      if (size > limit) throw new Error("body_too_large");
      text += decoder.decode(value, { stream: true });
    }
  } finally {
    await reader.cancel();
  }
}

export async function createPairing(db) {
  const code = randomToken();
  await db.prepare("INSERT INTO pairing_codes VALUES (?, ?)").bind(await sha256(code), seconds() + 600).run();
  return code;
}

export async function pair(db, code) {
  if (!tokenFormat(code)) return null;
  const hash = await sha256(code);
  const token = randomToken();
  const id = crypto.randomUUID();
  const [result] = await db.batch([
    db.prepare("INSERT INTO devices SELECT ?, ? FROM pairing_codes WHERE hash=? AND expires>?")
      .bind(id, await sha256(token), hash, seconds()),
    db.prepare("DELETE FROM pairing_codes WHERE hash=?").bind(hash),
  ]);
  return result.meta.changes === 1 ? { id, token } : null;
}

export async function authenticateDevice(db, request) {
  const token = request.headers.get("Authorization")?.match(/^Bearer ([a-f0-9]{64})$/)?.[1];
  return token ? db.prepare("SELECT id FROM devices WHERE token_hash=?").bind(await sha256(token)).first() : null;
}

export async function revokeDevice(db, id) {
  await db.batch([
    db.prepare("DELETE FROM devices WHERE id=?").bind(id),
    db.prepare("UPDATE requests SET state='failed', transcript=NULL, lease=NULL WHERE device_id=? AND state='queued'").bind(id),
  ]);
}

export async function enqueue(db, input, deviceID) {
  const { requestId, text } = input ?? {};
  if (typeof requestId !== "string" ||
      !/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(requestId) ||
      typeof text !== "string" || !text.trim() || encoder.encode(text).byteLength > maxTranscriptBytes ||
      Object.keys(input).some(key => key !== "requestId" && key !== "text")) return json({ error: "invalid_transcript" }, 400);
  const id = requestId.toLowerCase();
  const normalized = text.trim();
  const hash = await sha256(normalized);
  const now = seconds();
  await db.prepare(`INSERT INTO requests (id,device_id,body_hash,transcript,created,expires,next_attempt,state)
    SELECT ?,?,?,?,?,?,?,'queued' FROM devices WHERE id=? ON CONFLICT(id) DO NOTHING`)
    .bind(id, deviceID, hash, normalized, now, now + 3600, now, deviceID).run();
  const row = await db.prepare("SELECT device_id,body_hash,state FROM requests WHERE id=?").bind(id).first();
  if (!row || row.device_id !== deviceID || row.body_hash !== hash) return json({ error: "request_unavailable" }, 409);
  return json({ state: row.state }, row.state === "queued" ? 202 : 200);
}

export async function sweep(db) {
  const now = seconds();
  await db.batch([
    db.prepare("DELETE FROM pairing_codes WHERE expires<=?").bind(now),
    db.prepare("DELETE FROM subscription WHERE expiry<=?").bind(now),
    db.prepare("UPDATE requests SET state='failed',transcript=NULL,lease=NULL WHERE state='queued' AND expires<=?").bind(now),
    db.prepare("DELETE FROM requests WHERE created<=?").bind(now - 172800),
  ]);
}
