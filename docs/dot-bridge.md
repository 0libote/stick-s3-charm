# Dot bridge and push-to-talk

The first live experiment is a single update from a personal ChatGPT dot that changes the face on a Stick S3. Charm Link remains the Bluetooth controller.

## Dot-to-charm updates

1. Dot invokes an authenticated MCP tool to publish an update.
2. The bridge queues that update for the owner's Charm Link app and returns a queue receipt.
3. While Charm Link is active and connected, it fetches the update and writes the mood over Bluetooth.

Start with `set_charm_mood` and the existing `ready`, `working`, and `done` values. A second tool, `notify_charm`, could later show a short message after the firmware gains a notification screen. Keep button presses local to the phone and expose no tool for reading the phone, the Stick, or its activity. The MCP response can acknowledge acceptance without claiming that the display updated. Expire stale updates and let the latest mood replace queued moods.

## Compatibility to prove first

OpenAI documents custom MCP write tools for eligible ChatGPT workspaces. OpenAI also documents shared plugin permissions across dots, ChatGPT Work, and Codex. Test whether the specific personal dot can actually invoke a custom write tool before committing to a hosted relay. In a test app, expose the mood tool, ask the dot to set the charm to Working, and verify that the authenticated tool receives the call. See [custom MCP servers](https://help.openai.com/en/articles/12584461-connecting-custom-mcp-servers-in-chatgpt) and [dots permissions](https://help.openai.com/en/articles/20001529-dots-privacy-security-and-safety-faqs).

The initial Bluetooth controller expects the app to be open. Delivery while the phone is locked needs a separate iOS background and push delivery test on a real phone. A queued notification can remain available for the next time the app opens.

## Push-to-talk on the Stick

Hold the blue front button to record through the Stick S3's built-in microphone. Show Listening during capture, then stop recording on release and transcribe the clip. Send the transcript as the user's request, such as “Add batteries to my shopping list” or “Look into better clips for the charm and get back to me later.” Keep the display at Queued until the request has been submitted to the Dot. Show Done only after an explicit completion update.

Start with a local recording and playback check on the Stick. Then use a Mac relay for the first end-to-end test so the iPhone can come later. Give each recording a single submission ID so retrying a network failure does not send the same request twice. Keep the audio local during the capture test, and send only the transcript once the outbound route is configured.

### Getting the request to the personal Dot

A custom MCP tool invoked by the Dot can send status or a notification to the charm. That call starts on the Dot side. Push-to-talk also needs a route that starts a request on the owner's existing Dot.

The first route to test is [the Dot's email address](https://help.openai.com/en/articles/20001732-set-up-and-use-your-dots-email). Eligible accounts can receive tasks there from the email address that owns the Dot. Once email is enabled, test a harmless transcript as a standalone message from that address and verify it appears in the Dot's recent email and can be acted on. Keep the first relay on the Mac and use the owner's authenticated mail account. The existing [Stick S3 microphone example](https://docs.m5stack.com/en/arduino/m5sticks3/mic) can serve as the hardware baseline.

Notes and requests for later are a good first test. List updates depend on the Dot having access to the specific list and permission to edit it. The prototype currently has demo moods and Bluetooth button events. Recording, transcription, request submission, and MCP updates are proposed.
