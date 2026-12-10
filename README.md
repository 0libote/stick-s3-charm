# Stick S3 Charm

A pocket companion inspired by Muse Charm, built with M5Stack Stick S3 firmware and a native iPhone controller called Charm Link.

The Stick shows a blinking, floating face with three demo moods. Tap the front button to cycle moods while the Stick is offline. Connect from Charm Link to change the mood from your phone and see when you press the Stick's button. The phone also previews the moods on its own.

Hold the blue front button until **Listening** appears, speak for up to five seconds, then release. The Stick plays the clip through its own speaker. This is a local audio test. The clip lives in memory and is overwritten by the next recording.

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

In Xcode, select your Apple account's team under **Signing & Capabilities** and select your iPhone as the Run destination. After installing the app, tap **Connect Stick S3** and allow Bluetooth access. Pick each mood and check that the face changes on the Stick. Press the Stick's front button and check that the app shows the press time. Disconnect and check that the button cycles moods again.

## ChatGPT dots

Ready, Working and Done are local demo moods. The Bluetooth prototype exchanges only mood and button values and uses an unbonded connection. It runs without Wi-Fi or a ChatGPT account. The [Dot bridge and push-to-talk design](docs/dot-bridge.md) covers blue-button voice requests, MCP Events to hand requests to the Dot, and MCP tools for face changes and notifications.

## License

[MIT](LICENSE)
