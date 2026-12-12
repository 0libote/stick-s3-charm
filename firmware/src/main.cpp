#include <Arduino.h>
#include <BLE2902.h>
#include <BLEDevice.h>
#include <BLESecurity.h>
#include <M5Unified.h>
#include <atomic>
#include <esp_heap_caps.h>
#include <esp_sleep.h>
#include <driver/rtc_io.h>
#include <mutex>
#include "device_settings.h"
#include "battery_estimate.h"
#include "capture.h"
#include <soc/rtc.h>
#include <esp_private/esp_clk.h>
#include "avatar.h"
#include "ima_adpcm.h"
#include "firmware_update.h"
#include <Preferences.h>
#include "offline_audio.h"

namespace {
constexpr char serviceId[] = "F6913070-39B1-4FA6-BDAC-160DEEDD2A01";
constexpr char compatibilitySettingsId[] = "F6913070-39B1-4FA6-BDAC-160DEEDD2A02";
constexpr char tapId[] = "F6913070-39B1-4FA6-BDAC-160DEEDD2A03";
constexpr char clipInfoId[] = "F6913070-39B1-4FA6-BDAC-160DEEDD2A04";
constexpr char clipDataId[] = "F6913070-39B1-4FA6-BDAC-160DEEDD2A05";
constexpr char settingsId[] = "F6913070-39B1-4FA6-BDAC-160DEEDD2A06";
constexpr char deviceInfoId[] = "F6913070-39B1-4FA6-BDAC-160DEEDD2A07";
constexpr char firmwareUpdateId[] = "F6913070-39B1-4FA6-BDAC-160DEEDD2A08";
constexpr char displayInfoId[] = "F6913070-39B1-4FA6-BDAC-160DEEDD2A09";
constexpr char offlineId[] = "F6913070-39B1-4FA6-BDAC-160DEEDD2A0A";
constexpr uint8_t firmwareVersion[] = {1, 8, 0};
enum TalkMode : uint8_t { PushToTalk, Toggle, Both };
charm::DeviceSettings deviceSettings = charm::DeviceSettings::fromLegacy(PushToTalk, true);
constexpr uint32_t noSettings = UINT32_MAX;
// Bits 6 and 7 of the talk-mode byte carry pending-write flags only.
constexpr uint32_t preserveDisplay = 1U << 6;
constexpr uint32_t preservePowerOff = 1U << 7;
std::atomic<uint32_t> pendingSettings{noSettings};
bool latchedRecording = false;
bool recordingStopped = false;
bool buttonAvailable = false;
charm::WakePress wakePress;
charm::RecoveryBuffer recovery;
std::atomic<uint32_t> disconnects{0};
uint32_t streamConnection = 0;
uint32_t savedAt = 0;
RTC_DATA_ATTR uint64_t sleepStartTicks = 0;
RTC_DATA_ATTR uint32_t sleepClockPeriod = 0;
RTC_DATA_ATTR int sleepVoltage = 0;
int wakeVoltage = 0;
uint32_t sleptSeconds = 0;
bool advertiseAfterWake = false;
bool standbyTest = false;
bool batteryOnly = false;
RTC_DATA_ATTR bool timedTest = false;
RTC_DATA_ATTR uint32_t standbyCount = 0;
constexpr gpio_num_t wakeButton = GPIO_NUM_11;
constexpr gpio_num_t backlightPin = GPIO_NUM_38;
uint32_t recordings = 0;
uint32_t audioErrors = 0;
Preferences preferences;
charm::Avatar avatar{charm::avatarCommand, 0};
charm::Avatar pendingAvatar{};
std::mutex avatarMutex;
BLECharacteristic *compatibilitySettings;
BLECharacteristic *deviceInfoCharacteristic;
BLECharacteristic *displayInfoCharacteristic;
constexpr size_t bleChunkBytes = 480;

constexpr uint16_t readyColor = 0xA6DF;
constexpr uint16_t background = 0x0863;
constexpr uint32_t transferIdleMs = 12000;
constexpr uint32_t sentDisplayMs = 1500;
constexpr uint32_t batteryPollMs = 5000;
constexpr uint32_t panelWakeMs = 120;
std::atomic<bool> linked{false};
std::atomic<bool> restartAdvertising{false};
BLECharacteristic *tapCharacteristic;
BLECharacteristic *clipInfoCharacteristic;
BLECharacteristic *clipDataCharacteristic;
BLE2902 *clipDataDescriptor;
M5Canvas frame(&M5.Display);
uint8_t tapCount = 0;
uint32_t tappedAt = 0;
bool hasTapped = false;
int batteryPercent = -1;
int rawBatteryPercent = -1;
charm::BatteryEstimate batteryEstimate;
int appliedLedState = -1;
int appliedBrightness = -1;

constexpr uint32_t holdToRecordMs = 300;
// Both formats use 160 bytes per 20 ms of audio.
constexpr uint32_t legacySampleRate = 8000;
constexpr uint32_t widebandSampleRate = 16000;
constexpr size_t chunkSamples = widebandSampleRate / 50;
constexpr size_t encodedChunkBytes = legacySampleRate / 50;
constexpr uint32_t requestWideband = widebandSampleRate; // Reserved generation 0.
std::atomic<bool> widebandRequested{false};
bool widebandRecording = false;
charm::ImaAdpcm encoder;
constexpr size_t ringBytes = bleChunkBytes * 200;
enum class AudioState { Idle, Recording, Error };
AudioState audioState = AudioState::Idle;
int16_t micChunks[2][chunkSamples];
unsigned micHead = 0;
unsigned micPending = 0;
constexpr uint32_t usbSampleRate = 18000;
constexpr size_t usbChunkSamples = usbSampleRate / 50;
constexpr size_t usbMaxSamples = usbSampleRate * 5;
int16_t *localClip = nullptr;
size_t localClipSamples = 0;
bool localRecording = false;
bool clipReadyForUsb = false;
bool sendingClip = false;
size_t usbBytesSent = 0;
uint32_t lastUsbWrite = 0;
bool holdingForAudio = false;
uint32_t pressedAt = 0;
uint32_t audioStateSince = 0;
uint8_t audioRing[ringBytes];
std::mutex clipMutex;
uint32_t clipGeneration = 0;
uint32_t publishedClipBytes = 0;
uint32_t streamState = 0; // 0 recording, 1 complete, 2 interrupted
uint32_t requestedGeneration = 0;
uint32_t requestedOffset = 0;
size_t bleBytesServed = 0;
uint32_t bleBytesNotified = 0;
uint32_t clipActivityAt = 0;

charm::FirmwareUpdate firmwareUpdate(firmwareVersion);
std::mutex firmwareUpdateMutex;
charm::OfflineAudio offline(firmwareUpdateMutex);

class FirmwareUpdateCallbacks : public BLECharacteristicCallbacks {
    void onRead(BLECharacteristic *characteristic) override {
        std::lock_guard<std::mutex> lock(firmwareUpdateMutex);
        uint8_t status = firmwareUpdate.status();
        characteristic->setValue(&status, 1);
    }

    void onWrite(BLECharacteristic *characteristic) override {
        const auto bytes = characteristic->getValue();
        std::lock_guard<std::mutex> lock(firmwareUpdateMutex);
        if (!linked) return;
        bool idle = audioState == AudioState::Idle && !sendingClip && !localRecording &&
            !holdingForAudio && !M5.BtnA.isPressed() && !M5.BtnB.isPressed();
        {
            std::lock_guard<std::mutex> clipLock(clipMutex);
            idle &= !(streamState == 1 && bleBytesServed < publishedClipBytes &&
                millis() - clipActivityAt < transferIdleMs);
        }
        firmwareUpdate.write(reinterpret_cast<const uint8_t *>(bytes.data()), bytes.size(), idle, batteryPercent);
    }
};
FirmwareUpdateCallbacks firmwareUpdateCallbacks;

class ConnectionCallbacks : public BLEServerCallbacks {
    void onConnect(BLEServer *) override { linked = true; }

    void onDisconnect(BLEServer *) override {
        ++disconnects;
        widebandRequested = false;
        linked = false;
        {
            std::lock_guard<std::mutex> lock(firmwareUpdateMutex);
            firmwareUpdate.disconnected();
            offline.disconnect();
        }
        restartAdvertising = true;
    }
};

class SettingsCallbacks : public BLECharacteristicCallbacks {
    void onRead(BLECharacteristic *characteristic) override {
        if (characteristic == compatibilitySettings) {
            characteristic->setValue(deviceInfoCharacteristic->getValue());
        }
    }

    void onWrite(BLECharacteristic *characteristic) override {
        const auto bytes = characteristic->getValue();
        if (characteristic == compatibilitySettings) {
            characteristic->setValue(deviceInfoCharacteristic->getValue());
        }
        if (bytes.size() == pendingAvatar.size()) {
            charm::Avatar candidate{};
            memcpy(candidate.data(), bytes.data(), candidate.size());
            if (charm::validAvatar(candidate)) {
                std::lock_guard<std::mutex> lock(avatarMutex);
                pendingAvatar = candidate;
            }
            return;
        }
        if (bytes.size() == 2 && static_cast<uint8_t>(bytes[0]) <= Both &&
            static_cast<uint8_t>(bytes[1]) <= 1) {
            pendingSettings = charm::DeviceSettings::fromLegacy(bytes[0], bytes[1] != 0).encode() | preservePowerOff | preserveDisplay;
        } else if (bytes.size() >= 4 && bytes.size() <= 6) {
            const uint8_t display = bytes.size() == 6 ? uint8_t(bytes[5]) : 0;
            if (display & ~15) return;
            const charm::DeviceSettings settings{uint8_t(bytes[0]), uint8_t(bytes[1]), uint8_t(bytes[2]),
                uint8_t(bytes[3]), bytes.size() >= 5 ? uint8_t(bytes[4]) : uint8_t(0),
                charm::DisplayLayout(display & 3), (display & 4) != 0, (display & 8) != 0};
            if (settings.valid()) pendingSettings = settings.encode() | (bytes.size() == 4 ? preservePowerOff : 0)
                | (bytes.size() < 6 ? preserveDisplay : 0);
        }
    }
};

SettingsCallbacks settingsCallbacks;

int sampleBattery() {
    rawBatteryPercent = M5.Power.getBatteryLevel();
    m5::M5PM1_Class::pwr_src_t source;
    batteryOnly = M5.getBoard() == m5::board_t::board_M5StickS3
        && M5.Power.M5pm1.getPowerSource(&source)
        && source == m5::M5PM1_Class::battery;
    return batteryEstimate.update(rawBatteryPercent, batteryOnly);
}

void publishDeviceInfo() {
    uint8_t info[] = {firmwareVersion[0], firmwareVersion[1], firmwareVersion[2],
        deviceSettings.talkMode, uint8_t(deviceSettings.timeout != 0), 0, 0, 0, 0, 0, 0, 0, 0,
        deviceSettings.brightness, deviceSettings.timeout, deviceSettings.flags,
        static_cast<uint8_t>(batteryPercent < 0 ? UINT8_MAX : batteryPercent), deviceSettings.powerOffTimeout, 0, 0};
    const uint16_t fingerprint = charm::avatarChecksum(avatar);
    info[18] = static_cast<uint8_t>(fingerprint);
    info[19] = static_cast<uint8_t>(fingerprint >> 8);
    memcpy(info + 5, &recordings, sizeof(recordings));
    memcpy(info + 9, &audioErrors, sizeof(audioErrors));
    deviceInfoCharacteristic->setValue(info, sizeof(info));
    compatibilitySettings->setValue(info, sizeof(info));
    info[3] |= deviceSettings.displayOptions() << 2;
    displayInfoCharacteristic->setValue(info, sizeof(info));
    if (linked) {
        displayInfoCharacteristic->notify();
        deviceInfoCharacteristic->notify();
        compatibilitySettings->notify();
    }
}

class ClipCallbacks : public BLECharacteristicCallbacks {
    void onWrite(BLECharacteristic *characteristic) override {
        const auto bytes = characteristic->getValue();
        std::lock_guard<std::mutex> lock(clipMutex);
        requestedGeneration = 0;
        if (bytes.size() != 2 * sizeof(uint32_t)) return;
        memcpy(&requestedGeneration, bytes.data(), sizeof(uint32_t));
        memcpy(&requestedOffset, bytes.data() + sizeof(uint32_t), sizeof(uint32_t));
        if (requestedGeneration == 0 && requestedOffset == requestWideband) widebandRequested = true;
    }

    void onRead(BLECharacteristic *characteristic) override {
        std::lock_guard<std::mutex> lock(clipMutex);
        if (!requestedGeneration || requestedGeneration != clipGeneration ||
            requestedOffset >= publishedClipBytes || requestedOffset % bleChunkBytes != 0 ||
            publishedClipBytes - requestedOffset > ringBytes || streamState == 2) {
            characteristic->setValue("");
            return;
        }
        const size_t length = min(bleChunkBytes, publishedClipBytes - requestedOffset);
        characteristic->setValue(audioRing + requestedOffset % ringBytes, length);
        bleBytesServed = max(bleBytesServed, requestedOffset + length);
        clipActivityAt = millis();
    }
};

ConnectionCallbacks connectionCallbacks;
ClipCallbacks clipCallbacks;

void tapButton(uint32_t now) {
    if (!linked) return;
    tappedAt = now;
    hasTapped = true;
    ++tapCount;
    tapCharacteristic->setValue(&tapCount, 1);
    tapCharacteristic->notify();
}

void updateUsb(uint32_t now) {
    constexpr size_t usbChunkBytes = 512;
    constexpr uint32_t usbTimeoutMs = 1000;

    if (!sendingClip && Serial.available()) {
        const int command = Serial.read();
        if (command == 'I') {
            Serial.printf("CHARM INFO %u.%u.%u talk=%u brightness=%u timeout=%u flags=%u "
                          "backlight=%d led_output=%d battery=%d linked=%u raw_battery=%d cpu_mhz=%u chip_c=%.1f shutdown=%u avatar_crc=%04x ble_audio_hz=%u recordings=%u audio_errors=%u battery_only=%u standby=%u sleeps=%u wake=%u mv=%d sleep_s=%u sleep_mv=%d wake_mv=%d\n",
                firmwareVersion[0], firmwareVersion[1], firmwareVersion[2], deviceSettings.talkMode,
                deviceSettings.brightness, deviceSettings.timeout, deviceSettings.flags,
                appliedBrightness, appliedLedState, batteryPercent, static_cast<unsigned>(linked.load()),
                rawBatteryPercent, static_cast<unsigned>(getCpuFrequencyMhz()), temperatureRead(), deviceSettings.powerOffTimeout,
                static_cast<unsigned>(charm::avatarChecksum(avatar)),
                static_cast<unsigned>(widebandRecording ? widebandSampleRate : legacySampleRate),
                static_cast<unsigned>(recordings), static_cast<unsigned>(audioErrors),
                unsigned(batteryOnly), unsigned(!deviceSettings.keepConnected && deviceSettings.timeout),
                unsigned(standbyCount), unsigned(esp_sleep_get_wakeup_cause()), int(M5.Power.getBatteryVoltage()),
                unsigned(sleptSeconds), sleepVoltage, wakeVoltage);
        } else if (command == 'S') {
            standbyTest = true;
        } else if (command == 'C') {
            if (!clipReadyForUsb) {
                Serial.println("CHARM WAIT");
            } else {
                Serial.printf("CHARM PCM %u\n", static_cast<unsigned>(localClipSamples));
                usbBytesSent = 0;
                lastUsbWrite = now;
                sendingClip = true;
            }
        }
    }
    if (!sendingClip) return;

    const size_t clipBytes = localClipSamples * sizeof(*localClip);
    const size_t bytesToWrite = min(usbChunkBytes, clipBytes - usbBytesSent);
    if (Serial.availableForWrite() >= static_cast<int>(bytesToWrite)) {
        const auto *bytes = reinterpret_cast<const uint8_t *>(localClip);
        const size_t written = Serial.write(bytes + usbBytesSent, bytesToWrite);
        usbBytesSent += written;
        if (written) lastUsbWrite = now;
    }
    if (usbBytesSent == clipBytes) {
        clipReadyForUsb = false;
        sendingClip = false;
    } else if (now - lastUsbWrite >= usbTimeoutMs) {
        sendingClip = false;
    }
}

uint8_t encodeSample(int16_t sample) {
    int magnitude = min(32635, abs(static_cast<int>(sample))) + 132;
    unsigned exponent = 0;
    for (int remaining = magnitude >> 8; remaining > 1; remaining >>= 1) ++exponent;
    return static_cast<uint8_t>(~((sample < 0 ? 128 : 0) | (exponent << 4) |
                                  ((magnitude >> (exponent + 3)) & 15)));
}

void announceAudio() {
    uint32_t info[4];
    {
        std::lock_guard<std::mutex> lock(clipMutex);
        info[0] = clipGeneration;
        info[1] = streamState == 0 ? publishedClipBytes / bleChunkBytes * bleChunkBytes : publishedClipBytes;
        info[2] = streamState;
        info[3] = widebandRecording ? widebandSampleRate : 0;
    }
    clipInfoCharacteristic->setValue(reinterpret_cast<uint8_t *>(info), info[3] ? sizeof(info) : 3 * sizeof(uint32_t));
    if (linked) clipInfoCharacteristic->notify();
}

void updateAudio(uint32_t now) {
    const auto wake = wakePress.waiting()
        ? wakePress.poll(!digitalRead(wakeButton), M5.BtnA.isPressed(), offline.enabled, now, holdToRecordMs)
        : charm::WakePress::Normal;
    if (wake == charm::WakePress::Wait) return;
    const bool wakeHold = wake == charm::WakePress::Record;
    if (wakeHold || M5.BtnA.wasPressed()) {
        pressedAt = now;
        std::lock_guard<std::mutex> lock(clipMutex);
        buttonAvailable = audioState == AudioState::Idle && !sendingClip &&
            !(streamState == 1 && bleBytesServed < publishedClipBytes && now - clipActivityAt < transferIdleMs);
        holdingForAudio = !buttonAvailable;
    }
    const bool released = M5.BtnA.wasReleased();
    const bool holdStart = deviceSettings.talkMode != Toggle && M5.BtnA.isPressed() && now - pressedAt >= holdToRecordMs;
    const bool toggleStart = deviceSettings.talkMode != PushToTalk && released;
    if (audioState == AudioState::Idle && buttonAvailable && !holdingForAudio && (wakeHold || holdStart || toggleStart)) {
        latchedRecording = toggleStart;
        recordingStopped = false;
        holdingForAudio = true;
        audioStateSince = now;
        streamConnection = disconnects.load();
        localRecording = !linked;
        savedAt = 0;
        clipReadyForUsb = false;
        localClipSamples = 0;
        const bool saveOffline = localRecording && offline.enabled;
        if ((saveOffline && (!offline.healthy || offline.full())) || (localRecording && !localClip) || !M5.Mic.begin()) {
            localRecording = false;
            audioState = AudioState::Error;
            ++audioErrors;
            publishDeviceInfo();
            return;
        }
        offline.recording = saveOffline;
        if (!localRecording) {
            std::lock_guard<std::mutex> lock(clipMutex);
            if (++clipGeneration == 0) ++clipGeneration;
            publishedClipBytes = 0;
            bleBytesServed = 0;
            bleBytesNotified = 0;
            clipActivityAt = now;
            streamState = 0;
            recovery.begin(offline.enabled && offline.healthy && !offline.full() ? localClip : nullptr,
                           charm::OfflineQueue::maxBytes * 2);
            widebandRecording = widebandRequested;
            encoder = {};
        }
        audioState = AudioState::Recording;
        ++recordings;
        publishDeviceInfo();
        if (!localRecording) announceAudio();
    }
    else if (released && audioState == AudioState::Recording) {
        recordingStopped = true;
    }
    if (released && !holdingForAudio) tapButton(now);
    const bool keepRecording = !recordingStopped && (latchedRecording || M5.BtnA.isPressed());
    if (audioState == AudioState::Error && now - audioStateSince >= sentDisplayMs) audioState = AudioState::Idle;
    if (audioState != AudioState::Recording) return;

    if (localRecording) {
        const size_t limit = offline.recording ? charm::OfflineQueue::maxBytes * 2 : usbMaxSamples;
        const auto rate = offline.recording ? widebandSampleRate : usbSampleRate;
        const auto samples = offline.recording ? chunkSamples : usbChunkSamples;
        if (keepRecording && localClipSamples < limit) {
            if (M5.Mic.isRecording() >= 2) return;
            if (M5.Mic.record(localClip + localClipSamples, samples, rate)) {
                localClipSamples += samples;
                return;
            }
            localClipSamples = 0;
        } else if (M5.Mic.isRecording()) {
            return;
        }
        M5.Mic.end();
        latchedRecording = false;
        clipReadyForUsb = !offline.recording && localClipSamples > 0;
        const bool saved = clipReadyForUsb || (offline.recording && localClipSamples && offline.save(localClip, localClipSamples));
        if (saved && offline.recording) savedAt = millis();
        offline.recording = false;
        localRecording = false;
        if (!saved) ++audioErrors;
        publishDeviceInfo();
        audioState = saved ? AudioState::Idle : AudioState::Error;
        audioStateSince = now;
        return;
    }

    // Keep the same microphone buffers and sample rate across a disconnect.
    // The phone polls the offline queue until this recording is committed.
    bool interrupted = false;
    if (!offline.recording && (!linked || streamConnection != disconnects.load())) {
        std::lock_guard<std::mutex> lock(clipMutex);
        streamState = 2;
        offline.recording = recovery.available() && offline.enabled && offline.healthy && !offline.full();
        interrupted = !offline.recording;
    }
    while (!interrupted && M5.Mic.isRecording() < micPending) {
        const auto &samples = micChunks[micHead];
        micHead = (micHead + 1) % 2;
        --micPending;
        if (!offline.recording || !recovery.full()) {
            recovery.append(samples, widebandRecording ? chunkSamples : encodedChunkBytes, widebandRecording);
        }
        if (offline.recording) {
            localClipSamples = recovery.size();
            continue;
        }
        std::lock_guard<std::mutex> lock(clipMutex);
        if (publishedClipBytes > UINT32_MAX - encodedChunkBytes ||
            publishedClipBytes - bleBytesServed + encodedChunkBytes > ringBytes) {
            interrupted = true;
        } else {
            for (size_t i = 0; i < encodedChunkBytes; ++i) {
                uint8_t encoded;
                if (widebandRecording) {
                    const auto low = encoder.encode(samples[2 * i]);
                    const auto high = encoder.encode(samples[2 * i + 1]);
                    encoded = low | (high << 4);
                } else {
                    encoded = encodeSample(samples[i]);
                }
                audioRing[publishedClipBytes % ringBytes] = encoded;
                ++publishedClipBytes;
            }
        }
    }

    if (!interrupted && keepRecording && !(offline.recording && recovery.full())) {
        while (micPending < 2) {
            if (!M5.Mic.record(micChunks[(micHead + micPending) % 2], widebandRecording ? chunkSamples : encodedChunkBytes,
                               widebandRecording ? widebandSampleRate : legacySampleRate)) {
                interrupted = true;
                break;
            }
            ++micPending;
        }
        if (!interrupted) {
            if (!offline.recording && now - audioStateSince >= 120) {
                audioStateSince = now;
                announceAudio();
            }
            return;
        }
    }
    if (!interrupted && micPending) return;

    M5.Mic.end();
    micPending = 0;
    if (offline.recording) {
        const bool saved = !interrupted && recovery.size() && offline.save(localClip, recovery.size(), true);
        offline.recording = latchedRecording = false;
        if (saved) savedAt = millis();
        else ++audioErrors;
        audioState = saved ? AudioState::Idle : AudioState::Error;
        audioStateSince = millis();
        publishDeviceInfo();
        return;
    }
    {
        std::lock_guard<std::mutex> lock(clipMutex);
        streamState = interrupted ? 2 : 1;
        clipActivityAt = now;
    }
    latchedRecording = false;
    if (interrupted) ++audioErrors;
    publishDeviceInfo();
    audioState = interrupted ? AudioState::Error : AudioState::Idle;
    audioStateSince = now;
    announceAudio();
}

void drawFace(uint32_t now) {
    frame.fillScreen(background);
    const bool phoneLinked = linked;
    const bool classic = deviceSettings.layout == charm::DisplayLayout::Classic;
    const bool animate = deviceSettings.flags & charm::animation;
    const uint16_t muted = 0xBDF7;
    const uint16_t mint = 0x7FF6;
    const uint16_t amber = 0xFD6E;
    const uint16_t red = 0xFC10;
    const int headerY = classic ? 26 : 15;

    frame.setTextSize(1);
    frame.setTextDatum(middle_left);
    frame.setTextColor(classic && phoneLinked ? mint : muted);
    frame.drawString(classic ? (phoneLinked ? "PHONE LINKED" : "CHARM") :
                     (phoneLinked ? "Linked" : "Offline"), classic ? 8 : 21, headerY);
    if (!classic) {
        if (phoneLinked) frame.fillCircle(13, headerY, 3, mint);
        else frame.drawCircle(13, headerY, 3, muted);
        frame.drawFastHLine(10, 28, 115, 0x29CA);
    }

    if (!deviceSettings.hideBattery || (batteryPercent >= 0 && batteryPercent <= 20)) {
        char batteryText[6] = "--%";
        if (batteryPercent >= 0) snprintf(batteryText, sizeof(batteryText), "%d%%", batteryPercent);
        frame.setTextDatum(middle_right);
        frame.setTextColor(batteryPercent >= 0 && batteryPercent <= 20 ? 0xFD0F : muted);
        frame.drawString(batteryText, classic ? 126 : 124, headerY);
    }
    frame.setTextDatum(middle_center);

    const char *label = "Ready";
    const bool recentTap = hasTapped && now - tappedAt < 1200;
    const char *hint = phoneLinked && recentTap ? "TAP SENT" :
        deviceSettings.talkMode == Toggle ? "TAP TO RECORD" : deviceSettings.talkMode == Both ? "TAP OR HOLD TO RECORD" : "HOLD TO RECORD";
    bool active = false;
    int progress = -1;
    uint16_t accent = readyColor;
    char transferText[14];
    switch (audioState) {
        case AudioState::Recording: {
            active = true;
            accent = red;
            if (offline.recording) {
                snprintf(transferText, sizeof(transferText), "Local %us", static_cast<unsigned>(30 - localClipSamples / widebandSampleRate));
                label = transferText;
                hint = latchedRecording ? "TAP TO SAVE" : "RELEASE TO SAVE";
                break;
            }
            label = "Listening";
            hint = latchedRecording ? "TAP TO SEND" : "RELEASE TO SEND";
            break;
        }
        case AudioState::Error:
            active = true;
            accent = red;
            label = classic ? "Audio error" : "Mic error";
            hint = "TRY AGAIN";
            if (offline.enabled && !phoneLinked) {
                label = offline.full() ? "Queue full" : "Save error";
                hint = "OPEN CHARM LINK";
            }
            break;
        case AudioState::Idle: {
            if (savedAt && millis() - savedAt < sentDisplayMs) {
                active = true;
                accent = mint;
                label = "Saved";
                hint = "ON STICK";
                break;
            }
            if (offline.enabled && !phoneLinked) {
                snprintf(transferText, sizeof(transferText), "Saved %u/5", offline.count());
                label = !offline.healthy ? "Save error" : offline.full() ? "Queue full" : offline.count() ? transferText : "Offline";
                if (!offline.healthy || offline.full()) hint = "OPEN CHARM LINK";
                break;
            }
            std::lock_guard<std::mutex> lock(clipMutex);
            if (!publishedClipBytes || streamState != 1) break;
            const auto elapsed = millis() - clipActivityAt;
            if (bleBytesServed == publishedClipBytes && elapsed < sentDisplayMs) {
                active = true;
                accent = mint;
                label = classic ? "Sent 100%" : "Sent";
                hint = "TO PHONE";
            } else if (phoneLinked && bleBytesServed < publishedClipBytes && elapsed < transferIdleMs) {
                const auto percentage = static_cast<unsigned>(100 * bleBytesServed / publishedClipBytes);
                snprintf(transferText, sizeof(transferText), "Sending %u%%", percentage);
                active = true;
                accent = amber;
                progress = static_cast<int>(percentage);
                label = classic ? transferText : "Sending";
                hint = "TO PHONE";
            } else if (!phoneLinked && elapsed < sentDisplayMs) {
                active = true;
                accent = amber;
                label = "No phone";
                hint = classic ? "CONNECT FOR VOICE" : "OPEN CHARM LINK";
            }
            break;
        }
    }
    if (!classic && !active && phoneLinked && recentTap) {
        active = true;
        accent = mint;
        label = "Tap sent";
        hint = deviceSettings.talkMode == Toggle ? "TAP TO RECORD" :
            deviceSettings.talkMode == Both ? "TAP OR HOLD TO RECORD" : "HOLD TO RECORD";
    }
    const bool compact = !classic && active;
    const int y = (classic ? 103 : compact ? 79 : 101)
        + (animate ? static_cast<int>(sin(now / 400.0f) * 4) : 0);
    if (deviceSettings.layout != charm::DisplayLayout::Minimal || !active) {
        if (charm::classicAvatar(avatar)) {
            const int radius = compact ? 27 : 38;
            const int eyeOffset = compact ? 9 : 13;
            const int eyeHeight = animate && now % 3200 < 130 ? 1 : compact ? 4 : 5;
            frame.drawCircle(67, y, radius + 7, readyColor);
            frame.fillCircle(67, y, radius, readyColor);
            frame.fillEllipse(67 - eyeOffset, y - 4, 3, eyeHeight, background);
            frame.fillEllipse(67 + eyeOffset, y - 4, 3, eyeHeight, background);
            frame.drawLine(61, y + 10, 67, y + 13, background);
            frame.drawLine(67, y + 13, 73, y + 10, background);
        } else {
            constexpr uint16_t palette[] = {readyColor, mint, amber, 0xD5FF};
            const int pixel = compact ? 5 : 7;
            for (unsigned i = 0; i < 144; ++i) {
                if (avatar[2 + i / 8] & (0x80 >> (i % 8))) {
                    frame.fillRect(67 + (int(i % 12) - 6) * pixel, y + (int(i / 12) - 6) * pixel,
                                   pixel, pixel, palette[avatar[1]]);
                }
            }
        }
    }
    const bool minimalActive = compact && deviceSettings.layout == charm::DisplayLayout::Minimal;
    if (!classic && audioState == AudioState::Recording) {
        frame.fillCircle(minimalActive ? 67 : 14, minimalActive ? 79 : 126, minimalActive ? 10 : 3, red);
    }
    frame.setTextSize(2);
    frame.setTextColor(classic ? readyColor : accent);
    frame.drawString(label, 67, classic ? 177 : compact ? 145 : 169);
    frame.setTextSize(1);
    if (!classic && progress >= 0) {
        frame.fillRect(13, 166, 109, 5, 0x29CA);
        frame.fillRect(13, 166, 109 * progress / 100, 5, accent);
        snprintf(transferText, sizeof(transferText), "%d%%", progress);
        frame.drawString(transferText, 67, 184);
    }
    if (!classic) frame.fillRect(8, 200, 119, 28, 0x1947);
    frame.setTextColor(classic ? muted : 0xEFBF);
    if (!classic && strcmp(hint, "TAP OR HOLD TO RECORD") == 0) {
        frame.drawString("TAP OR HOLD", 67, 209);
        frame.drawString("TO RECORD", 67, 220);
    } else {
        frame.drawString(hint, 67, 214);
    }
    frame.pushSprite(0, 0);
}

void enterStandby(std::unique_lock<std::mutex> &lock, uint64_t timerUs, bool test) {
    if (esp_sleep_enable_ext1_wakeup(1ULL << wakeButton, ESP_EXT1_WAKEUP_ANY_LOW) != ESP_OK) return;
    if (timerUs && esp_sleep_enable_timer_wakeup(timerUs) != ESP_OK) {
        esp_sleep_disable_wakeup_source(ESP_SLEEP_WAKEUP_EXT1);
        return;
    }

    // Stop accepting writes before releasing the lock used by disconnect callbacks.
    linked = false;
    lock.unlock();
    BLEDevice::deinit(false);
    M5.Power.M5pm1.setLedEnLevel(false);
    M5.Power.setExtOutput(false);
    M5.Display.sleep();
    M5.Display.waitDisplay();
    pinMode(backlightPin, OUTPUT);
    digitalWrite(backlightPin, LOW);
    gpio_hold_en(backlightPin);
    gpio_deep_sleep_hold_en();
    sleepVoltage = M5.Power.getBatteryVoltage();
    // The RTC slow clock continues across deep sleep even when wall time resets.
    sleepClockPeriod = esp_clk_slowclk_cal_get();
    sleepStartTicks = rtc_time_get();
    timedTest = test;
    ++standbyCount;
    esp_deep_sleep_start();
}
}

void setup() {
    const auto wake = esp_sleep_get_wakeup_cause();
    if (wake == ESP_SLEEP_WAKEUP_EXT1 || wake == ESP_SLEEP_WAKEUP_TIMER) {
        gpio_deep_sleep_hold_dis();
        gpio_hold_dis(backlightPin);
        rtc_gpio_deinit(wakeButton);
        if (wake == ESP_SLEEP_WAKEUP_EXT1) wakePress.arm();
        const uint64_t ticks = rtc_time_get() - sleepStartTicks;
        sleptSeconds = rtc_time_slowclk_to_us(ticks, sleepClockPeriod) / 1000000ULL;
    }
    auto config = M5.config();
    config.internal_spk = false;
    config.internal_imu = false;
    M5.begin(config);
    setCpuFrequencyMhz(160);
    batteryPercent = sampleBattery();
    wakeVoltage = M5.Power.getBatteryVoltage();
    if (wake == ESP_SLEEP_WAKEUP_TIMER && !timedTest && batteryOnly && digitalRead(wakeButton)) {
        M5.Power.powerOff();
    }
    timedTest = false;
    Serial.setTxBufferSize(1024);
    Serial.begin(115200);
    Serial.setTxTimeoutMs(20);
    localClip = static_cast<int16_t *>(heap_caps_malloc(
        charm::OfflineQueue::maxBytes * 2 * sizeof(int16_t), MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT));
    M5.Display.setRotation(0);
    if (preferences.begin("charm", false)) {
        offline.begin(preferences);
        charm::Avatar savedAvatar{};
        if (preferences.isKey("avatar") && preferences.getBytes("avatar", savedAvatar.data(), savedAvatar.size()) == savedAvatar.size()
            && charm::validAvatar(savedAvatar)) {
            avatar = savedAvatar;
        }
        const auto legacy = charm::DeviceSettings::fromLegacy(
            min(static_cast<uint8_t>(Both), preferences.getUChar("talk", PushToTalk)),
            preferences.getBool("save", true));
        const auto saved = charm::DeviceSettings::decode(preferences.getUInt("device", legacy.encode()));
        deviceSettings = saved.valid() ? saved : legacy;
    }
    M5.Display.setBrightness(deviceSettings.brightness);
    const bool displayReady = frame.createSprite(M5.Display.width(), M5.Display.height()) != nullptr;

    BLEDevice::init("Charm");
    BLEDevice::setMTU(512);
    BLESecurity audioSecurity;
    audioSecurity.setAuthenticationMode(ESP_LE_AUTH_BOND);
    audioSecurity.setCapability(ESP_IO_CAP_NONE);
    audioSecurity.setInitEncryptionKey(ESP_BLE_ENC_KEY_MASK | ESP_BLE_ID_KEY_MASK);
    auto *server = BLEDevice::createServer();
    server->setCallbacks(&connectionCallbacks);
    auto *service = server->createService(BLEUUID(serviceId), 38);
    compatibilitySettings = service->createCharacteristic(
        compatibilitySettingsId, BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_WRITE |
            BLECharacteristic::PROPERTY_NOTIFY);
    // The older characteristic UUID is already cached by phones paired before settings were added.
    compatibilitySettings->setAccessPermissions(ESP_GATT_PERM_READ | ESP_GATT_PERM_WRITE_ENCRYPTED);
    compatibilitySettings->setCallbacks(&settingsCallbacks);
    compatibilitySettings->addDescriptor(new BLE2902());
    tapCharacteristic = service->createCharacteristic(tapId, BLECharacteristic::PROPERTY_NOTIFY);
    tapCharacteristic->addDescriptor(new BLE2902());
    clipInfoCharacteristic = service->createCharacteristic(clipInfoId, BLECharacteristic::PROPERTY_NOTIFY);
    clipInfoCharacteristic->addDescriptor(new BLE2902());
    clipDataCharacteristic = service->createCharacteristic(
        clipDataId, BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_WRITE |
            BLECharacteristic::PROPERTY_NOTIFY);
    clipDataCharacteristic->setAccessPermissions(ESP_GATT_PERM_READ_ENCRYPTED | ESP_GATT_PERM_WRITE_ENCRYPTED);
    clipDataCharacteristic->setCallbacks(&clipCallbacks);
    clipDataDescriptor = new BLE2902();
    clipDataCharacteristic->addDescriptor(clipDataDescriptor);
    auto *settingsCharacteristic = service->createCharacteristic(settingsId, BLECharacteristic::PROPERTY_WRITE);
    settingsCharacteristic->setAccessPermissions(ESP_GATT_PERM_WRITE_ENCRYPTED);
    settingsCharacteristic->setCallbacks(&settingsCallbacks);
    deviceInfoCharacteristic = service->createCharacteristic(
        deviceInfoId, BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_NOTIFY);
    deviceInfoCharacteristic->addDescriptor(new BLE2902());
    if (firmwareUpdate.available()) {
        auto *update = service->createCharacteristic(firmwareUpdateId,
            BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_WRITE);
        update->setAccessPermissions(ESP_GATT_PERM_READ_ENCRYPTED | ESP_GATT_PERM_WRITE_ENCRYPTED);
        update->setCallbacks(&firmwareUpdateCallbacks);
    }
    displayInfoCharacteristic = service->createCharacteristic(
        displayInfoId, BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_NOTIFY);
    displayInfoCharacteristic->addDescriptor(new BLE2902());
    publishDeviceInfo();
    auto *offlineControl = service->createCharacteristic(offlineId, BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_WRITE);
    offlineControl->setAccessPermissions(ESP_GATT_PERM_READ_ENCRYPTED | ESP_GATT_PERM_WRITE_ENCRYPTED);
    offlineControl->setCallbacks(&offline);
    service->start();

    auto *advertising = BLEDevice::getAdvertising();
    advertising->addServiceUUID(serviceId);
    advertising->setScanResponse(true);
    esp_ota_img_states_t state;
    if (esp_ota_get_state_partition(esp_ota_get_running_partition(), &state) == ESP_OK &&
        state == ESP_OTA_IMG_PENDING_VERIFY) {
        if (displayReady && M5.getBoard() == m5::board_t::board_M5StickS3 && service->getHandle() != 0xffff) {
            esp_ota_mark_app_valid_cancel_rollback();
        } else {
            esp_ota_mark_app_invalid_rollback_and_reboot();
        }
    }
    // Resolve a held wake before a fast reconnect can select a live stream
    // whose notification subscriptions are not ready yet.
    advertiseAfterWake = wakePress.waiting() && offline.enabled;
    if (!advertiseAfterWake) advertising->start();
}

void pumpClipNotifications(uint32_t now) {
    if (!linked || !clipDataCharacteristic || !clipDataDescriptor || !clipDataDescriptor->getNotifications()) return;
    uint8_t packet[8 + bleChunkBytes];
    for (int burst = 0; burst < 4; ++burst) {
        size_t length = 0;
        {
            std::lock_guard<std::mutex> lock(clipMutex);
            if (!clipGeneration || streamState == 2 || bleBytesNotified >= publishedClipBytes ||
                publishedClipBytes - bleBytesNotified > ringBytes) {
                return;
            }
            const size_t available = publishedClipBytes - bleBytesNotified;
            if (streamState == 0 && available < bleChunkBytes) return;
            length = min(bleChunkBytes, available);
            memcpy(packet, &clipGeneration, sizeof(uint32_t));
            memcpy(packet + sizeof(uint32_t), &bleBytesNotified, sizeof(uint32_t));
            for (size_t i = 0; i < length; ++i) {
                packet[8 + i] = audioRing[(bleBytesNotified + i) % ringBytes];
            }
            bleBytesNotified += length;
            bleBytesServed = max(bleBytesServed, static_cast<size_t>(bleBytesNotified));
            clipActivityAt = now;
        }
        clipDataCharacteristic->setValue(packet, 8 + length);
        clipDataCharacteristic->notify();
    }
}

void loop() {
    if (restartAdvertising.exchange(false)) BLEDevice::startAdvertising();
    std::unique_lock<std::mutex> updateLock(firmwareUpdateMutex);
    M5.update();

    const uint32_t now = millis();
    static uint32_t lastActivity = now;
    if (firmwareUpdate.tick(linked, now)) {
        lastActivity = now;
        updateLock.unlock();
        delay(10);
        return;
    }
    updateAudio(now);
    if (advertiseAfterWake && !wakePress.waiting()) {
        advertiseAfterWake = false;
        BLEDevice::startAdvertising();
    }
    pumpClipNotifications(now);
    updateUsb(now);

    const bool buttonActivity = M5.BtnA.isPressed() || M5.BtnA.wasReleased()
        || M5.BtnB.isPressed() || M5.BtnB.wasReleased();
    bool settingsChanged = false;
    if (audioState == AudioState::Idle && !buttonActivity) {
        charm::Avatar nextAvatar{};
        {
            std::lock_guard<std::mutex> lock(avatarMutex);
            nextAvatar.swap(pendingAvatar);
        }
        if (nextAvatar[0] == charm::avatarCommand) {
            if (nextAvatar != avatar &&
                preferences.putBytes("avatar", nextAvatar.data(), nextAvatar.size()) == nextAvatar.size()) {
                avatar = nextAvatar;
                settingsChanged = true;
            }
            publishDeviceInfo();
        }
        const uint32_t settings = pendingSettings.exchange(noSettings);
        if (settings != noSettings) {
            auto next = charm::DeviceSettings::decode(settings & ~(preservePowerOff | preserveDisplay));
            if (settings & preserveDisplay) {
                next.layout = deviceSettings.layout;
                next.hideBattery = deviceSettings.hideBattery;
                next.keepConnected = deviceSettings.keepConnected;
            }
            if (settings & preservePowerOff) next.powerOffTimeout = deviceSettings.powerOffTimeout;
            const uint32_t encoded = next.encode();
            if (encoded != deviceSettings.encode() && preferences.putUInt("device", encoded) == sizeof(encoded)) {
                deviceSettings = next;
                settingsChanged = true;
            }
            publishDeviceInfo();
        }
    }

    bool transferring = sendingClip || (linked && offline.activity && now - offline.activity < transferIdleMs);
    {
        std::lock_guard<std::mutex> lock(clipMutex);
        transferring |= linked && streamState == 1 && bleBytesServed < publishedClipBytes
            && now - clipActivityAt < transferIdleMs;
    }

    if (M5.getBoard() == m5::board_t::board_M5StickS3) {
        static uint32_t lastLedAttempt = now - 250;
        const bool light = deviceSettings.statusLight(
            audioState == AudioState::Recording, transferring, linked, batteryPercent);
        if (light != appliedLedState && now - lastLedAttempt >= 250) {
            lastLedAttempt = now;
            if (M5.Power.M5pm1.setLedEnLevel(light)) appliedLedState = light;
        }
    }

    if (buttonActivity || settingsChanged || transferring || audioState != AudioState::Idle ||
        now - audioStateSince < sentDisplayMs) {
        lastActivity = now;
    }
    const uint32_t inactiveFor = now - lastActivity;
    if (deviceSettings.shouldPowerOff(inactiveFor)) {
        lastActivity = now;
        M5.Power.powerOff();
    }
    const uint8_t brightness = deviceSettings.screenBrightness(inactiveFor);
    static uint32_t lastBatteryPoll = 0;
    if (audioState == AudioState::Idle && !transferring && now - lastBatteryPoll >= batteryPollMs) {
        lastBatteryPoll = now;
        const int level = sampleBattery();
        if (level != batteryPercent) {
            batteryPercent = level;
            publishDeviceInfo();
        }
    }

    const bool idle = brightness == 0 && !buttonActivity && audioState == AudioState::Idle && !transferring;
    const bool test = standbyTest;
    standbyTest = false;
    if (idle && !clipReadyForUsb && M5.getBoard() == m5::board_t::board_M5StickS3 &&
        (test || deviceSettings.shouldStandby(inactiveFor, batteryOnly, offline.count() != 0))) {
        // Recheck the power source in case USB was attached between battery samples.
        m5::M5PM1_Class::pwr_src_t source;
        if (M5.Power.M5pm1.getPowerSource(&source) &&
            (test ? (source & m5::M5PM1_Class::vin) != 0 : source == m5::M5PM1_Class::battery)) {
            enterStandby(updateLock, test ? 8000000ULL : deviceSettings.shutdownDelayUs(inactiveFor), test);
        }
    }
    const uint32_t targetCpuMHz = idle ? 80 : 160;
    if (getCpuFrequencyMhz() != targetCpuMHz) setCpuFrequencyMhz(targetCpuMHz);

    static uint32_t panelWokeAt = 0;
    const bool brightnessChanged = brightness != appliedBrightness;
    if (brightnessChanged) {
        if (!brightness) M5.Display.sleep();
        else {
            if (appliedBrightness == 0) {
                M5.Display.wakeup();
                panelWokeAt = now;
            }
            M5.Display.setBrightness(brightness);
        }
        appliedBrightness = brightness;
    }
    static uint32_t lastFrame = 0;
    const bool dimmed = brightness < deviceSettings.brightness;
    const uint32_t frameInterval = (deviceSettings.flags & charm::animation) && !dimmed ? 66 : 250;
    if (brightness && now - panelWokeAt >= panelWakeMs &&
        (brightnessChanged || lastFrame < panelWokeAt || now - lastFrame >= frameInterval)) {
        lastFrame = now;
        drawFace(now);
    }
    updateLock.unlock();
    delay(idle ? 20 : audioState == AudioState::Idle && !transferring ? 12 : 5);
}
