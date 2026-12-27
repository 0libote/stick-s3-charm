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
#include "avatar_motion.h"
#include "ima_adpcm.h"
#include "firmware_update.h"
#include <Preferences.h>
#include "offline_audio.h"
#include "connected_sleep.h"

namespace {
constexpr char serviceId[] = "F6913070-39B1-4FA6-BDAC-160DEEDD2A01";
constexpr char tapId[] = "F6913070-39B1-4FA6-BDAC-160DEEDD2A03";
constexpr char clipInfoId[] = "F6913070-39B1-4FA6-BDAC-160DEEDD2A04";
constexpr char clipDataId[] = "F6913070-39B1-4FA6-BDAC-160DEEDD2A05";
constexpr char settingsId[] = "F6913070-39B1-4FA6-BDAC-160DEEDD2A06";
constexpr char firmwareUpdateId[] = "F6913070-39B1-4FA6-BDAC-160DEEDD2A08";
constexpr char displayInfoId[] = "F6913070-39B1-4FA6-BDAC-160DEEDD2A09";
constexpr char offlineId[] = "F6913070-39B1-4FA6-BDAC-160DEEDD2A0A";
constexpr uint8_t firmwareVersion[] = {1, 9, 0};
enum TalkMode : uint8_t { PushToTalk, Toggle, Both };
charm::DeviceSettings deviceSettings = charm::DeviceSettings::fromLegacy(PushToTalk, true);
constexpr uint32_t noSettings = UINT32_MAX;
std::atomic<uint32_t> pendingSettings{noSettings};
bool latchedRecording = false;
bool recordingStopped = false;
bool buttonAvailable = false;
charm::WakePress wakePress;
charm::RecoveryBuffer recovery;
uint8_t recoveryID[16];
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
bool charging = false;
using DotReply = std::array<char, 73>;
DotReply pendingReply{}, dotReply{};
uint32_t replyAt = 0;
RTC_DATA_ATTR bool timedTest = false;
RTC_DATA_ATTR uint32_t standbyCount = 0;
constexpr gpio_num_t wakeButton = GPIO_NUM_11;
constexpr gpio_num_t backlightPin = GPIO_NUM_38;
uint32_t recordings = 0;
uint32_t audioErrors = 0;
Preferences preferences;
charm::Avatar avatar = charm::defaultAvatar;
charm::Avatar pendingAvatar{};
std::mutex avatarMutex;
BLECharacteristic *displayInfoCharacteristic;
BLEServer *bleServer = nullptr;
BLECharacteristic *batteryCharacteristic = nullptr;
int batteryMv = 0;
constexpr size_t bleChunkBytes = 480;

constexpr uint16_t readyColor = 0xA6DF;
constexpr uint16_t background = 0x0863;
constexpr uint32_t transferIdleMs = 12000;
constexpr uint32_t sentDisplayMs = 1500;
constexpr uint32_t batteryPollMs = 5000;
constexpr uint32_t panelWakeMs = 120;
constexpr uint16_t fastAdvMin = 0xA0;    // 100 ms
constexpr uint16_t fastAdvMax = 0xC8;    // 125 ms
constexpr uint16_t slowAdvMin = 0x640;  // 1000 ms
constexpr uint16_t slowAdvMax = 0x7D0;  // 1250 ms
constexpr uint16_t idleConnMin = 120;   // 150 ms in 1.25 ms units
constexpr uint16_t idleConnMax = 156;   // 195 ms
constexpr uint16_t idleConnLatency = 9; // radio may skip events up to a 2 s budget
constexpr uint16_t streamConnMin = 24;  // 30 ms
constexpr uint16_t streamConnMax = 40;  // 50 ms
constexpr uint16_t connTimeout = 500;   // 5 s in 10 ms units for streaming
constexpr uint16_t idleConnTimeout = 600; // 6 s
// Apple QA1931 requires the timeout to exceed three worst-case event gaps.
// One supervision timeout unit spans eight connection interval units.
constexpr unsigned idleGap = idleConnMax * (idleConnLatency + 1);
static_assert(idleGap <= 1600 && 3 * idleGap < 8 * idleConnTimeout && idleConnTimeout <= 600,
              "Idle BLE timing exceeds iPhone limits");
esp_bd_addr_t peerAddress{};
int requestedConnMode = -1;
bool btSleep = false;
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
RTC_DATA_ATTR charm::BatteryEstimate batteryEstimate;
RTC_DATA_ATTR charm::BatterySession batterySession;
int appliedLedState = -1;
int appliedBrightness = -1;

constexpr uint32_t holdToRecordMs = 300;
constexpr uint32_t sampleRate = 16000;
constexpr size_t chunkSamples = sampleRate / 50;
constexpr size_t encodedChunkBytes = chunkSamples / 2;
charm::ImaAdpcm encoder;
constexpr size_t ringBytes = bleChunkBytes * 200;
enum class AudioState { Idle, Recording, Error };
AudioState audioState = AudioState::Idle;
int16_t micChunks[2][chunkSamples];
unsigned micHead = 0;
unsigned micPending = 0;
int16_t *localClip = nullptr;
size_t localClipSamples = 0;
bool localRecording = false;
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
        bool idle = audioState == AudioState::Idle &&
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
    void onConnect(BLEServer *, esp_ble_gatts_cb_param_t *param) override {
        std::lock_guard<std::mutex> lock(firmwareUpdateMutex);
        memcpy(peerAddress, param->connect.remote_bda, sizeof(peerAddress));
        requestedConnMode = -1;
        linked = true;
    }

    void onDisconnect(BLEServer *) override {
        ++disconnects;
        linked = false;
        {
            std::lock_guard<std::mutex> lock(firmwareUpdateMutex);
            firmwareUpdate.disconnected();
            offline.disconnect();
            std::lock_guard<std::mutex> replies(avatarMutex);
            pendingReply = {};
            dotReply = {};
        }
        restartAdvertising = true;
    }
};

class SettingsCallbacks : public BLECharacteristicCallbacks {
    void onWrite(BLECharacteristic *characteristic) override {
        const auto bytes = characteristic->getValue();
        if (bytes.size() == 73 && uint8_t(bytes[0]) == 0xD1) {
            DotReply reply{};
            for (size_t i = 1; i < bytes.size(); ++i) {
                if (bytes[i] < 32 || bytes[i] > 126) return;
                reply[i - 1] = bytes[i];
            }
            std::lock_guard<std::mutex> lock(avatarMutex);
            pendingReply = reply;
            return;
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
        if (bytes.size() != 6) return;
        const uint8_t display = bytes[5];
        if (display & ~15) return;
        const charm::DeviceSettings settings{uint8_t(bytes[0]), uint8_t(bytes[1]), uint8_t(bytes[2]),
            uint8_t(bytes[3]), uint8_t(bytes[4]), charm::DisplayLayout(display & 3),
            (display & 4) != 0, (display & 8) != 0};
        if (settings.valid()) pendingSettings = settings.encode();
    }
};

SettingsCallbacks settingsCallbacks;

int sampleBattery() {
    m5::M5PM1_Class::pwr_src_t source;
    const bool validSource = M5.getBoard() == m5::board_t::board_M5StickS3
        && M5.Power.M5pm1.getPowerSource(&source);
    batteryOnly = validSource && source == m5::M5PM1_Class::battery;
    charging = validSource && !batteryOnly && M5.Power.isCharging();
    batteryMv = M5.Power.getBatteryVoltage();
    rawBatteryPercent = charm::lipoPercent(batteryMv);
    if (rawBatteryPercent < 0) rawBatteryPercent = M5.Power.getBatteryLevel();
    const int level = batteryEstimate.update(rawBatteryPercent, batteryOnly || !validSource);
    if (validSource) {
        batterySession.sample(millis(), batteryOnly, batteryMv, level);
    }
    if (batteryCharacteristic) {
        auto report = batterySession.report(batteryMv, rawBatteryPercent, level);
        batteryCharacteristic->setValue(report.data(), report.size());
    }
    return level;
}

void powerOff() {
    if (batterySession.active) {
        batterySession.advance(millis());
        auto snapshot = batterySession;
        snapshot.active = false;
        preferences.putBytes("battery1", &snapshot, sizeof(snapshot));
    }
    M5.Power.powerOff();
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
    info[3] |= deviceSettings.displayOptions() << 2;
    displayInfoCharacteristic->setValue(info, sizeof(info));
    if (linked) displayInfoCharacteristic->notify();
}

class ClipCallbacks : public BLECharacteristicCallbacks {
    void onWrite(BLECharacteristic *characteristic) override {
        const auto bytes = characteristic->getValue();
        std::lock_guard<std::mutex> lock(clipMutex);
        requestedGeneration = 0;
        if (bytes.size() != 2 * sizeof(uint32_t)) return;
        memcpy(&requestedGeneration, bytes.data(), sizeof(uint32_t));
        memcpy(&requestedOffset, bytes.data() + sizeof(uint32_t), sizeof(uint32_t));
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

void updateUsb() {
    if (Serial.available()) {
        const int command = Serial.read();
        if (command == 'I') {
            esp_gap_conn_params_t params{};
            if (linked && esp_ble_get_current_conn_params(peerAddress, &params) != ESP_OK) params = {};
            Serial.printf("CHARM INFO %u.%u.%u talk=%u brightness=%u timeout=%u flags=%u "
                          "backlight=%d led_output=%d battery=%d linked=%u raw_battery=%d cpu_mhz=%u "
                          "bt_sleep=%u/%u chip_c=%.1f shutdown=%u avatar_crc=%04x ble_audio_hz=%u recordings=%u audio_errors=%u battery_only=%u standby=%u sleeps=%u wake=%u mv=%d sleep_s=%u sleep_mv=%d wake_mv=%d "
                          "interval_us=%u latency=%u supervision_ms=%u\n",
                firmwareVersion[0], firmwareVersion[1], firmwareVersion[2], deviceSettings.talkMode,
                deviceSettings.brightness, deviceSettings.timeout, deviceSettings.flags,
                appliedBrightness, appliedLedState, batteryPercent, static_cast<unsigned>(linked.load()),
                rawBatteryPercent, static_cast<unsigned>(getCpuFrequencyMhz()),
                unsigned(btSleep), unsigned(btSleep && esp_bt_controller_is_sleeping()),
                temperatureRead(), deviceSettings.powerOffTimeout,
                static_cast<unsigned>(charm::avatarChecksum(avatar)),
                static_cast<unsigned>(sampleRate),
                static_cast<unsigned>(recordings), static_cast<unsigned>(audioErrors),
                unsigned(batteryOnly), unsigned(!deviceSettings.keepConnected && deviceSettings.timeout),
                unsigned(standbyCount), unsigned(esp_sleep_get_wakeup_cause()), int(M5.Power.getBatteryVoltage()),
                unsigned(sleptSeconds), sleepVoltage, wakeVoltage,
                params.interval * 1250U, unsigned(params.latency), params.timeout * 10U);
#ifdef CHARM_CONNECTED_SLEEP
        } else if (command == 'T' && !batteryOnly && appliedBrightness == 0) {
            connectedSleep::testStart = millis();
        } else if (command == 'P') {
            connectedSleep::report();
#endif
        } else if (command == 'B') {
            batterySession.advance(millis());
            const auto& session = batterySession;
            Serial.printf("CHARM BATTERY active=%u awake_s=%llu asleep_s=%llu start_mv=%d end_mv=%d start_pct=%d end_pct=%d\n",
                unsigned(session.active), (unsigned long long)(session.awakeMs / 1000),
                (unsigned long long)(session.sleepMs / 1000), session.startMv, session.endMv,
                session.startPercent, session.endPercent);
        } else if (command == 'S') {
            standbyTest = true;
        }
    }
}

void announceAudio() {
    uint32_t info[4];
    {
        std::lock_guard<std::mutex> lock(clipMutex);
        info[0] = clipGeneration;
        info[1] = streamState == 0 ? publishedClipBytes / bleChunkBytes * bleChunkBytes : publishedClipBytes;
        info[2] = streamState;
        info[3] = sampleRate;
    }
    clipInfoCharacteristic->setValue(reinterpret_cast<uint8_t *>(info), sizeof(info));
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
        buttonAvailable = audioState == AudioState::Idle &&
            !(streamState == 1 && bleBytesServed < publishedClipBytes && now - clipActivityAt < transferIdleMs);
        holdingForAudio = !buttonAvailable;
    }
    const bool released = M5.BtnA.wasReleased();
    const bool holdStart = deviceSettings.talkMode != Toggle && M5.BtnA.isPressed() && now - pressedAt >= holdToRecordMs;
    const bool toggleStart = deviceSettings.talkMode != PushToTalk && released;
    if (audioState == AudioState::Idle && buttonAvailable && !holdingForAudio && (wakeHold || holdStart || toggleStart)) {
        holdingForAudio = true;
        streamConnection = disconnects.load();
        const bool disconnected = !linked;
        if (disconnected && !offline.enabled) return;
        latchedRecording = toggleStart;
        recordingStopped = false;
        audioStateSince = now;
        savedAt = 0;
        localClipSamples = 0;
#ifndef CHARM_CONNECTED_SLEEP
        if (getCpuFrequencyMhz() != 160) setCpuFrequencyMhz(160);
#endif
        if ((disconnected && (!offline.healthy || offline.full() || !localClip)) || !M5.Mic.begin()) {
            audioState = AudioState::Error;
            ++audioErrors;
            publishDeviceInfo();
            return;
        }
        localRecording = offline.recording = disconnected;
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
            encoder = {};
        }
        audioState = AudioState::Recording;
        ++recordings;
        publishDeviceInfo();
        if (!localRecording) {
            // A new app can start with the extended announcement. Legacy apps
            // ignore it and start on the regular 16-byte announcement below.
            if (recovery.available()) {
                memcpy(recoveryID, "RCVR", 4);
                esp_fill_random(recoveryID + 4, 12);
                uint32_t info[8] = {clipGeneration, 0, 0, sampleRate};
                memcpy(info + 4, recoveryID, sizeof(recoveryID));
                clipInfoCharacteristic->setValue(reinterpret_cast<uint8_t *>(info), sizeof(info));
                if (linked) clipInfoCharacteristic->notify();
            }
            announceAudio();
        }
    }
    else if (released && audioState == AudioState::Recording) {
        recordingStopped = true;
    }
    if (released && !holdingForAudio) tapButton(now);
    const bool keepRecording = !recordingStopped && (latchedRecording || M5.BtnA.isPressed());
    if (audioState == AudioState::Error && now - audioStateSince >= sentDisplayMs) audioState = AudioState::Idle;
    if (audioState != AudioState::Recording) return;

    if (localRecording) {
        if (keepRecording && localClipSamples < charm::OfflineQueue::maxBytes * 2) {
            if (M5.Mic.isRecording() >= 2) return;
            if (M5.Mic.record(localClip + localClipSamples, chunkSamples, sampleRate)) {
                localClipSamples += chunkSamples;
                return;
            }
            localClipSamples = 0;
        } else if (M5.Mic.isRecording()) {
            return;
        }
        M5.Mic.end();
        latchedRecording = false;
        const bool saved = localClipSamples && offline.save(localClip, localClipSamples);
        if (saved) savedAt = millis();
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
            recovery.append(samples, chunkSamples);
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
                const auto low = encoder.encode(samples[2 * i]);
                const auto high = encoder.encode(samples[2 * i + 1]);
                audioRing[publishedClipBytes % ringBytes] = low | (high << 4);
                ++publishedClipBytes;
            }
        }
    }

    if (!interrupted && keepRecording && !(offline.recording && recovery.full())) {
        while (micPending < 2) {
            if (!M5.Mic.record(micChunks[(micHead + micPending) % 2], chunkSamples, sampleRate)) {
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
        const bool saved = !interrupted && recovery.size() && offline.save(localClip, recovery.size(), recoveryID);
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

void drawFace(uint32_t now, unsigned motionTime, bool woke) {
    const bool phoneLinked = linked;
    const bool classic = deviceSettings.layout == charm::DisplayLayout::Classic;
    const uint16_t muted = 0xBDF7;
    const uint16_t mint = 0x7FF6;
    const uint16_t amber = 0xFD6E;
    const uint16_t red = 0xFC10;
    const int headerY = classic ? 26 : 15;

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
                snprintf(transferText, sizeof(transferText), "Local %us", static_cast<unsigned>(30 - localClipSamples / sampleRate));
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
            if (!phoneLinked && !offline.enabled) {
                label = "No phone";
                hint = classic ? "CONNECT FOR VOICE" : "OPEN CHARM LINK";
                break;
            }
            if (!phoneLinked) {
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
            } else if (bleBytesServed < publishedClipBytes && elapsed < transferIdleMs) {
                const auto percentage = static_cast<unsigned>(100 * bleBytesServed / publishedClipBytes);
                snprintf(transferText, sizeof(transferText), "Sending %u%%", percentage);
                active = true;
                accent = amber;
                progress = static_cast<int>(percentage);
                label = classic ? transferText : "Sending";
                hint = "TO PHONE";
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
    auto pose = charm::avatarFrame(avatar, motionTime);
    const bool low = batteryOnly && batteryPercent >= 0 && batteryPercent <= 20;
    if ((deviceSettings.flags & charm::animation) && appliedBrightness == deviceSettings.brightness) {
        using charm::Reaction;
        const bool synced = offline.acknowledgedAt && now - offline.acknowledgedAt < sentDisplayMs;
        if (audioState == AudioState::Recording) pose.y += charm::reactionOffset(Reaction::Listening, now, motionTime);
        else if ((active && accent == mint) || (!active && synced)) {
            pose.y += charm::reactionOffset(Reaction::Success, now, motionTime);
        } else if (!active) {
            const auto reaction = low ? Reaction::LowBattery : charging ? Reaction::Charging : Reaction::Idle;
            pose.y += charm::reactionOffset(reaction, now, motionTime);
        }
    }
    const bool showReply = dotReply[0] && !active && phoneLinked;
    if (!active && charging && phoneLinked) label = "Charging";
    else if (!active && low && phoneLinked) label = "Low battery";
    // Cache only stable screens. Saved counts and link changes must invalidate the frame.
    static bool lastLinked, lastCharging, lastLow;
    static unsigned lastCount;
    static bool lastHealthy;
    static bool wasReady = false;
    static charm::Avatar lastPixels;
    static int lastX, lastY, lastBattery;
    static uint32_t lastSettings;
    const bool ready = !active && !recentTap && !showReply;
    if (ready && wasReady && !woke && lastBattery == batteryPercent &&
        lastLinked == phoneLinked && lastCharging == charging && lastLow == low &&
        lastCount == offline.count() && lastHealthy == offline.healthy &&
        lastSettings == deviceSettings.encode() && lastX == pose.x && lastY == pose.y &&
        lastPixels == pose.pixels) return;
    wasReady = ready;
    if (ready) {
        lastLinked = phoneLinked;
        lastCharging = charging;
        lastLow = low;
        lastCount = offline.count();
        lastHealthy = offline.healthy;
        lastBattery = batteryPercent;
        lastSettings = deviceSettings.encode();
        lastX = pose.x;
        lastY = pose.y;
        lastPixels = pose.pixels;
    }

    frame.fillScreen(background);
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
        char batteryText[14] = "--%";
        if (batteryPercent >= 0) snprintf(batteryText, sizeof(batteryText), "%d%%", batteryPercent);
        frame.setTextDatum(middle_right);
        frame.setTextColor(batteryPercent >= 0 && batteryPercent <= 20 ? 0xFD0F : muted);
        frame.drawString(batteryText, classic ? 126 : 124, headerY);
    }
    frame.setTextDatum(middle_center);

    const bool compact = !classic && active;
    if (deviceSettings.layout != charm::DisplayLayout::Minimal || !active) {
        const int y = (classic ? 103 : compact ? 79 : 101) + pose.y;
        constexpr uint16_t palette[] = {readyColor, mint, amber, 0xD5FF};
        const int pixel = compact ? 5 : 7;
        for (unsigned i = 0; i < 144; ++i) {
            if (pose.pixels[2 + i / 8] & (0x80 >> (i % 8))) {
                frame.fillRect(67 + pose.x + (int(i % 12) - 6) * pixel, y + (int(i / 12) - 6) * pixel,
                               pixel, pixel, palette[avatar[1]]);
            }
        }
    }
    const bool minimalActive = compact && deviceSettings.layout == charm::DisplayLayout::Minimal;
    if (!classic && audioState == AudioState::Recording) {
        frame.fillCircle(67, minimalActive ? 79 : 125, minimalActive ? 10 : 3, red);
    }
    // Keep the status inside the same eight-pixel margins as the hint panel.
    const int contentWidth = frame.width() - 16;
    const int labelWidth = frame.textWidth(label);
    frame.setTextSize(labelWidth * 2 > contentWidth ? float(contentWidth) / labelWidth : 2.0f, 2);
    frame.setTextColor(classic ? readyColor : accent);
    frame.drawString(label, 67, classic ? 177 : compact ? 145 : 169);
    frame.setTextSize(1);
    if (!classic && progress >= 0) {
        frame.fillRect(13, 166, 109, 5, 0x29CA);
        frame.fillRect(13, 166, 109 * progress / 100, 5, accent);
        snprintf(transferText, sizeof(transferText), "%d%%", progress);
        frame.drawString(transferText, 67, 184);
    }
    if (!classic) frame.fillRect(8, 200, contentWidth, 28, 0x1947);
    frame.setTextColor(classic ? muted : 0xEFBF);
    if (strcmp(hint, "TAP OR HOLD TO RECORD") == 0) {
        frame.drawString("TAP OR HOLD", 67, 209);
        frame.drawString("TO RECORD", 67, 220);
    } else {
        frame.drawString(hint, 67, 214);
    }
    if (showReply) {
        frame.fillRoundRect(4, 136, 127, 99, 8, 0x1947);
        frame.setTextColor(mint);
        frame.drawString("DOT", 67, 150);
        frame.setTextColor(0xFFFF);
        frame.setTextDatum(middle_left);
        for (int row = 0; row < 4; ++row) {
            char line[19]{};
            memcpy(line, dotReply.data() + 18 * row, 18);
            frame.drawString(line, 13, 169 + 16 * row);
        }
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
    batterySession.advance(millis());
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
        const auto elapsedUs = rtc_time_slowclk_to_us(ticks, sleepClockPeriod);
        sleptSeconds = elapsedUs / 1000000ULL;
        batterySession.wake(elapsedUs / 1000ULL);
    }
    auto config = M5.config();
    config.output_power = false;
    config.internal_spk = false;
    config.internal_imu = false;
    // Charm reads A/B directly. Skip the unused PM1 power-key I2C read on every loop.
    config.pmic_button = false;
    M5.begin(config);
#ifndef CHARM_CONNECTED_SLEEP
    setCpuFrequencyMhz(160);
#endif
    const bool havePreferences = preferences.begin("charm", false);
    if (havePreferences && wake == ESP_SLEEP_WAKEUP_UNDEFINED &&
        preferences.isKey("battery1") && preferences.getBytesLength("battery1") == sizeof(batterySession)) {
        preferences.getBytes("battery1", &batterySession, sizeof(batterySession));
    }
    batteryPercent = sampleBattery();
    wakeVoltage = M5.Power.getBatteryVoltage();
    if (wake == ESP_SLEEP_WAKEUP_TIMER && !timedTest && batteryOnly && digitalRead(wakeButton)) {
        powerOff();
    }
    timedTest = false;
    Serial.setTxBufferSize(1024);
    Serial.begin(115200);
    Serial.setTxTimeoutMs(20);
    localClip = static_cast<int16_t *>(heap_caps_malloc(
        charm::OfflineQueue::maxBytes * 2 * sizeof(int16_t), MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT));
    M5.Display.setRotation(0);
    if (havePreferences) {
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

    // The stock Arduino core ships with controller modem sleep disabled, but
    // the prebuilt libbt.a contains the full sleep machinery gated on this
    // runtime config. btStart() only enables an already-initialized controller,
    // so BLEDevice::init builds on this instead of replacing it. If this init
    // fails, btStart() falls back to the stock no-sleep config.
    esp_bt_controller_config_t btConfig = BT_CONTROLLER_INIT_CONFIG_DEFAULT();
    btConfig.sleep_mode = ESP_BT_SLEEP_MODE_1;
#ifndef CHARM_CONNECTED_SLEEP
    btConfig.sleep_clock = ESP_BT_SLEEP_CLOCK_RTC_SLOW;
#endif
    btSleep = esp_bt_controller_init(&btConfig) == ESP_OK;

    BLEDevice::init("Charm");
    BLEDevice::setMTU(512);
    BLESecurity audioSecurity;
    audioSecurity.setAuthenticationMode(ESP_LE_AUTH_BOND);
    audioSecurity.setCapability(ESP_IO_CAP_NONE);
    audioSecurity.setInitEncryptionKey(ESP_BLE_ENC_KEY_MASK | ESP_BLE_ID_KEY_MASK);
    auto *server = bleServer = BLEDevice::createServer();
    server->setCallbacks(&connectionCallbacks);
    auto *service = server->createService(BLEUUID(serviceId), 38);
    // Keep the retired settings slots in place for phones that cache GATT handles across upgrades.
    const auto reserveSlot = [service](const char *id) {
        auto *slot = service->createCharacteristic(id, BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_NOTIFY);
        slot->addDescriptor(new BLE2902());
        return slot;
    };
    reserveSlot("F6913070-39B1-4FA6-BDAC-160DEEDD2A02");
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
    batteryCharacteristic = reserveSlot("F6913070-39B1-4FA6-BDAC-160DEEDD2A07");
    batteryCharacteristic->setAccessPermissions(ESP_GATT_PERM_READ_ENCRYPTED);
    auto report = batterySession.report(batteryMv, rawBatteryPercent, batteryPercent);
    batteryCharacteristic->setValue(report.data(), report.size());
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
    // The default response duplicates the interval and UUID alongside the
    // name and TX power, exceeding the 31-byte legacy scan response.
    BLEAdvertisementData scan;
    scan.setName("Charm");
    scan.setCompleteServices(BLEUUID(serviceId));
    advertising->setScanResponseData(scan);
    advertising->setMinInterval(fastAdvMin);
    advertising->setMaxInterval(fastAdvMax);
    // The connection range iOS reads from the advertisement, so a fresh link
    // starts at the idle interval instead of the stock 20-50 ms.
    advertising->setMinPreferred(idleConnMin);
    advertising->setMaxPreferred(idleConnMax);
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
#ifdef CHARM_CONNECTED_SLEEP
    if (btSleep && M5.getBoard() == m5::board_t::board_M5StickS3) connectedSleep::begin();
#endif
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
    static uint32_t lastBatteryPoll = 0;
    uint32_t pollInterval = batteryPollMs;
#ifdef CHARM_CONNECTED_SLEEP
    if (batteryOnly && linked && appliedBrightness == 0 && !Serial.available()) pollInterval = 15000;
#endif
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
    updateUsb();

    const bool buttonActivity = M5.BtnA.isPressed() || M5.BtnA.wasReleased()
        || M5.BtnB.isPressed() || M5.BtnB.wasReleased();
    bool settingsChanged = false;
    if (audioState == AudioState::Idle && !buttonActivity) {
        charm::Avatar nextAvatar{};
        {
            std::lock_guard<std::mutex> lock(avatarMutex);
            nextAvatar.swap(pendingAvatar);
            if (pendingReply[0]) {
                dotReply = pendingReply;
                pendingReply = {};
                replyAt = now;
                settingsChanged = true;
            }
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
            if (settings != deviceSettings.encode() && preferences.putUInt("device", settings) == sizeof(settings)) {
                deviceSettings = charm::DeviceSettings::decode(settings);
                settingsChanged = true;
            }
            publishDeviceInfo();
        }
    }

    if (dotReply[0] && (!linked || now - replyAt >= 12000 || buttonActivity)) {
        dotReply = {};
        settingsChanged = true;
    }
    bool transferring = linked && offline.activity && now - offline.activity < transferIdleMs;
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

    if (dotReply[0] || buttonActivity || settingsChanged || transferring || audioState != AudioState::Idle ||
        now - audioStateSince < sentDisplayMs) {
        lastActivity = now;
    }
    const uint32_t inactiveFor = now - lastActivity;
    if (deviceSettings.shouldPowerOff(inactiveFor)) {
        lastActivity = now;
        powerOff();
    }
    const uint8_t brightness = deviceSettings.screenBrightness(inactiveFor);
    if (audioState == AudioState::Idle && !transferring && now - lastBatteryPoll >= pollInterval) {
        lastBatteryPoll = now;
        const int level = sampleBattery();
        if (level != batteryPercent) {
            batteryPercent = level;
            publishDeviceInfo();
        }
    }

    const bool quiet = !buttonActivity && audioState == AudioState::Idle && !transferring;
    const bool idle = brightness == 0 && quiet;
    const bool test = standbyTest;
    standbyTest = false;
    if (idle && M5.getBoard() == m5::board_t::board_M5StickS3 &&
        (test || deviceSettings.shouldStandby(inactiveFor, batteryOnly, offline.count() != 0))) {
        // Recheck the power source in case USB was attached between battery samples.
        m5::M5PM1_Class::pwr_src_t source;
        if (M5.Power.M5pm1.getPowerSource(&source) &&
            (test ? (source & m5::M5PM1_Class::vin) != 0 : source == m5::M5PM1_Class::battery)) {
            enterStandby(updateLock, test ? 8000000ULL : deviceSettings.shutdownDelayUs(inactiveFor), test);
        }
    }
#ifndef CHARM_CONNECTED_SLEEP
    const uint32_t targetCpuMHz = quiet ? 80 : 160;
    if (getCpuFrequencyMhz() != targetCpuMHz) setCpuFrequencyMhz(targetCpuMHz);
#endif

    static bool slowAdvertising = false;
    if (!linked && quiet && batteryOnly && brightness == 0) {
        if (!slowAdvertising) {
            slowAdvertising = true;
            auto *advertising = BLEDevice::getAdvertising();
            advertising->stop();
            advertising->setMinInterval(slowAdvMin);
            advertising->setMaxInterval(slowAdvMax);
            advertising->start();
        }
    } else if (slowAdvertising) {
        slowAdvertising = false;
        auto *advertising = BLEDevice::getAdvertising();
        advertising->stop();
        advertising->setMinInterval(fastAdvMin);
        advertising->setMaxInterval(fastAdvMax);
        if (!linked) advertising->start();
    }

    // Nothing streams most of the time, so trade latency for a resting radio:
    // a 150-195 ms interval with latency 9 lets the controller skip almost
    // every connection event until data is queued. Requests are advisory; the
    // phone stays authoritative and may throttle repeats.
    const bool streaming = audioState == AudioState::Recording || transferring;
    static uint32_t lastConnUpdate = 0;
    if (linked && requestedConnMode != (streaming ? 1 : 0) && now - lastConnUpdate >= 1000) {
        requestedConnMode = streaming;
        lastConnUpdate = now;
        bleServer->updateConnParams(peerAddress,
            streaming ? streamConnMin : idleConnMin, streaming ? streamConnMax : idleConnMax,
            streaming ? 0 : idleConnLatency, streaming ? connTimeout : idleConnTimeout);
    }

    static uint32_t panelWokeAt = 0;
    static bool wakePending = false;
    const bool brightnessChanged = brightness != appliedBrightness;
    if (brightnessChanged) {
        if (!brightness) M5.Display.sleep();
        else {
            if (appliedBrightness == 0) {
                M5.Display.wakeup();
                panelWokeAt = now;
                wakePending = true;
            }
            M5.Display.setBrightness(brightness);
        }
        appliedBrightness = brightness;
    }
    static uint32_t lastFrame = 0;
    const bool dimmed = brightness < deviceSettings.brightness;
    static uint32_t motionStart = 0;
    if (settingsChanged || brightnessChanged) motionStart = now;
    const unsigned motionTime = (deviceSettings.flags & charm::animation) && !dimmed
        ? (now - motionStart) % charm::motionPeriod : charm::motionDuration;
    static unsigned lastStep = 0;
    const unsigned step = motionTime < charm::motionDuration ? motionTime / 100 : 0;
    static bool lastLink = false;
    static int lastBattery = -1;
    static bool lastQuiet = false;
    const bool connected = linked.load();
    const bool changed = lastLink != connected || lastBattery != batteryPercent || lastQuiet != quiet;
    const bool recent = (offline.acknowledgedAt && now - offline.acknowledgedAt < sentDisplayMs) ||
        now - audioStateSince < sentDisplayMs + 250 ||
        (hasTapped && now - tappedAt < 1500);
    const uint32_t refreshMs = quiet && !recent ? 1000 : 250;
    if (brightness && now - panelWokeAt >= panelWakeMs &&
        (brightnessChanged || settingsChanged || wakePending || step != lastStep ||
         changed || now - lastFrame >= refreshMs)) {
        lastLink = connected;
        lastBattery = batteryPercent;
        lastQuiet = quiet;
        lastStep = step;
        lastFrame = now;
        drawFace(now, motionTime, wakePending);
        wakePending = false;
    }
    updateLock.unlock();
#ifdef CHARM_CONNECTED_SLEEP
    if (!idle || batteryOnly || millis() - connectedSleep::testStart >= 10000) {
        connectedSleep::testStart = 0;
    }
    if (idle && ((linked && batteryOnly) || connectedSleep::testStart) && connectedSleep::wait()) return;
#endif
    // Allow longer idle sleeps on battery. Keep active button and audio polling fast.
    delay(quiet && batteryOnly ? (idle ? 32 : 20) : idle ? 20 : quiet ? 12 : 5);
}
