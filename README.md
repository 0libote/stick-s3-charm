# Stick S3 Charm

[Project website](https://stick-s3-charm.0liman.workers.dev/)

A pocket companion inspired by Muse Charm, built with M5Stack Stick S3 firmware and a native iPhone controller called Charm Link.

The Stick shows a Ready face and battery percentage. Charm Link receives audio over Bluetooth and transcribes it on the iPhone while you speak.

## Firmware

From the repository root, install the same PlatformIO Core version used in CI into a virtual environment and build.

```sh
python3 -m venv .venv
source .venv/bin/activate
python -m pip install -r firmware/requirements-build.txt
pio run -d firmware
```

Uploading replaces the application currently on the Stick. When you're ready, hold its side power button for about two seconds, release when the green LED blinks, and check which serial port it exposes in download mode.

```sh
pio device list
pio run -d firmware -t upload --upload-port /dev/cu.usbmodemYOURPORT
```

### Publishing Bluetooth firmware updates

Use one maintainer-controlled P-256 signing key for the initial USB build and its subsequent updates. Keep the private key outside the checkout. Before building, create the ignored public-key header from its PEM public key:

```sh
openssl ecparam -name prime256v1 -genkey -noout -out /secure/path/stick-signing.pem
{
  printf 'constexpr char firmwareUpdatePublicKey[] = R"PEM(\n'
  openssl pkey -in /secure/path/stick-signing.pem -pubout
  printf ')PEM";\n'
} > firmware/src/firmware_update_key.h
```

Generate the key once. Use the same public-key header for later builds. Builds without the header do not expose Bluetooth firmware installation. USB-flash the first build with the public key and the project’s default two-slot partition table.

For each update, set `firmwareVersion` in [main.cpp](firmware/src/main.cpp), build with PlatformIO, and sign the application image with the matching version. For example:

```sh
pio run -d firmware
python3 firmware/tools/package_update.py \
  firmware/.pio/build/m5stack-sticks3/firmware.bin 1.4.1 \
  /secure/path/stick-signing.pem /tmp/stick-s3.charmfw
```

Attach `stick-s3.charmfw` to the GitHub release tagged `firmware-v1.4.1`. Once the asset is available, set both `firmware` and `firmwareOTA` to `"1.4.1"` in [versions.json](versions.json). On a physical Stick, verify that the phone reconnects and reports the new version, an interrupted transfer leaves the old version bootable, and the USB recovery path works.

The hardware and download procedure are documented by [M5Stack](https://docs.m5stack.com/en/arduino/m5sticks3/program).

## iPhone controller

Generate the Xcode project with XcodeGen, then open it.

```sh
cd ios
xcodegen generate
open CharmLink.xcodeproj
```

In Xcode, select your Apple account’s team under **Signing & Capabilities** and run Charm Link on your iPhone. This repository currently provides the iPhone app as a development build.

### Voz development build

With Xcode 26 or later, run `xcodegen generate --spec project-voz.yml` from `ios` to build the optional Voz integration for iOS 18 and later. On the phone, open **Settings → Transcription** to choose **Voz (Recommended)** for live dictation or tap **Test Apple Speech and Voz** to compare both engines. Settings shows progress during the roughly 337 MB first download. Once the test is ready, open the **Charm** tab and record within two minutes. Both engines show their results from the same recording, which stays out of the automatic delivery queue. The selected engine resumes for subsequent recordings. When selected, Voz by Desert Ant Labs also transcribes synced offline recordings. The standard project continues to use Apple Speech and supports iOS 17.

## First recording

1. Open Charm Link, tap **Connect Stick S3**, and select your charm in Apple’s accessory picker on iOS 18 or later. On iOS 17, allow Bluetooth access. Charm Link remembers the Stick and reconnects until you tap **Disconnect**.
2. With Charm Link open for the first recording, hold the blue button until **Listening** appears, speak, then release. Allow Speech Recognition if prompted. With streaming firmware, the transcript appears in short segments while you speak. The Stick sends any remaining audio when you release the button. There is no five-second cutoff in Bluetooth streaming mode.
3. Read the transcript in Charm Link, use **Copy** to paste it somewhere yourself, or use **Share** to choose a destination from the iOS share sheet. Charm Link saves recognised text on this iPhone. Open **History** to revisit it after another recording or an app restart.

With firmware 1.4.0 and an updated Charm Link, Bluetooth capture uses 16 kHz mono IMA ADPCM at the same 64 kbps audio payload rate. The app and Stick fall back to 8 kHz μ-law when paired with an older build. USB capture still uses PCM.

Local use needs no Charm account, ChatGPT account, MCP plugin, or server. Recording travels over Bluetooth, and transcription runs on the iPhone when on-device recognition is available for its language. For optional hands-free delivery to an existing Dot, see the [private self-hosted bridge](self-hosted/README.md).

## Offline recording (firmware 1.6.0 and later)

1. Build the current Charm Link and firmware together. With the Stick connected, open **Charm → Offline recordings → Enable offline recording**. This is optional. With offline recording off, disconnected capture keeps the existing five-second USB behaviour.
2. Move out of Bluetooth range or turn Bluetooth off. Wait for **Offline** on the Stick. Record with your usual talk mode. **Local** shows the time remaining. Release or tap to finish, then wait for the saved count before switching off. Each clip stops at 30 seconds. The queue holds five clips across restarts. **Queue full** means new recordings are blocked until space is available.
3. Return within range with Bluetooth on. Charm Link checks the queue automatically on connection. If you tapped **Disconnect** in the app, tap **Connect Stick S3** again. Keep Charm Link open for the first sync and allow speech recognition if prompted. The app checks each download, transcribes oldest first and saves the text in **History** with the transcription time. Automatic Dot delivery applies if enabled.
4. If sync is interrupted, reconnect. A failed transcription or empty result leaves the audio on the Stick. Use **Retry sync** or confirm **Discard oldest recording** to skip it permanently. The Stick removes each clip after the app confirms a saved transcript. This confirmation is independent of Dot delivery.

The queue uses 16 kHz mono IMA ADPCM. It uses LittleFS in the existing 1.5 MiB data partition and only formats a blank partition. Audio is stored without encryption on the Stick. Bluetooth access requires the phone's offline key, held in the iOS Keychain. Sync all clips and turn off offline recording before changing phones or resetting pairing. Losing the key can make queued recordings inaccessible. Clearing iPhone history does not erase the Stick.

### Wake recording and Bluetooth recovery (development firmware 1.8.0)

Update Charm Link and enable **Offline recording** first. These features use the same five slots and unencrypted storage as ordinary offline clips.

- **Hold to wake and record.** On battery standby, hold the blue button until **Local** appears, then speak. Release to save, even in Toggle mode. A quick tap only wakes the Stick. Audio starts after boot and microphone initialisation. The phone can reconnect during recording and sync after the save.
- **Keep speaking through a disconnect.** While streaming, the Stick keeps a temporary copy in RAM when a slot is available. If it detects a disconnect within the first 30 seconds, it switches to **Local** and keeps recording up to 30 seconds total, including the part already streamed. End the recording as usual. **Saved** confirms a local save. Reconnect for automatic sync.
- **Check History.** A partial preview may remain alongside the recovered transcript. Recovered live clips stay out of automatic Dot delivery, including interrupted comparison tests. Ordinary offline clips and wake recordings follow the automatic delivery setting. Older apps cannot sync a recovered clip. Update the app to resume the queue.

Connected streaming is still unlimited. If offline mode is off, storage is unavailable or full at the start, or the live stream has already exceeded 30 seconds, a disconnect falls back to partial transcript recovery. Power loss before the save finishes can still lose the current clip. With offline mode off, tap to wake and wait for reconnection before recording.

## Transcript history and recovery

Search **History** by text or transcription engine. Swipe right on a transcript to mark or unmark a favourite. Swipe left and tap **Delete** to remove one entry. The **History options** menu filters the list to favourites or partial transcripts. **Clear all history** asks for confirmation and deletes every history entry, including favourites and entries outside the current search. Deleting history leaves the current Charm preview and any queued or delivered messages unchanged.

If a Bluetooth packet goes missing, Charm Link tries to read the missing audio while it is still available on the connected Stick. If the transfer or transcription stops, or a new recording replaces one still being transcribed, Charm Link saves any available live preview as **Partial**. Partial transcripts stay out of automatic Dot delivery. History stores text only. If recognition hasn't produced text yet, an interruption can still lose the recording.

## Settings

- **Talk mode** controls the blue button. **Push to talk** records while held. **Toggle** starts on one tap and stops on the next. **Both** supports a quick tap to toggle and a hold to record until release. The Stick remembers the setting across restarts.
- **Auto power off** shuts down the Stick after a chosen idle time, once recording and transfer are done. It defaults to Never. Press the side power button to turn it back on.
- **Appearance → Display preview** lets you try Focus, Classic, and Minimal layouts, preview recording and transfer states, and choose when to show the battery percentage. Apply layout changes on a connected Stick running firmware 1.5.0 or later. Use **Avatars** to choose or draw the face.
- **Display** lets you choose brightness, screen timeout, and whether the face animates. The backlight dims halfway to the selected timeout. Before deep sleep, the blue button wakes the screen and still works for recording.
- **Green status light** can turn on while listening, sending to the phone, connected, or at 20% battery or less. You can combine conditions or leave all off. The Stick’s power controller handles the download-mode blink.
- The Stick stores these choices across reboots. Firmware 1.2.0 adds the display and light controls. Older firmware still shows the Power saving switch.
- **Software versions** compares the installed app, connected firmware, and paired bridge with the versions published in [versions.json](versions.json). **Check for updates** fetches that file and reads the bridge version using the phone’s existing credentials. If the repository is unavailable, the app shows the versions bundled with that build. Older firmware and bridges may show **Version unavailable**. When a signed firmware release is available and the Stick supports Bluetooth updates, the app offers **Install firmware** here. Charge the Stick to at least 40%, finish recording, and keep Charm Link open nearby until it confirms the new version. A Stick running older firmware needs one USB flash to enable this feature. App and bridge installation still use Xcode and the bridge’s deployment instructions.
- **Diagnostics** keeps the last 100 timestamped stages on the phone and shows recording and audio-error counters since the Stick booted. Use **Share diagnostics** to export a report. It contains no transcripts, audio, or credentials.

When publishing an update, keep the component’s reported version, the iOS bundled baseline, and `versions.json` in sync.

The battery reading is a filtered voltage estimate. The Stick samples between recordings, ignores brief voltage swings, and avoids reporting a rise when it detects battery-only power. When the screen times out, the LCD sleeps and the CPU drops to 80 MHz with Bluetooth connected.

### Battery standby

Firmware 1.8.0 enters deep sleep on battery when the idle screen turns off. With pending clips, it waits for at least one idle minute to allow sync. Firmware 1.7.0 always uses that one-minute minimum. The animated face refreshes less often while dimmed on 1.8.0. Bluetooth disconnects and the green LED and external 5 V output turn off. Tap the blue button to wake and reconnect, or hold to record with offline recording enabled on 1.8.0. Offline clips already saved in flash survive sleep. If you return to Bluetooth range while the Stick is asleep, wake it to start sync.

- To keep blue-button wake available indefinitely, set **Auto power off** to **Never**. Otherwise the original shutdown deadline still applies, measured from the last activity. After shutdown use the side power button.
- For continuous Bluetooth, enable **Settings → Display → Keep Bluetooth awake**. Setting the screen timeout to **Never** also prevents deep sleep.
- USB power, a recording in progress, active transfers, firmware installation and an unread USB clip prevent automatic deep sleep. Auto power off is separate.

For a hardware check, unplug USB, set a 15-second screen timeout and disable auto power off. With an empty queue, verify the display goes dark and Bluetooth disconnects after roughly 15 idle seconds. Wake after 30 minutes and note the battery percentage before attaching USB. Send `I` to read the last sleep duration in seconds (`sleep_s`) and battery millivolts before sleep and at startup (`sleep_mv`, `wake_mv`). Repeat with **Keep Bluetooth awake** enabled at the same starting charge, brightness and workload. Compare battery percentage over several hours for a more useful estimate. The voltage readings are under different loads and do not measure current draw.

The USB serial interface also answers a single uppercase `I` at 115200 baud with firmware version, settings, battery level, link state, and the last backlight and LED output applied by the firmware. Firmware 1.2.3 also reports the raw battery estimate, CPU clock, and ESP32 die temperature. The sensor measures the chip itself. `led_output=-1` means the power controller has not confirmed a write, and `0` and `1` report the requested output it accepted. The reply contains no audio or transcript. Firmware 1.7.0 adds battery-only status, standby eligibility from settings, the deep-sleep count, wake cause and battery millivolts. Sending uppercase `S` over USB while idle with the screen off and no unread USB clip runs an eight-second deep-sleep test. The serial port disappears and returns after the timer wakes the Stick. Reopen the port and send `I` to check the incremented sleep count and timer wake cause (`wake=4`).

## Development checks

GitHub Actions checks pull requests and pushes to `main`. It builds the Stick S3 firmware, packages a Bluetooth update with a disposable key, and builds the standard Charm Link iOS app without code signing. The bridge job runs the self-hosted integration test, checks hosted Worker syntax, and dry-runs the website bundle.

Run the host tests and bridge checks from the repository root with Clang, Swift, and Node.js 24 installed:

```sh
bash scripts/test-firmware.sh
bash scripts/test-ios.sh
npm ci --prefix self-hosted
npm test --prefix self-hosted
node --check hosted-bridge/worker.mjs
```

Use an iPhone and a Stick S3 to verify pairing, recording, Bluetooth firmware installation, and reconnect. Follow the [private Dot bridge setup](self-hosted/README.md) for a live delivery check.

For a recording smoke test, use a different spoken number for each clip so you can spot gaps and duplicates.

1. Record a short clip and a clip longer than 30 seconds. Check the first and last words and verify one History entry per clip with a single engine selected.
2. After granting permissions, repeat with the app backgrounded and with the phone locked. Unlock and check History and Diagnostics.
3. With offline recording off, disconnect the Stick after live text appears, before releasing the button. Check for one partial entry and no automatic delivery. Reconnect, record again and check that the new entry contains only the new words.
4. Favourite an entry, relaunch, search for it, then delete it from the filtered list. Verify unrelated entries remain after a second relaunch. Test clearing history only with disposable transcripts.

For an offline hardware check, record two distinct phrases with Bluetooth off. Reboot after both saves and check the count. Reconnect, interrupt the download, then reconnect again. Expect both phrases once in History and an empty queue. Repeat with five clips, verify that a sixth is refused, and test a silent clip with retry and discard. Check that older firmware hides the offline controls and disabling offline mode restores USB capture.

For firmware 1.8.0, enable offline recording and repeat the following on battery.

1. Tap to wake in Toggle mode. Verify no clip starts. Let the Stick sleep again, then hold through wake, say a numbered phrase after **Local** appears and release. Check for one synced transcript, including when the phone reconnects mid-phrase.
2. Start a live clip, speak a number, disable Bluetooth on the phone, wait for **Local**, then speak a second number and release. Reconnect and verify both numbers in one recovered transcript and no automatic delivery. Interrupt sync once and check for a single completed entry after retry.
3. Repeat near the 30-second limit and with a full queue. Verify an uninterrupted live stream can exceed 30 seconds and that disconnecting after that point never queues a truncated recording. With a pending clip and a 15-second screen timeout, verify standby waits at least a minute unless auto power off intervenes.

## Avatars

Open **Settings → Avatars** to choose a pixel art face. Sprout is the default, and Ember and Orbit are also included. You can draw a new face or copy an existing face as a template. Saved faces preview on the phone and sync when the Stick connects. Firmware 1.3.0 or later saves the selected face on the device.

Use **Import avatar JSON** to open a face from Files. To contribute a face to the repo, export it from the app or copy [Sprout](avatars/sprout.json) as a starting point. Put the finished file in [avatars](avatars/) with a unique filename. The iOS build loads that folder automatically. Use a name of up to 40 characters, one of `ice`, `mint`, `amber`, or `lavender`, and twelve rows of twelve characters. A `#` fills a pixel and a `.` leaves it empty. The format version is `1`.

## Optional assistant handoff

Pair and manage the [private self-hosted bridge](self-hosted/README.md) under **Settings → Private Dot bridge**. You can also copy a transcript and paste it into your Dot yourself.

## License

[MIT](LICENSE)
