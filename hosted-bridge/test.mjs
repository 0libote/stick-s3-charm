import assert from "node:assert/strict";
import { test } from "node:test";
import worker from "./dist/server/index.js";

test("hosted Worker requires a Sites identity and validates event requests", async () => {
  const url = "https://bridge.example/mcp";
  assert.equal((await worker.fetch(new Request(url), {})).status, 401);
  const rpc = async (method, params) => {
    const response = await worker.fetch(new Request(url, {
      method: "POST",
      headers: { "oai-authenticated-user-id": "test-owner" },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
    }), {});
    return response.json();
  };
  const { result } = await rpc("events/list");
  assert.equal(result.events[0].name, "voice_request.created");
  assert.equal((await rpc("events/subscribe", [])).error.code, -32600);
  assert.equal((await rpc("events/subscribe", { name: result.events[0].name, delivery: null })).error.code, -32602);
});
