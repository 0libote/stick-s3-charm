# Charm Link settings

[Back to setup](../README.md#build-your-charm) · [Battery standby](#battery-standby) · [Firmware updates](#software-versions) · [Voz](#voz-development-build)

## Button and display

- **Talk mode** controls the blue button. **Push to talk** records while held. **Toggle** starts on one tap and stops on the next. **Both** supports a quick tap to toggle and a hold to record until release. The Stick remembers the setting across restarts.
- **Power & standby → Auto power off** shuts down the Stick after a chosen idle time, once recording and transfer are done. It defaults to Never. Press the side power button to turn it back on.
- **Appearance → Display preview** lets you try Focus, Classic, and Minimal layouts, preview recording and transfer states, and choose when to show the battery percentage. Apply layout changes on a connected Stick. Use **Avatars** to choose or draw the face.
- **Display** lets you choose brightness and whether the face animates. The backlight dims halfway to the selected timeout. Before deep sleep, the blue button wakes the screen and still works for recording.
- **Green status light** can turn on while listening, sending to the phone, connected, or at 20% battery or less. You can combine conditions or leave all off. The Stick’s power controller handles the download-mode blink.
- The Stick stores these choices across reboots.

## Software versions

Charm Link requires **Stick firmware 1.8.0 or later**. Sync pending recordings with your existing app before upgrading. For an older Stick, follow the [USB setup instructions](../README.md#build-your-charm) before connecting with this build.

**Software versions** compares the installed app, connected firmware, and paired bridge with the versions published in [versions.json](../versions.json). **Check for updates** fetches that file and reads the bridge version using the phone’s existing credentials. If the repository is unavailable, the app shows the versions bundled with that build. Older bridges may show **Version unavailable**.

When a signed firmware release is available and the Stick supports Bluetooth updates, the app offers **Install firmware** here. Charge the Stick to at least 40%, finish recording, and keep Charm Link open nearby until it confirms the new version. App and bridge installation still use Xcode and the bridge’s deployment instructions.

## Diagnostics

**Diagnostics** keeps the last 100 timestamped stages on the phone and shows recording and audio-error counters since the Stick booted. Use **Share diagnostics** to export a report. It contains no transcripts, audio, or credentials.

The battery reading is a filtered voltage estimate that follows the pack's resting discharge curve instead of a straight-line voltage mapping, so the mid-charge plateau no longer reads about twenty points high. The Stick samples between recordings, ignores brief voltage swings, and avoids reporting a rise when it detects battery-only power. When the screen times out, the LCD sleeps and the default firmware can enter light sleep between Bluetooth events on battery.

## Battery diagnostics

Open **Settings → Diagnostics → Battery diagnostics** with firmware 1.8.2 or later. The app reads the Stick when it connects and refreshes every five seconds while this screen is open in the foreground. The last received report stays visible during sleep until you disconnect manually or close the app. Wake the Stick to include the latest sleep interval.

Unplug the Stick to start a session. The report shows the first and last battery readings, voltage, awake time and deep sleep. Reconnecting USB ends the session on the next idle sample. After 30 minutes, the app estimates the average percentage points lost per hour if the level has stayed flat or fallen. This is a voltage-based estimate. For a longer test, temporarily set **Auto power off** to **Never** and restore your preferred setting afterwards.

## Battery standby

Open **Settings → Power & standby** while connected. The default firmware supports both choices and keeps your saved settings.

- **Stay connected** keeps Bluetooth available while the screen is dark. For all-day phone access, try a 15-second screen timeout and set **Auto power off** to **Never**. The CPU can sleep between events and recording requests a faster connection.
- **Deep sleep** saves more battery by disconnecting Bluetooth. Tap the blue button to wake and reconnect, or hold to record if offline recording is enabled. Saved clips survive sleep. Pending clips get at least one idle minute to sync unless shutdown comes first.
- **Screen timeout → Never** keeps the display on and prevents standby. The backlight dims halfway through any timed setting.
- **Auto power off** shuts the Stick down completely. Its timer starts at the last activity, including time spent in standby. Choose a delay longer than the screen timeout to use standby first. Press the side power button to restart.

USB power, recording, transfers and firmware installation prevent automatic deep sleep. [Read battery diagnostics over USB](development.md#battery-standby).

## Voz development build

With Xcode 26 or later, run `xcodegen generate --spec project-voz.yml` from `ios` to build the optional Voz integration for iOS 18 and later.

On the phone, open **Settings → Transcription** to choose **Voz (Recommended)** for live dictation or tap **Test Apple Speech and Voz** to compare both engines. Settings shows progress during the roughly 337 MB first download. Once the test is ready, open the **Charm** tab and record within two minutes. Both engines show their results from the same recording, which stays out of the automatic delivery queue. The selected engine resumes for subsequent recordings. When selected, Voz by Desert Ant Labs also transcribes synced offline recordings. The standard project continues to use Apple Speech and supports iOS 17.
