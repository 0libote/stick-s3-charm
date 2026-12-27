# Development and releases

[Back to setup](../README.md#build-your-charm) · [Hardware checks](#hardware-checks) · [Signing and releases](#publishing-bluetooth-firmware-updates)

Run commands from the repository root.

## Development checks

GitHub Actions checks pull requests and pushes to `main`. It builds the Stick S3 firmware, packages a Bluetooth update with a disposable key, and builds the standard Charm Link iOS app without code signing. The bridge job type-checks, builds and tests the self-hosted bridge, and dry-runs the website bundle.

Run the host tests and bridge checks from the repository root with Clang, Swift, and Node.js 24 installed:

```sh
bash scripts/test-firmware.sh
bash scripts/test-ios.sh
npm ci --prefix self-hosted
npm test --prefix self-hosted
```

## Hardware checks

Use an iPhone and a Stick S3 to verify pairing, recording, Bluetooth firmware installation, and reconnect. Follow the [private Dot bridge setup](../self-hosted/README.md) for a live delivery check.

### Firmware compatibility

Connect a Stick running a version before 1.8.0. Verify that Charm Link prompts for a USB update and stops reconnecting. Flash the current firmware and reconnect. Verify that the phone reads the battery, can change the layout and receives audio. Repeat with an already paired Stick to check Bluetooth service discovery after upgrading.

### Recording

For a recording smoke test, use a different spoken number for each clip so you can spot gaps and duplicates.

1. Record a short clip and a clip longer than 30 seconds. Check the first and last words and verify one History entry per clip with a single engine selected.
2. After granting permissions, repeat with the app backgrounded and with the phone locked. Unlock and check History and Diagnostics.
3. With offline recording off, disconnect the Stick after live text appears, before releasing the button. Check for one partial entry and no automatic delivery. Reconnect, record again and check that the new entry contains only the new words.
4. Favourite an entry, relaunch, search for it, then delete it from the filtered list. Verify unrelated entries remain after a second relaunch. Test clearing history only with disposable transcripts.

### Offline sync

Record two distinct phrases with Bluetooth off. Reboot after both saves and check the count. Reconnect, interrupt the download, then reconnect again. Expect both phrases once in History and an empty queue. Repeat with five clips, verify that a sixth is refused, and test a silent clip with retry and discard. Disable offline recording, disconnect and try to record. Verify that the Stick shows **No phone**, the recording count stays unchanged and battery standby still works. Reconnect and verify live recording.

### Wake and recovery

Enable offline recording and repeat the following on battery.

1. Tap to wake in Toggle mode. Verify no clip starts. Let the Stick sleep again, then hold through wake, say a numbered phrase after **Local** appears and release. Check for one synced transcript, including when the phone reconnects mid-phrase.
2. Start a live clip, speak a number, disable Bluetooth on the phone, wait for **Local**, then speak a second number and release. Reconnect and verify both numbers in one recovered transcript and no automatic delivery. Favourite and tag the partial before reconnecting. Interrupt sync once and check for a single completed entry after retry with its original date, favourite and tags. Repeat with a second partial containing the same words and check that only the matching clip changes.
3. Repeat near the 30-second limit and with a full queue. Verify an uninterrupted live stream can exceed 30 seconds and that disconnecting after that point never queues a truncated recording. With a pending clip and a 15-second screen timeout, verify standby waits at least a minute unless auto power off intervenes.

### Avatar and reply checks

Enable animation. Look for gentle idle motion, a lift while charging, a lower pose at 20% on battery, movement while listening and a hop after transfer. Repeat with animation off. Check that unplugging restores the recording hint and that a full offline queue stays visible. For replies, follow the [private bridge test](../self-hosted/README.md#return-a-reply-to-charm) and confirm that mirroring is off until explicitly enabled.

### Battery standby

For a hardware check, choose **Deep sleep**, unplug USB, set a 15-second screen timeout and disable auto power off. With an empty queue, verify the display goes dark and Bluetooth disconnects after roughly 15 idle seconds. Wake after 30 minutes and note the battery percentage before attaching USB. Send `I` to read the last sleep duration in seconds (`sleep_s`) and battery millivolts before sleep and at startup (`sleep_mv`, `wake_mv`). `bt_sleep` shows `1/1` when the radio's modem sleep is configured and currently resting between Bluetooth events. Repeat with **Stay connected** selected at the same starting charge, brightness and workload. Compare battery percentage over several hours for a more useful estimate. The voltage readings are under different loads and do not measure current draw.

### Connected standby

Select **Stay connected**, set **Auto power off** to **Never** and the screen timeout to 15 seconds. With the phone connected and the screen dark, send `I` over USB. Check `linked=1`, `backlight=0` and the negotiated connection parameters. `interval_us` is the interval in microseconds, `latency` counts events the peripheral may skip, and `supervision_ms` is the link loss timeout in milliseconds. All three read zero when unavailable. The phone chooses the final timing. Check again during a long recording and after the transfer settles.

For a battery comparison, unplug after checking the link and leave the phone nearby with Diagnostics closed. After at least an hour, reconnect USB, wait five seconds and read `B`. Check that `asleep_s=0` and that awake time covers the test. Repeat with the same starting charge, phone and workload on both builds. Restore the previous settings afterwards.

### Default low-power build

Build with `pio run -d firmware`. The default `connected-sleep` target builds Arduino with ESP-IDF 4.4.7 and fetches the pinned LittleFS component. If you change [sdkconfig.defaults](../firmware/sdkconfig.defaults), move the generated `firmware/sdkconfig.connected-sleep` aside before rebuilding so its cached values do not override the defaults.

Use USB for the first test. Build both targets with `pio run -d firmware -e m5stack-sticks3 -e connected-sleep`. Check that the default and Arduino-only fallback builds produce identical partition tables with `cmp firmware/.pio/build/{m5stack-sticks3,connected-sleep}/partitions.bin` in Bash. To install, run `pio run -d firmware -t upload`. To go back, select `-e m5stack-sticks3` instead. Builds without the update public key need USB for the next installation.

On battery with the screen dark and Bluetooth linked, the loop releases its CPU lock for up to 150 ms at a time. Either button can interrupt the wait. ESP-IDF decides when the CPU can enter light sleep. The radio uses the main crystal and a default transmit level of +3 dBm instead of +9 dBm. Check range and reconnection with the phone in a pocket. PM1 I2C sleep stays disabled to keep voltage readings available after wake. Battery checks during these waits are spaced 15 seconds apart. Allow that long for USB detection.

For a ten-second bench test, send `T` over USB while the screen is dark and idle. USB may disappear briefly. Reopen the port and compare `P` before and after. Check `I` for link state on both sides of the test. This exercises the idle path even without a phone. It does not measure battery drain.

1. Follow the connected standby test above. Send `P` before unplugging and after reconnecting. Expect `ready=1`, increasing `waits` and a valid voltage reading in `I`. The mode statistics cover time since boot, including USB time. Waits and time in the light-sleep power management mode indicate opportunities for sleep. Neither measures current.
2. Verify short taps and holds on both buttons, the listening LED, continuous audio, offline recording and sync, settings changes, and reconnect after leaving Bluetooth range. Check the first word after wake. Verify the battery reading refreshes and automatic shutdown still works.
3. Compare battery-only sessions and range against the Arduino-only fallback. The `B` report counts light sleep as awake. Only deep sleep contributes to `asleep_s`.

### USB diagnostics

On firmware 1.8.1 or later, send uppercase `B` over USB at 115200 baud after reconnecting. Allow one idle polling interval (five seconds) for the Stick to detect USB. The reply describes the latest battery session. `active` is 1 until external power is detected. `awake_s` and `asleep_s` count awake and deep-sleep seconds separately. `start_mv`, `end_mv`, `start_pct` and `end_pct` are the first and last battery-only voltage readings and filtered percentages. A starting percentage of -1 means no session is available. Sampling pauses during recording and transfers, so short intervals may be missed. USB sleep tests are excluded.

The session survives deep sleep. Automatic shutdown saves one snapshot to flash, readable on the next USB boot. Starting another battery session replaces the in-memory readings. Manual power loss can discard an unsaved session. To estimate percentage points lost per hour, multiply the percentage drop by 3600 and divide by the sum of awake and asleep seconds. Use long runs under similar loads. These readings cannot establish battery capacity or current draw.

The USB serial interface also answers a single uppercase `I` at 115200 baud with firmware version, settings, battery level, link state, and the last backlight and LED output applied by the firmware. It also reports the raw battery estimate, CPU clock, radio modem-sleep state (`bt_sleep`), and ESP32 die temperature. The sensor measures the chip itself. `led_output=-1` means the power controller has not confirmed a write, and `0` and `1` report the requested output it accepted. The reply contains no audio or transcript. The reply includes battery-only status, standby eligibility from settings, the deep-sleep count, wake cause and battery millivolts. Sending uppercase `S` over USB while idle with the screen off runs an eight-second deep-sleep test. The serial port disappears and returns after the timer wakes the Stick. Reopen the port and send `I` to check the incremented sleep count and timer wake cause (`wake=4`).

## Publishing Bluetooth firmware updates

Use one maintainer-controlled P-256 signing key for the initial USB build and its subsequent updates. Keep the private key outside the checkout. Before building, create the ignored public-key header from its PEM public key.

```sh
openssl ecparam -name prime256v1 -genkey -noout -out /secure/path/stick-signing.pem
{
  printf 'constexpr char firmwareUpdatePublicKey[] = R"PEM(\n'
  openssl pkey -in /secure/path/stick-signing.pem -pubout
  printf ')PEM";\n'
} > firmware/src/firmware_update_key.h
```

Generate the key once. Use the same public-key header for later builds. Builds without the header do not expose Bluetooth firmware installation. USB-flash the first build with the public key and the project’s default two-slot partition table.

For each update, set `firmwareVersion` in [main.cpp](../firmware/src/main.cpp), build with PlatformIO, and sign the application image with the matching version. This example signs version 1.8.1.

```sh
pio run -d firmware
python3 firmware/tools/package_update.py \
  firmware/.pio/build/connected-sleep/firmware.bin 1.8.1 \
  /secure/path/stick-signing.pem /tmp/stick-s3.charmfw
```

Attach `stick-s3.charmfw` to the GitHub release tagged `firmware-v1.8.1`. Once the asset is available, set both `firmware` and `firmwareOTA` to `"1.8.1"` in [versions.json](../versions.json). On a physical Stick, verify that the phone reconnects and reports the new version, an interrupted transfer leaves the old version bootable, and the USB recovery path works.

When publishing an update, keep the component’s reported version, the iOS bundled baseline, and `versions.json` in sync.

## Contributing avatars

Use **Import avatar JSON** to open a face from Files. To contribute a face to the repo, export it from the app or copy [Sprout](../avatars/sprout.json) as a starting point. Put the finished file in [avatars](../avatars/) with a unique filename. The iOS build loads that folder automatically. Use a name of up to 40 characters, one of `ice`, `mint`, `amber`, or `lavender`, and twelve rows of twelve characters. A `#` fills a pixel and a `.` leaves it empty. The format version is `1`.

For a built-in animation, pair the avatar with a matching file in [avatars/motion](../avatars/motion/). Each step lasts 100 ms and contains the pose number (0 for the base art, 1–3 for alternate poses), then horizontal and vertical offsets in screen pixels. Run `python3 scripts/build-avatars.py` to refresh the firmware and website assets.

The Stick remembers the selected face across restarts.
