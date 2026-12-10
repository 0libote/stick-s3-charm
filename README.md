# Stick S3 Charm

A pocket companion inspired by Muse Charm, built with M5Stack Stick S3 firmware and a native iPhone controller called Charm Link.

The Stick shows a blinking, floating face with three demo moods. Tap the front button to cycle moods while the Stick is offline. Connect from Charm Link to change the mood from your phone and see when you press the Stick's button. The phone also previews the moods on its own.

With the phone linked, hold the blue front button until **Listening** appears, speak for up to five seconds, then release. The Stick shows the Bluetooth transfer percentage while Charm Link receives the recording for on-device transcription. The clip lives in memory and is overwritten by the next recording. The Stick shows its battery percentage in the top-right corner.

## Firmware

Install PlatformIO Core, then build from the repository root.

```sh
pio run -d firmware
```

Uploading replaces the application currently on the Stick. When you're ready, hold its side power button for about two seconds, release when the green LED blinks, and check which serial port it exposes in download mode.

```sh
pio device list
pio run -d firmware -t upload --upload-port /dev/cu.usbmodemYOURPORT
```

The hardware and download procedure are documented by [M5Stack](https://docs.m5stack.com/en/arduino/m5sticks3/program).

## iPhone controller

Generate the Xcode project with XcodeGen, then open it.

```sh
cd ios
xcodegen generate
open CharmLink.xcodeproj
```

In Xcode, select your Apple account’s team under **Signing & Capabilities** and run Charm Link on your iPhone. This repository currently provides the iPhone app as a development build.

## First recording

1. Open Charm Link, tap **Connect Stick S3**, and select your charm in Apple’s accessory picker on iOS 18 or later. On iOS 17, allow Bluetooth access. Charm Link remembers the Stick and reconnects until you tap **Disconnect**.
2. With Charm Link open for the first recording, hold the blue button until **Listening** appears, speak, then release. Allow Speech Recognition if prompted. With streaming firmware, the transcript appears in short segments while you speak. The Stick sends any remaining audio when you release the button. There is no five-second cutoff in Bluetooth streaming mode.
3. Read the transcript in Charm Link, use **Copy** to paste it somewhere yourself, or use **Share** to choose a destination from the iOS share sheet. Charm Link displays the latest transcript in memory. Copy or share it before recording another clip if you want to keep it.

Local use needs no Charm account, ChatGPT account, MCP plugin, or server. Recording travels over Bluetooth, and transcription runs on the iPhone when on-device recognition is available for its language. Ready, Working and Done are local demo moods. For optional hands-free delivery to an existing Dot, see the [private self-hosted bridge](self-hosted/README.md).

## Optional assistant handoff

To use your Dot, copy the transcript, open the Dot tab in the ChatGPT iPhone app, and paste it into the conversation. Review the message before sending. The [private Dot beta](docs/dot-bridge.md) describes the separate MCP Events experiment and its current blocker. Sharing a transcript from Charm Link does not report delivery to an assistant.

## License

[MIT](LICENSE)
