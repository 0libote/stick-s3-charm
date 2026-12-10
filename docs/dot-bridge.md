# Local transcripts and the private Dot beta

## Local-first workflow

Pair the Stick once in Charm Link, hold the blue button, speak, and release. The Stick sends the recording to the connected iPhone over encrypted Bluetooth. Charm Link transcribes it on-device when its speech recognizer supports the phone’s language. The latest transcript is held in app memory. Users can copy it to the local clipboard or open the iOS share sheet with the transcript as plain text.

Copy and paste into the Dot tab in the ChatGPT iPhone app is the manual Dot handoff. The user reviews and sends the message in ChatGPT. A user-created Shortcut can also appear in the share sheet if it accepts **Text** and has **Show in Share Sheet** enabled. Its actions and destination depend on how the user configured it. [Using your Dot](https://help.openai.com/en/articles/20001530-getting-started-with-your-dot) · [Share sheet shortcuts](https://support.apple.com/guide/shortcuts/apd163eb9f95/ios)

For hands-free delivery, the [self-hosted bridge setup](../self-hosted/README.md) covers an owner's private Cloudflare deployment, explicit iPhone opt-in, and a typed test before physical push-to-talk. The earlier Sites trial is recorded below.

## Earlier private Sites beta

MCP Events supports subscriptions with dots, subject to account and workspace controls. The private Sites-provisioned bridge advertises `voice_request.created`, implements subscription and unsubscribe, verifies the callback, and stores active subscriptions by owner. It signs outbound callbacks. A ChatGPT API response is a separate execution path and does not deliver a message to an existing personal Dot. [MCP Events](https://developers.openai.com/plugins/build/mcp-events)

### Evidence so far

- The iPhone flow has been exercised with the actual Stick, including reconnect and a transcript appearing when Charm Link reopened.
- The private bridge status tool works in the Dot, and `voice_request.created` was visible. With ongoing requests selected, both subscription attempts returned “The task service returned an unexpected error.” The task list showed no Charm task after either attempt. Bridge status reports no active subscription.
- Read-only Sites logs show `events/list` at 17:07:25 UTC on 10 December 2026. The Worker handled `events/subscribe` at 17:17:42.199 and 17:18:02.852 UTC. Each was followed by `events/unsubscribe` within 0.25–0.30 seconds. All returned HTTP 200 with a Worker outcome of OK. A JSON-RPC error can have HTTP status 200. The sequence establishes that the calls reached the Worker. Callback verification, the database write, and the platform’s reason for unsubscribing remain unresolved. Real Dot receipt remains unverified.

### Setup, check, and test

1. **Setup.** An eligible beta user connects the existing private plugin, verifies that its status tool responds, and confirms event discovery shows `voice_request.created`. This setup is optional for Charm users.
2. **Check subscription.** For a future authorized attempt, record the UTC timestamp, selected Dot and workspace, task-service correlation ID if available, and whether a task appears. Correlate those with the bridge RPC response and stage logs. The local Worker source has stage-only diagnostics for receipt, validation, callback verification, storage, and unsubscribe completion. These diagnostics have not been deployed. A `callback_verification_failed` stage indicates bridge rejection. A `subscribe_completed` stage followed by `unsubscribe_completed` with no task would point to a rollback after the bridge accepted the subscription. If diagnostics stop at a database stage, check the matching Worker error. Keep payloads, callback URLs, and credentials out of logs.
3. **Test delivery.** Once both the task and active subscription are visible, use a harmless typed phrase and ask the Dot to acknowledge it in the subscribed chat. Record callback acceptance and the Dot’s acknowledgement separately. Verify the self-hosted iPhone handoff separately. Mood and notification updates from the Dot remain design ideas.

## Mac bench tools

Install pyserial in a Python 3.11 or later virtual environment, along with FFmpeg and whisper.cpp. Download a model from the [whisper.cpp model repository](https://huggingface.co/ggerganov/whisper.cpp/tree/main), then run the USB relay with the Stick's serial port. Disconnect the iPhone from the Stick to use the five-second offline USB capture mode.

```sh
brew install ffmpeg whisper.cpp
python3 -m venv .venv
.venv/bin/pip install -r mac/requirements.txt
.venv/bin/python mac/charm_relay.py --port /dev/cu.usbmodemYOURPORT --model /path/to/ggml-base.en-q5_1.bin
```

The relay prints each recognized clip and deletes its temporary audio files. Add `--once` to exit after one recording. Leave the serial port free while flashing firmware.

The [local MCP Events prototype](../mac/charm_events.py) runs on loopback and uses distinct `CHARM_MCP_TOKEN` and `CHARM_INGEST_TOKEN` values from the environment. Supply a private database path with `--database`. The relay's optional `--publish` posts the transcript to the local bridge. The bridge accepts that request only when a verified subscription exists. A successful callback acknowledges receipt and ChatGPT processes the event asynchronously.

This local prototype has been exercised with a simulated callback. Its bearer token is for local clients. The separate Sites-hosted bridge uses Sites identity and is the private beta path described above.


## Private hosted test

The [hosted bridge source](../hosted-bridge/worker.mjs) targets a private ChatGPT Site with MCP enabled and a D1 binding named `DB`. Package it as `dist/server/index.js` and include the supplied Drizzle migration. Sites provides the authenticated owner identity. The bridge uses that identity to scope subscriptions and the test form, and accepts callback URLs on OpenAI-operated domains.

After connecting the Site’s `/mcp` endpoint with OAuth, ask the Dot to subscribe to `voice_request.created` and acknowledge the phrase without taking any other action. Open the private bridge page and submit the test phrase. A success message confirms ChatGPT accepted the callback. The Dot’s reply is the separate confirmation that it processed the event.

The hosted test form is intended for this first verification. The iPhone still needs an authenticated submission path before it can send transcripts automatically.
