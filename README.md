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

In Xcode, select your Apple account's team under **Signing & Capabilities** and select your iPhone as the Run destination. After installing the app, tap **Connect Stick S3** once and select the charm in Apple’s accessory picker on iOS 18 or later. On iOS 17, allow Bluetooth access. Charm Link remembers the Stick and reconnects automatically unless you tap **Disconnect**. Pick each mood and check that the face changes on the Stick. Press the Stick's front button and check that the app shows the press time. Hold the button, say a phrase, and check that its transcript appears in the app. Allow Bluetooth pairing and Speech Recognition if prompted. Lock the iPhone and check that another recording still appears in Charm Link. Power-cycle the Stick to check that it reconnects without another tap. **Disconnect** pauses automatic reconnect. Short taps then cycle moods on the Stick.

## ChatGPT dots

Ready, Working and Done are local demo moods. The charm and iPhone can exchange moods, button events, and voice clips without Wi-Fi or a ChatGPT account. Voice audio uses an encrypted Bluetooth link and on-device speech recognition when supported for the iPhone’s language. The [Dot bridge and push-to-talk design](docs/dot-bridge.md) covers blue-button voice requests, MCP Events to hand requests to the Dot, and MCP tools for face changes and notifications.

## License

[MIT](LICENSE)
