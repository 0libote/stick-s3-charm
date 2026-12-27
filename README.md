# ![Pocket Charm — My StickS3 toolkit](assets/charm-banner.svg)

<p align="center">
  <a href="https://stick-s3-charm.0liman.workers.dev/">Website</a> ·
  <a href="#build-notes">Build notes</a> ·
  <a href="#avatars">Avatars</a> ·
  <a href="https://stick-s3-charm.0liman.workers.dev/docs">Documentation</a>
</p>

**Pocket Charm is my toolkit for the M5Stack StickS3 I carry.** It started with voice notes. I hold the blue button, say something before I forget it, then find the words on my iPhone.

[Charm Link](ios/) is where I set up the Stick. I can draw a [pixel face](#avatars), tune the [button and display](docs/settings.md), or send a note to an [iPhone Shortcut](docs/dot-bridge.md). With the optional [private bridge](self-hosted/README.md), I can read a Dot’s reply on the Stick.

Audio travels over Bluetooth. When the language supports on-device recognition, transcription runs on the iPhone. Recording and transcription need no Charm account, ChatGPT account or server.

<a id="build-your-charm"></a>

## Build notes

These are my setup notes for the firmware and iPhone app. The Stick still appears as **Stick S3 Charm** in the iOS accessory picker.

You’ll need an [M5Stack StickS3](https://docs.m5stack.com/en/core/StickS3), a USB data cable, an iPhone running iOS 17 or later, and a Mac with Python 3, Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen#installing). Charm Link is a development build you install from Xcode.

### Firmware

> [!IMPORTANT]
> This build of Charm Link requires **Stick firmware 1.8.0 or later**. If you’re upgrading, sync pending clips with your existing app first, then update the Stick over USB before installing Charm Link.
>
> Firmware 1.9.0 enables automatic partial replacement, avatar reactions and optional Dot replies on the Stick. Uploading replaces the app on the Stick. If you plan to publish Bluetooth updates, [set up signing](docs/development.md#publishing-bluetooth-firmware-updates) before building the firmware.

From the repository root, install PlatformIO and build the firmware.

```sh
python3 -m venv .venv
source .venv/bin/activate
python -m pip install -r firmware/requirements-build.txt
pio run -d firmware
```

Connect the Stick by USB. Hold the side power button for about two seconds and release when the green LED blinks. Run `pio device list`, then replace the example port below with the Stick’s [download-mode port](https://docs.m5stack.com/en/arduino/m5sticks3/program).

```sh
pio run -d firmware -t upload --upload-port /dev/cu.usbmodemYOURPORT
```

### iPhone controller

From the repository root, generate and open the Charm Link project.

```sh
cd ios
xcodegen generate
open CharmLink.xcodeproj
```

In Xcode, choose your team under **Signing & Capabilities**, select your iPhone and press **Run**.

### First recording

1. **Pair.** Open Charm Link and tap **Connect Stick S3**. On iOS 18 or later, pick your Stick from the list. On iOS 17, allow Bluetooth access.
2. **Speak.** Keep the app open. Hold the blue button until you see **Listening**, then speak. Allow speech recognition if prompted.
3. **Release.** Try **Copy** or **Share**. Open **History** to find the transcript again.

Charm Link reconnects automatically unless you tap **Disconnect**.

## Avatars

![The nine pixel faces, from left to right: Sprout, Bun, Echo, Ember, Inky, Miso, Orbit, Snap and Wisp](assets/charm-faces.svg)

Sprout greets you on first boot. Open **Settings → Avatars** to try another face, draw your own or copy one as a starting point. Tap a face to replay its animation. Saved faces sync when the Stick connects.

Turn on **Animate face** in **Display preview** and apply it to the Stick. On the latest development firmware, each face moves every six seconds while the screen is bright. Custom drawings get a little hop.

[Make and contribute a face](docs/development.md#contributing-avatars) · [Browse the artwork](avatars/)

## Guides

| I want to… | Start here |
| --- | --- |
| Record without my phone | [Offline recording](docs/recording.md#offline-recording) · Up to five 30-second clips, stored unencrypted on the Stick |
| Find a missing transcript | [Bluetooth recovery](docs/recording.md#bluetooth-recovery) · [History and partial transcripts](docs/recording.md#transcript-history) |
| Change the button or display | [Charm Link settings](docs/settings.md) · [Battery standby](docs/settings.md#battery-standby) |
| Compare Apple Speech and Voz | [Optional Voz build](docs/settings.md#voz-development-build) |
| Send transcripts to a Dot | [Private bridge setup](self-hosted/README.md) · Pair under **Settings → Private Dot bridge** |
| Update my Stick | [Install signed firmware](docs/settings.md#software-versions) |
| Work on Pocket Charm | [Tests, hardware checks and releases](docs/development.md) |

Inspired by Muse Charm · [MIT license](LICENSE)
