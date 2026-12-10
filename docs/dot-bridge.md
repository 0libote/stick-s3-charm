# Dot bridge and push-to-talk

The first live experiment is a single update from a personal ChatGPT dot that changes the face on a Stick S3. Charm Link remains the Bluetooth controller.

## Dot-to-charm updates

1. Dot invokes an authenticated MCP tool to publish an update.
2. The bridge queues that update for the owner's Charm Link app and returns a queue receipt.
3. While Charm Link is active and connected, it fetches the update and writes the mood over Bluetooth.

Start with `set_charm_mood` and the existing `ready`, `working`, and `done` values. A second tool, `notify_charm`, could later show a short message after the firmware gains a notification screen. Keep button presses local to the phone and expose no tool for reading the phone, the Stick, or its activity. The MCP response can acknowledge acceptance without claiming that the display updated. Expire stale updates and let the latest mood replace queued moods.

## Compatibility to prove first

OpenAI documents custom MCP write tools for eligible ChatGPT workspaces. OpenAI also documents shared plugin permissions across dots, ChatGPT Work, and Codex. Test whether the specific personal dot can actually invoke a custom write tool before committing to a hosted relay. In a test app, expose the mood tool, ask the dot to set the charm to Working, and verify that the authenticated tool receives the call. See [custom MCP servers](https://help.openai.com/en/articles/12584461-connecting-custom-mcp-servers-in-chatgpt) and [dots permissions](https://help.openai.com/en/articles/20001529-dots-privacy-security-and-safety-faqs).

Charm Link enables Bluetooth background processing and restores its connection to a remembered Stick. It uses Apple’s accessory picker on iOS 18 and later. Background relaunch after the user swipes the app away depends on the OS and pending Bluetooth activity. See [Apple’s Bluetooth restoration rules](https://developer.apple.com/documentation/technotes/tn3115-bluetooth-state-restoration-app-relaunch-rules).

## Push-to-talk on the Stick

Hold the blue front button to record through the Stick S3's built-in microphone. Show Listening during capture, then stop recording on release and transcribe the clip. Send the transcript as the user's request, such as “Add batteries to my shopping list” or “Look into better clips for the charm and get back to me later.” Keep the display at Queued until the request has been submitted to the Dot. Show Done only after an explicit completion update.

Charm Link receives the completed clip over encrypted Bluetooth when the phone is linked, then transcribes it with on-device speech recognition. The iPhone is the companion for daily use and can work without a Mac. The USB relay is a development tool. Send only the transcript once the outbound route is configured, and preserve the request ID across retries.

### Getting the request to the personal Dot

[OpenAI documents MCP Events for dots](https://developers.openai.com/plugins/build/mcp-events). The owner connects the charm plugin, asks their Dot to subscribe to a `voice_request.created` event, and sets instructions for how to act on it. After the blue button is released, the relay transcribes the clip and publishes a signed event containing the request ID and text. The Dot can take up the request in the subscribed conversation. The owner can speak a new request without opening an app each time.

The first integration test should send a typed transcript through that same event and confirm the owner's Dot receives it and acts on it. Then replace the typed input with a clip from the Stick. This checks account and workspace eligibility before adding audio transport. Use MCP tools in the same plugin for face changes and short status updates. The [Stick S3 microphone example](https://docs.m5stack.com/en/arduino/m5sticks3/mic) is the hardware baseline.

[Dot email](https://help.openai.com/en/articles/20001732-set-up-and-use-your-dots-email) remains a fallback for eligible accounts where the event path is unavailable.

Notes and requests for later are a good first test. List updates depend on the Dot having access to the specific list and permission to edit it. The prototype has demo moods, Bluetooth button events, local recording, transfer progress on the Stick, and transcription in Charm Link. The iPhone-to-Dot handoff still needs an authenticated, reachable MCP deployment and a live subscription. A cloud endpoint carries the MCP subscription and signed callback. The phone handles audio capture transfer and transcription.


## Mac bench tools

Install pyserial in a Python 3.11 or later virtual environment, along with FFmpeg and whisper.cpp. Download a model from the [whisper.cpp model repository](https://huggingface.co/ggerganov/whisper.cpp/tree/main), then run the USB relay with the Stick's serial port.

```sh
brew install ffmpeg whisper.cpp
python3 -m venv .venv
.venv/bin/pip install -r mac/requirements.txt
.venv/bin/python mac/charm_relay.py --port /dev/cu.usbmodemYOURPORT --model /path/to/ggml-base.en-q5_1.bin
```

The relay prints each recognized clip and deletes its temporary audio files. Add `--once` to exit after one recording. Leave the serial port free while flashing firmware.

The [local MCP Events prototype](../mac/charm_events.py) runs on loopback and uses distinct `CHARM_MCP_TOKEN` and `CHARM_INGEST_TOKEN` values from the environment. Supply a private database path with `--database`. The relay's optional `--publish` posts the transcript to the local bridge. The bridge accepts that request only when a verified subscription exists. A successful callback acknowledges receipt and ChatGPT processes the event asynchronously.

This prototype has been exercised with a simulated callback. Before a real Dot subscription, connect through an authenticated HTTPS deployment or [Secure MCP Tunnel](https://developers.openai.com/api/docs/guides/secure-mcp-tunnels). The local test bearer token is for local clients. Live ChatGPT needs a supported authentication configuration such as OAuth or an authenticated private tunnel adapter. Keep the separate ingestion endpoint private during the Mac bench test. Use a short typed phrase for the first live subscription test before connecting the phone's transcript submission.


## Private hosted test

The [hosted bridge source](../hosted-bridge/worker.mjs) targets a private ChatGPT Site with MCP enabled and a D1 binding named `DB`. Package it as `dist/server/index.js` and include the supplied Drizzle migration. Sites provides the authenticated owner identity. The bridge uses that identity to scope subscriptions and the test form, and accepts callback URLs on OpenAI-operated domains.

After connecting the Site’s `/mcp` endpoint with OAuth, ask the Dot to subscribe to `voice_request.created` and acknowledge the phrase without taking any other action. Open the private bridge page and submit the test phrase. A success message confirms ChatGPT accepted the callback. The Dot’s reply is the separate confirmation that it processed the event.

The hosted test form is intended for this first verification. The iPhone still needs an authenticated submission path before it can send transcripts automatically.
