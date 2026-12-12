# Charm Link settings

[Back to setup](../README.md#build-your-charm) · [Battery standby](#battery-standby) · [Firmware updates](#software-versions) · [Voz](#voz-development-build)

## Button and display

- **Talk mode** controls the blue button. **Push to talk** records while held. **Toggle** starts on one tap and stops on the next. **Both** supports a quick tap to toggle and a hold to record until release. The Stick remembers the setting across restarts.
- **Auto power off** shuts down the Stick after a chosen idle time, once recording and transfer are done. It defaults to Never. Press the side power button to turn it back on.
- **Appearance → Display preview** lets you try Focus, Classic, and Minimal layouts, preview recording and transfer states, and choose when to show the battery percentage. Apply layout changes on a connected Stick running firmware 1.5.0 or later. Use **Avatars** to choose or draw the face.
- **Display** lets you choose brightness, screen timeout, and whether the face animates. The backlight dims halfway to the selected timeout. Before deep sleep, the blue button wakes the screen and still works for recording.
- **Green status light** can turn on while listening, sending to the phone, connected, or at 20% battery or less. You can combine conditions or leave all off. The Stick’s power controller handles the download-mode blink.
- The Stick stores these choices across reboots. Firmware 1.2.0 adds the display and light controls. Older firmware still shows the Power saving switch.

## Software versions

**Software versions** compares the installed app, connected firmware, and paired bridge with the versions published in [versions.json](../versions.json). **Check for updates** fetches that file and reads the bridge version using the phone’s existing credentials. If the repository is unavailable, the app shows the versions bundled with that build. Older firmware and bridges may show **Version unavailable**.

When a signed firmware release is available and the Stick supports Bluetooth updates, the app offers **Install firmware** here. Charge the Stick to at least 40%, finish recording, and keep Charm Link open nearby until it confirms the new version. A Stick running older firmware needs one USB flash to enable this feature. App and bridge installation still use Xcode and the bridge’s deployment instructions.

## Diagnostics

**Diagnostics** keeps the last 100 timestamped stages on the phone and shows recording and audio-error counters since the Stick booted. Use **Share diagnostics** to export a report. It contains no transcripts, audio, or credentials.

The battery reading is a filtered voltage estimate. The Stick samples between recordings, ignores brief voltage swings, and avoids reporting a rise when it detects battery-only power. When the screen times out, the LCD sleeps and the CPU drops to 80 MHz with Bluetooth connected.

## Battery standby

Firmware 1.8.0 enters deep sleep on battery when the idle screen turns off. With pending clips, it waits for at least one idle minute to allow sync. Firmware 1.7.0 always uses that one-minute minimum. The animated face refreshes less often while dimmed on 1.8.0. Bluetooth disconnects and the green LED and external 5 V output turn off. Tap the blue button to wake and reconnect, or hold to record with offline recording enabled on 1.8.0. Offline clips already saved in flash survive sleep. If you return to Bluetooth range while the Stick is asleep, wake it to start sync.

- To keep blue-button wake available indefinitely, set **Auto power off** to **Never**. Otherwise the original shutdown deadline still applies, measured from the last activity. After shutdown use the side power button.
- For continuous Bluetooth, enable **Settings → Display → Keep Bluetooth awake**. Setting the screen timeout to **Never** also prevents deep sleep.
- USB power, a recording in progress, active transfers, firmware installation and an unread USB clip prevent automatic deep sleep. Auto power off is separate.

## Voz development build

With Xcode 26 or later, run `xcodegen generate --spec project-voz.yml` from `ios` to build the optional Voz integration for iOS 18 and later.

On the phone, open **Settings → Transcription** to choose **Voz (Recommended)** for live dictation or tap **Test Apple Speech and Voz** to compare both engines. Settings shows progress during the roughly 337 MB first download. Once the test is ready, open the **Charm** tab and record within two minutes. Both engines show their results from the same recording, which stays out of the automatic delivery queue. The selected engine resumes for subsequent recordings. When selected, Voz by Desert Ant Labs also transcribes synced offline recordings. The standard project continues to use Apple Speech and supports iOS 17.
