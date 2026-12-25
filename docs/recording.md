# Recording with Charm

[First recording](../README.md#first-recording) · [Offline recording](#offline-recording) · [Recovery](#bluetooth-recovery) · [History](#transcript-history)

## Connected recording

With Bluetooth connected, Charm Link transcribes as you speak. Release the button to send the remaining audio. The 30-second offline limit doesn’t apply to connected streaming.

Choose **Push to talk**, **Toggle** or **Both** in [Settings](settings.md#button-and-display).

## Offline recording

The Stick can store **five clips of up to 30 seconds each** across restarts. Build the current app and firmware together.

> [!IMPORTANT]
> The Stick stores audio **without encryption**. Bluetooth access requires a key in the iPhone’s Keychain. Sync every clip and disable offline recording before changing phones or resetting pairing. Losing the key can leave clips inaccessible.

1. Connect the Stick. In Charm Link, open **Charm → Offline recordings → Enable offline recording**.
2. Move out of range or turn off Bluetooth. Wait for **Offline**, then record as usual. **Local** shows the time left.
3. Release or tap to finish. Wait for the saved count before switching off. If you see **Queue full**, sync before recording again.
4. Bring the Stick back in range and wake it. If you disconnected manually, tap **Connect Stick S3**. Keep Charm Link open for the first sync and allow speech recognition if prompted.

Charm Link checks each download, transcribes the oldest clip first and saves the text in **History** with the transcription time. The Stick deletes a clip once the app confirms the save, even if optional Dot delivery hasn’t succeeded.

| If this happens | What to do |
| --- | --- |
| Sync stops | Reconnect to resume. |
| Recognition fails or returns no text | The clip stays on the Stick. Choose **Retry sync** or confirm **Discard oldest recording** to delete it permanently. |
| You cleared History | Check the Stick separately. Clearing History leaves queued audio intact. |
| Offline recording is off | The current firmware shows **No phone** and won’t record while disconnected. Reconnect to Charm Link to record or enable offline recording. |

## Wake and record

Enable offline recording first. Wake recordings and recovered clips share the five offline slots and the same unencrypted storage.

On battery standby, hold the blue button until **Local** appears. The microphone starts after boot. Speak and release to save, even in Toggle mode. If the phone reconnects mid-recording, sync starts after the save.

A tap only wakes the Stick. With offline recording off, tap and wait for Bluetooth to reconnect before speaking.

## Bluetooth recovery

With offline recording enabled and a free slot, the Stick keeps a temporary copy of live audio in memory.

- **Disconnected within 30 seconds?** If **Local** appears, keep speaking. The 30 seconds include audio already streamed. Finish as usual and wait for **Saved** before powering off.
- **Reconnected?** With Charm Link 1.4.0 and firmware 1.9.0, a recovered clip replaces its matching partial entry after a successful save. It keeps the original date, favourite and custom tags. Older recordings without a shared ID may appear separately.
- **No free slot, offline mode off, storage unavailable or over 30 seconds?** Only a partial transcript may survive. Power loss before a save finishes can also lose the clip.

Recovered live clips and comparison tests stay out of automatic Dot delivery. Ordinary offline clips and wake recordings follow your delivery setting.

## Transcript history

History stores transcripts and their metadata on the phone. The first sentence supplies a short title. English keywords suggest tags such as Shopping and Reminder. Open an entry to edit its comma-separated tags, share through the Notes action in the share sheet, or add an undated reminder to your default list. The first reminder requires Reminders permission.

Search by words, tag or transcription engine, or open **History options** to filter by favourites or partial transcripts.

| Action | Gesture |
| --- | --- |
| Add or remove a favourite | Swipe right. |
| Delete one transcript | Swipe left and tap **Delete**. |
| Delete every transcript | Confirm **Clear all history**. This includes favourites and results outside the current filter. |

Deleting entries leaves the current Charm preview and queued or delivered messages unchanged.

### What does Partial mean?

Charm Link tries to retrieve missing packets while the Stick is connected. If transfer or transcription stops, or a new recording replaces one still being transcribed, the app saves any live text as **Partial**. These entries stay out of automatic Dot delivery. If recognition hadn’t produced any text, there may be nothing to recover.

## Audio formats

| Mode | Format |
| --- | --- |
| Bluetooth | 16 kHz mono IMA ADPCM at 64 kbps |
| Offline | 16 kHz mono IMA ADPCM on LittleFS in the existing 1.5 MiB partition. Only a blank partition is formatted. |
