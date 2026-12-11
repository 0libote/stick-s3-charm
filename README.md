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

With Xcode 26 or later, run `xcodegen generate --spec project-voz.yml` from `ios` to build the optional Voz integration for iOS 18 and later. On the phone, open **Settings → Transcription** to choose **Voz (Recommended)** for live dictation or tap **Test Apple Speech and Voz** to compare both engines. Settings shows progress during the roughly 337 MB first download. Once the test is ready, open the **Charm** tab and record within two minutes. Both engines show their results from the same recording, which stays out of the automatic delivery queue. The selected engine resumes for subsequent recordings. The app uses Voz by Desert Ant Labs only for streaming recordings. The standard project continues to use Apple Speech and supports iOS 17.

## First recording

1. Open Charm Link, tap **Connect Stick S3**, and select your charm in Apple’s accessory picker on iOS 18 or later. On iOS 17, allow Bluetooth access. Charm Link remembers the Stick and reconnects until you tap **Disconnect**.
2. With Charm Link open for the first recording, hold the blue button until **Listening** appears, speak, then release. Allow Speech Recognition if prompted. With streaming firmware, the transcript appears in short segments while you speak. The Stick sends any remaining audio when you release the button. There is no five-second cutoff in Bluetooth streaming mode.
3. Read the transcript in Charm Link, use **Copy** to paste it somewhere yourself, or use **Share** to choose a destination from the iOS share sheet. Charm Link displays the latest transcript in memory. Copy or share it before recording another clip if you want to keep it.

With firmware 1.4.0 and an updated Charm Link, Bluetooth capture uses 16 kHz mono IMA ADPCM at the same 64 kbps audio payload rate. The app and Stick fall back to 8 kHz μ-law when paired with an older build. USB capture still uses PCM.

Local use needs no Charm account, ChatGPT account, MCP plugin, or server. Recording travels over Bluetooth, and transcription runs on the iPhone when on-device recognition is available for its language. For optional hands-free delivery to an existing Dot, see the [private self-hosted bridge](self-hosted/README.md).

## Settings

- **Talk mode** controls the blue button. **Push to talk** records while held. **Toggle** starts on one tap and stops on the next. **Both** supports a quick tap to toggle and a hold to record until release. The Stick remembers the setting across restarts.
- **Auto power off** shuts down the Stick after a chosen idle time, once recording and transfer are done. It defaults to Never. Press the side power button to turn it back on.
- **Appearance → Display preview** lets you try Focus, Classic, and Minimal layouts, preview recording and transfer states, and choose when to show the battery percentage. Apply layout changes on a connected Stick running firmware 1.5.0 or later. Use **Avatars** to choose or draw the face.
- **Display** lets you choose brightness, screen timeout, and whether the face animates. The backlight dims halfway to the selected timeout. The blue button wakes the screen and Bluetooth stays active.
- **Green status light** can turn on while listening, sending to the phone, connected, or at 20% battery or less. You can combine conditions or leave all off. The Stick’s power controller handles the download-mode blink.
- The Stick stores these choices across reboots. Firmware 1.2.0 adds the display and light controls. Older firmware still shows the Power saving switch.
- **Software versions** compares the installed app, connected firmware, and paired bridge with the versions published in [versions.json](versions.json). **Check for updates** fetches that file and reads the bridge version using the phone’s existing credentials. If the repository is unavailable, the app shows the versions bundled with that build. Older firmware and bridges may show **Version unavailable**. When a signed firmware release is available and the Stick supports Bluetooth updates, the app offers **Install firmware** here. Charge the Stick to at least 40%, finish recording, and keep Charm Link open nearby until it confirms the new version. A Stick running older firmware needs one USB flash to enable this feature. App and bridge installation still use Xcode and the bridge’s deployment instructions.
- **Diagnostics** keeps the last 100 timestamped stages on the phone and shows recording and audio-error counters since the Stick booted. Use **Share diagnostics** to export a report. It contains no transcripts, audio, or credentials.

When publishing an update, keep the component’s reported version, the iOS bundled baseline, and `versions.json` in sync.

The battery reading is a filtered voltage estimate. The Stick samples between recordings, ignores brief voltage swings, and avoids reporting a rise when it detects battery-only power. When the screen times out, the LCD sleeps and the CPU runs at 80 MHz until the next interaction. Bluetooth stays connected.

The USB serial interface also answers a single uppercase `I` at 115200 baud with firmware version, settings, battery level, link state, and the last backlight and LED output applied by the firmware. Firmware 1.2.3 also reports the raw battery estimate, CPU clock, and ESP32 die temperature. The sensor measures the chip itself. `led_output=-1` means the power controller has not confirmed a write, and `0` and `1` report the requested output it accepted. The reply contains no audio or transcript.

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

## Avatars

Open **Settings → Avatars** to choose Classic, Ember, Orbit, or Sprout. You can draw a new face or copy an existing face as a template. Saved faces preview on the phone and sync when the Stick connects. Firmware 1.3.0 or later saves the selected face on the device.

Use **Import avatar JSON** to open a face from Files. To contribute a face to the repo, export it from the app or copy [Sprout](avatars/sprout.json) as a starting point. Put the finished file in [avatars](avatars/) with a unique filename. The iOS build loads that folder automatically. Use a name of up to 40 characters, one of `ice`, `mint`, `amber`, or `lavender`, and twelve rows of twelve characters. A `#` fills a pixel and a `.` leaves it empty. The format version is `1`.

## Optional assistant handoff

Pair and manage the [private self-hosted bridge](self-hosted/README.md) under **Settings → Private Dot bridge**. You can also copy a transcript and paste it into your Dot yourself.

## License

[MIT](LICENSE)
