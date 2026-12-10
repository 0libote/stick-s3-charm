# One-way Dot bridge

The first live experiment is a single update from a personal ChatGPT dot that changes the face on a Stick S3. Charm Link remains the Bluetooth controller.

## Proposed flow

1. Dot invokes an authenticated MCP tool to publish an update.
2. The bridge queues that update for the owner's Charm Link app and returns a queue receipt.
3. While Charm Link is active and connected, it fetches the update and writes the mood over Bluetooth.

Start with `set_charm_mood` and the existing `ready`, `working`, and `done` values. A second tool, `notify_charm`, could later show a short message after the firmware gains a notification screen. Keep button presses local to the phone and expose no tool for reading the phone, the Stick, or its activity. The MCP response can acknowledge acceptance without claiming that the display updated. Expire stale updates and let the latest mood replace queued moods.

## Compatibility to prove first

OpenAI documents custom MCP write tools for eligible ChatGPT workspaces. OpenAI also documents shared plugin permissions across dots, ChatGPT Work, and Codex. Test whether the specific personal dot can actually invoke a custom write tool before committing to a hosted relay. In a test app, expose the mood tool, ask the dot to set the charm to Working, and verify that the authenticated tool receives the call. See [custom MCP servers](https://help.openai.com/en/articles/12584461-connecting-custom-mcp-servers-in-chatgpt) and [dots permissions](https://help.openai.com/en/articles/20001529-dots-privacy-security-and-safety-faqs).

The initial Bluetooth controller expects the app to be open. Delivery while the phone is locked needs a separate iOS background and push delivery test on a real phone. A queued notification can remain available for the next time the app opens.
