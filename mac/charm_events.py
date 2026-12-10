#!/usr/bin/env python3
"""Local, single-owner MCP Events prototype for Stick S3 transcripts."""

import argparse
import base64
from datetime import UTC, datetime, timedelta
import hashlib
import hmac
import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import ipaddress
import json
import os
from pathlib import Path
import socket
import sqlite3
import ssl
import time
from urllib.parse import urlsplit
from uuid import UUID, uuid4


EVENT = "voice_request.created"
MCP_VERSION = "2026-07-28"
EVENT_DEFINITION = {
    "name": EVENT,
    "description": "A new transcript from the owner's Stick S3 push-to-talk button.",
    "delivery": ["webhook"],
    "inputSchema": {"type": "object", "additionalProperties": False},
    "payloadSchema": {
        "type": "object",
        "properties": {"requestId": {"type": "string"}, "text": {"type": "string"}},
        "required": ["requestId", "text"],
        "additionalProperties": False,
    },
}


def signed_request(url, subscription_id, key, webhook_id, payload):
    target = urlsplit(url)
    if (target.scheme != "https" or not target.hostname or target.port not in (None, 443)
            or target.username is not None or target.fragment):
        raise ValueError("Expected a public HTTPS callback on port 443")
    addresses = socket.getaddrinfo(target.hostname, 443, type=socket.SOCK_STREAM)
    ips = [ipaddress.ip_address(address[4][0]) for address in addresses]
    if not ips or any(not ip.is_global or ip.is_multicast for ip in ips):
        raise ValueError("Callback must resolve only to public addresses")

    body = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode()
    timestamp = str(int(time.time()))
    signature = base64.b64encode(
        hmac.digest(key, f"{webhook_id}.{timestamp}.".encode() + body, "sha256")
    ).decode()
    context = ssl.create_default_context()
    connection = http.client.HTTPSConnection(target.hostname, timeout=5, context=context)

    # Pin the vetted address while retaining the original hostname for TLS and Host.
    connection._create_connection = lambda _address, *args, **kwargs: socket.create_connection(
        (str(ips[0]), 443), *args, **kwargs
    )
    try:
        path = target.path or "/"
        if target.query:
            path += "?" + target.query
        connection.request("POST", path, body, {
            "Content-Type": "application/json",
            "webhook-id": webhook_id,
            "webhook-timestamp": timestamp,
            "webhook-signature": "v1," + signature,
            "X-MCP-Subscription-Id": subscription_id,
        })
        response = connection.getresponse()
        return response.status, response.read(4096)
    finally:
        connection.close()


class CallbackError(Exception):
    pass


class Bridge:
    def __init__(self, database, mcp_token, ingest_token):
        self.database = database
        self.mcp_token = mcp_token
        self.ingest_token = ingest_token
        with self.connect() as db:
            db.execute("""
                CREATE TABLE IF NOT EXISTS subscriptions (
                    id TEXT PRIMARY KEY, url TEXT NOT NULL, key BLOB NOT NULL,
                    expires TEXT NOT NULL
                )
            """)

    def connect(self):
        return sqlite3.connect(self.database)

    def rpc(self, method, params):
        if method == "server/discover":
            return {"resultType": "complete", "supportedVersions": [MCP_VERSION],
                    "capabilities": {"tools": {}, "events": {}}}
        if method == "initialize":
            return {"protocolVersion": "2025-03-26", "capabilities": {"tools": {}, "events": {}},
                    "serverInfo": {"name": "Stick S3 Charm", "version": "0.1.0"}}
        if method == "tools/list":
            return {"tools": []}
        if method == "ping":
            return {}
        if method == "events/list":
            return {"events": [EVENT_DEFINITION]}
        if method in ("events/subscribe", "events/unsubscribe"):
            return self.change_subscription(method, params)
        raise KeyError(method)

    def change_subscription(self, method, params):
        if params.get("name") != EVENT or params.get("arguments", {}) != {}:
            raise ValueError("Unknown event or unsupported arguments")
        delivery = params.get("delivery")
        if not isinstance(delivery, dict) or delivery.get("mode") != "webhook":
            raise ValueError("Webhook delivery is required")
        url = delivery.get("url")
        if not isinstance(url, str) or not url or len(url) > 4096:
            raise ValueError("Invalid callback URL")
        sub_id = "sub_" + hashlib.sha256(f"{EVENT}\n{url}".encode()).hexdigest()
        with self.connect() as db:
            if method == "events/unsubscribe":
                db.execute("DELETE FROM subscriptions WHERE id = ?", (sub_id,))
                return {}
            previous = db.execute(
                "SELECT key, expires FROM subscriptions WHERE id = ?", (sub_id,)
            ).fetchone()

        secret = delivery.get("secret")
        if not isinstance(secret, str) or not secret.startswith("whsec_"):
            raise ValueError("Invalid webhook signing secret")
        key = base64.b64decode(secret.removeprefix("whsec_"), validate=True)
        if not 24 <= len(key) <= 64:
            raise ValueError("Invalid webhook signing key length")
        ttl = params.get("ttlMs")
        if ttl is not None and (type(ttl) is not int or ttl <= 0):
            raise ValueError("Invalid subscription lifetime")
        now = datetime.now(UTC)
        lifetime = timedelta(milliseconds=min(ttl, 3600000) if ttl is not None else 3600000)
        expires = (now + lifetime).isoformat()

        if previous is None or previous[1] <= now.isoformat() or not hmac.compare_digest(previous[0], key):
            challenge = uuid4().hex
            try:
                status, body = signed_request(url, sub_id, key, "verify_" + uuid4().hex,
                                              {"type": "verification", "challenge": challenge})
                answer = json.loads(body)
                if (not 200 <= status < 300 or not isinstance(answer, dict)
                        or not isinstance(answer.get("challenge"), str)
                        or not hmac.compare_digest(answer["challenge"].encode(), challenge.encode())):
                    raise ValueError("Invalid callback challenge response")
            except (OSError, ValueError, http.client.HTTPException) as error:
                raise CallbackError("Callback verification failed") from error

        with self.connect() as db:
            db.execute(
                "INSERT OR REPLACE INTO subscriptions VALUES (?, ?, ?, ?)",
                (sub_id, url, key, expires),
            )
        return {"id": sub_id, "refreshBefore": expires, "cursor": None, "truncated": False}

    def publish(self, payload):
        request_id = str(UUID(payload.get("requestId", "")))
        text = payload.get("text")
        if not isinstance(text, str) or not text.strip() or len(text) > 4000:
            raise ValueError("Transcript must contain 1–4000 characters")
        now = datetime.now(UTC).isoformat()
        with self.connect() as db:
            subscriptions = db.execute(
                "SELECT id, url, key FROM subscriptions WHERE expires > ?", (now,)
            ).fetchall()
        if not subscriptions:
            return 409, {"error": "No active Dot subscription"}
        event_id = "evt_" + request_id
        event = {
            "eventId": event_id, "name": EVENT, "timestamp": now, "cursor": None,
            "data": {"requestId": request_id, "text": text.strip()},
        }
        accepted = 0
        for sub_id, url, key in subscriptions:
            for attempt in range(2):
                try:
                    status, _ = signed_request(url, sub_id, key, event_id, event)
                except (OSError, ValueError, http.client.HTTPException):
                    status = 502
                if 200 <= status < 300:
                    accepted += 1
                    break
                if status != 429 and status < 500:
                    break
                if attempt == 0:
                    time.sleep(0.5)
        success = accepted == len(subscriptions)
        return (200 if success else 502), {"accepted": accepted, "subscriptions": len(subscriptions)}


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        bridge = self.server.bridge
        token = {"/mcp": bridge.mcp_token, "/voice-requests": bridge.ingest_token}.get(self.path)
        if token is None:
            self.reply(404, {"error": "Unknown endpoint"})
            return
        expected = ("Bearer " + token).encode()
        if not hmac.compare_digest(self.headers.get("Authorization", "").encode(), expected):
            self.reply(401, {"error": "Authentication required"})
            return
        try:
            length = int(self.headers["Content-Length"] or 0)
            if not 0 < length <= 16384:
                raise ValueError()
            payload = json.loads(self.rfile.read(length))
            if not isinstance(payload, dict):
                raise ValueError()
        except (ValueError, OSError):
            self.reply(400, {"error": "Invalid JSON body"})
            return
        if self.path == "/mcp":
            self.handle_rpc(bridge, payload)
        else:
            try:
                status, result = bridge.publish(payload)
            except (ValueError, AttributeError, TypeError):
                status, result = 400, {"error": "Expected requestId and text"}
            self.reply(status, result)

    def handle_rpc(self, bridge, payload):
        request_id = payload.get("id")
        method = payload.get("method")
        if request_id is None and method == "notifications/initialized":
            self.send_response(202)
            self.end_headers()
            return

        response = {"jsonrpc": "2.0", "id": request_id}
        params = payload.get("params", {})
        try:
            if payload.get("jsonrpc") != "2.0" or not isinstance(method, str) or not isinstance(params, dict):
                raise ValueError("Invalid RPC request")
            response["result"] = bridge.rpc(method, params)
        except KeyError:
            response["error"] = {"code": -32601, "message": "Method not found"}
        except ValueError as error:
            response["error"] = {"code": -32602, "message": str(error)}
        except CallbackError as error:
            response["error"] = {"code": -32015, "message": str(error),
                                 "data": {"reason": "challenge_failed"}}
        self.reply(200, response)

    def reply(self, status, payload):
        body = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--database", type=Path, required=True)
    args = parser.parse_args()
    mcp_token = os.environ.get("CHARM_MCP_TOKEN", "")
    ingest_token = os.environ.get("CHARM_INGEST_TOKEN", "")
    if min(len(mcp_token), len(ingest_token)) < 32 or mcp_token == ingest_token:
        parser.error("Set distinct CHARM_MCP_TOKEN and CHARM_INGEST_TOKEN values (at least 32 characters)")
    os.umask(0o077)
    with ThreadingHTTPServer(("127.0.0.1", args.port), Handler) as server:
        server.bridge = Bridge(args.database, mcp_token, ingest_token)
        print(f"Charm event bridge listening on 127.0.0.1:{args.port}", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
