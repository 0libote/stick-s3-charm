# Install a private Charm bridge

The bridge delivers transcripts from one owner's paired iPhone to one subscribed ChatGPT Dot. Run setup once from a computer with Node.js 22.19 or newer. Daily use needs the Stick, iPhone and internet access. Charm Link keeps Copy and Share available independently of the bridge.

## 1. Deploy in your own Cloudflare account

**Upgrading an existing bridge** — Change only the `main` entry in `wrangler.local.jsonc` to `worker.ts`. From this directory, run `npm ci`, `npm test`, `npx wrangler d1 migrations apply DB --remote --config wrangler.local.jsonc`, then `npx wrangler deploy --config wrangler.local.jsonc --keep-vars`. Skip the initial setup below and keep your existing resources and owner key.

1. From this directory run `npm ci` and `npm test`. Run `npx wrangler login` if needed, then use `npx wrangler whoami` to verify your account. Enable its workers.dev subdomain in the Cloudflare dashboard if needed. Use the Workers Free plan and the default HTTPS hostname.
2. Check that the Worker name is unused. In that same account, create a D1 database named `charm-link-owner-beta` and a Workers KV namespace named `charm-link-owner-beta-oauth`. Note the account ID, database ID, namespace ID and the workers.dev subdomain label. Each owner uses their own account and resources.
3. Substitute those four values below. Use the subdomain label alone, without `.workers.dev`.

   ```sh
   npm run configure -- --account-id ACCOUNT_ID --subdomain SUBDOMAIN --d1-id D1_ID --kv-id KV_ID
   npx wrangler d1 migrations apply DB --remote --config wrangler.local.jsonc
   npx wrangler deploy --config wrangler.local.jsonc --secrets-file "$HOME/.config/charm-bridge/charm-link-owner-beta/owner-secrets.json"
   ```

   The setup creates an owner-only file containing the bridge key. Keep it private and open it locally when you need the key. Wrangler supplies it as a Worker secret on the initial deploy. For a different Worker name, pass `--name` and use the matching D1 name and credential directory. The checked-in Wrangler config is for local verification.

4. Open `https://charm-link-owner-beta.SUBDOMAIN.workers.dev/owner`. Check that it shows **Manage Charm phones**, then enter the owner key and choose **List paired phones**. A fresh bridge should have no devices.

## 2. Connect and test your Dot

1. In ChatGPT, create a private custom MCP app using your Worker URL with `/mcp` appended. Select OAuth discovery and dynamic client registration where available. The Worker advertises the registration endpoint and ChatGPT obtains its client ID through that endpoint. If your account or setup screen only accepts a manually supplied client ID, stop there and record the screen and option names. This beta still needs verification against a fresh ChatGPT owner account. [ChatGPT OAuth](https://developers.openai.com/plugins/build/auth)
2. Complete the OAuth approval by entering your owner key on your exact Worker hostname. In the desired Dot, check that `charm_bridge_status` responds and request an ongoing subscription to `voice_request.created`. Ask the Dot to acknowledge the next benign test in that conversation. Confirm that a task is visible and the status tool reports an active subscription. [MCP Events](https://developers.openai.com/plugins/build/mcp-events)
3. On your Worker's `/owner` page, enter your owner key and a short typed phrase such as “Charm connection test.” Choose **Send typed test to the subscribed Dot** once. The page reports HTTP acceptance by ChatGPT's callback. Check separately for the Dot's visible acknowledgement. If subscription fails, match the attempt time against the Worker stages. `callback_verification_failed` indicates verification failed on the Worker. `subscribe_completed` followed by `unsubscribe_completed` establishes that the bridge saved and then removed the subscription. Use the corresponding ChatGPT task outcome to investigate why.
4. Pair your Stick over Bluetooth in Charm Link. On the bridge's `/owner` page, create a one-time phone pairing code. In Charm Link's **Private Dot bridge** settings, enter the Worker base URL and pairing code, pair the phone, then turn on automatic delivery. Hold the blue button for one benign spoken test. Check the phone transcript and the Dot acknowledgement. Repeat with the phone locked when the owner is present.

## Return a reply to Charm

Bridge 1.2.0 adds the OAuth tool `charm_reply`. Refresh the custom app's tools if only `charm_bridge_status` appears. Ask the subscribed Dot to call `charm_reply` for each phone event with its `requestId` and a short, non-sensitive `text` answer of up to 72 printable ASCII characters. The owner page's typed checks cannot receive replies.

Charm Link 1.4.0 checks the latest submitted request for two minutes while running. Reopen the Charm tab or tap **Check for a Dot reply** to check again. For multipart transcripts only the last part is checked. A reply stays available to the submitting phone until one hour after submission. The scheduled cleanup clears expired replies. Revoking a phone also clears its replies.

To mirror replies on firmware 1.9.0, turn on **Settings → Private Dot bridge → Pairing and delivery → Show Dot replies on Stick**. Keep the Stick connected. The display clears after 12 seconds or on a button press. A busy or disconnected Stick may miss a reply. The phone still shows it.

## Delivery and controls

After opt-in, Charm Link queues one complete transcript over HTTPS when the recording finishes. The bridge accepts up to 64 KiB of UTF-8 transcript text in a 128 KiB request. If the finished transcript exceeds a single request, Charm Link queues numbered parts such as `(1/2)` and `(2/2)`. The full text remains available to copy or share if the queue cannot hold every part. Audio travels over Bluetooth to the iPhone for on-device transcription. The phone keeps the revocable credential in Keychain and temporarily queues text across brief connection failures. A full or expired queue can lose a request. When the Stick or phone is out of range, check Bluetooth and reopen Charm Link if needed. The earlier Bluetooth reconnect and transcription flow was exercised on hardware. The new HTTPS path still needs locked-phone and out-of-range testing.

**Queued by your bridge** means the phone received acceptance from the Worker. The Worker retries transient callback failures using the same event ID. A callback acceptance confirms HTTP receipt. The Dot conversation is where you check acknowledgement. Automatic delivery can be paused in Charm Link. To revoke a phone, use the app or the **List paired phones** and **Revoke phone** actions at `/owner`. Revocation clears the phone's pending rows in the bridge. A callback already in flight can finish. Unsubscribe in the Dot to remove the subscription.

The bridge stores text while delivery is pending for up to one hour, and clears it after acceptance, final failure or cleanup. It retains request IDs and hashes for deduplication for up to 48 hours. Application logs record categorical stages only. The bootstrap and protocol are intended for a private single-owner beta. Cloudflare Free plan limits apply. [Workers pricing](https://developers.cloudflare.com/workers/platform/pricing/)
