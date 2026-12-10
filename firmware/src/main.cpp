#include <Arduino.h>
#include <BLE2902.h>
#include <BLEDevice.h>
#include <BLESecurity.h>
#include <M5Unified.h>
#include <atomic>
#include <esp_heap_caps.h>
#include <mutex>

namespace {
constexpr char serviceId[] = "F6913070-39B1-4FA6-BDAC-160DEEDD2A01";
constexpr char moodId[] = "F6913070-39B1-4FA6-BDAC-160DEEDD2A02";
constexpr char tapId[] = "F6913070-39B1-4FA6-BDAC-160DEEDD2A03";
constexpr char clipInfoId[] = "F6913070-39B1-4FA6-BDAC-160DEEDD2A04";
constexpr char clipDataId[] = "F6913070-39B1-4FA6-BDAC-160DEEDD2A05";
constexpr size_t bleChunkBytes = 480;

enum Mood : uint8_t { Ready, Working, Done, MoodCount };
const char *const moodNames[] = {"Ready", "Working", "Done"};
constexpr uint16_t moodColors[] = {0xA6DF, 0xFD0F, 0x7FF6};
constexpr uint16_t background = 0x0863;
constexpr uint32_t transferIdleMs = 12000;
constexpr uint32_t sentDisplayMs = 1500;
constexpr uint32_t batteryPollMs = 2000;
std::atomic<int> pendingMood{-1};
std::atomic<bool> linked{false};
std::atomic<bool> restartAdvertising{false};
BLECharacteristic *moodCharacteristic;
BLECharacteristic *tapCharacteristic;
BLECharacteristic *clipInfoCharacteristic;
M5Canvas frame(&M5.Display);
Mood mood = Ready;
uint8_t tapCount = 0;
uint32_t tappedAt = 0;
bool hasTapped = false;
int batteryPercent = -1;

constexpr uint32_t holdToRecordMs = 300;
constexpr uint32_t sampleRate = 18000;
constexpr size_t chunkSamples = sampleRate / 50;
constexpr size_t maxSamples = sampleRate * 5;
enum class AudioState { Idle, Recording, Error };
AudioState audioState = AudioState::Idle;
int16_t *clip = nullptr;
size_t clipSamples = 0;
uint32_t pressedAt = 0;
uint32_t audioStateSince = 0;
bool holdingForAudio = false;
bool clipReadyForUsb = false;
bool sendingClip = false;
size_t usbBytesSent = 0;
uint32_t lastUsbWrite = 0;
std::mutex clipMutex;
uint32_t clipGeneration = 0;
size_t publishedClipBytes = 0;
uint32_t requestedGeneration = 0;
uint32_t requestedOffset = 0;
size_t bleBytesServed = 0;
uint32_t clipActivityAt = 0;

class ConnectionCallbacks : public BLEServerCallbacks {
    void onConnect(BLEServer *) override { linked = true; }

    void onDisconnect(BLEServer *) override {
        linked = false;
        pendingMood = -1;
        restartAdvertising = true;
    }
};

class MoodCallbacks : public BLECharacteristicCallbacks {
    void onWrite(BLECharacteristic *characteristic) override {
        const auto value = characteristic->getValue();
        if (value.size() == 1 && static_cast<uint8_t>(value[0]) < MoodCount) {
            pendingMood = static_cast<uint8_t>(value[0]);
        }
    }
};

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
            requestedOffset >= publishedClipBytes || requestedOffset % bleChunkBytes != 0) {
            characteristic->setValue("");
            return;
        }
        const size_t length = min(bleChunkBytes, publishedClipBytes - requestedOffset);
        auto *bytes = reinterpret_cast<uint8_t *>(clip);
        characteristic->setValue(bytes + requestedOffset, length);
        bleBytesServed = max(bleBytesServed, requestedOffset + length);
        clipActivityAt = millis();
    }
};

ConnectionCallbacks connectionCallbacks;
ClipCallbacks clipCallbacks;
MoodCallbacks moodCallbacks;

void setMood(Mood nextMood) {
    mood = nextMood;
    uint8_t value = mood;
    moodCharacteristic->setValue(&value, 1);
    if (linked) moodCharacteristic->notify();
}

void tapButton(uint32_t now) {
    if (linked) {
        tappedAt = now;
        hasTapped = true;
        ++tapCount;
        tapCharacteristic->setValue(&tapCount, 1);
        tapCharacteristic->notify();
    } else {
        setMood(static_cast<Mood>((mood + 1) % MoodCount));
    }
}

void updateUsb(uint32_t now) {
    constexpr size_t usbChunkBytes = 512;
    constexpr uint32_t usbTimeoutMs = 1000;

    if (Serial.available() && Serial.read() == 'C' && !sendingClip) {
        if (!clipReadyForUsb) {
            Serial.println("CHARM WAIT");
        } else {
            Serial.printf("CHARM PCM %u\n", static_cast<unsigned>(clipSamples));
            usbBytesSent = 0;
            lastUsbWrite = now;
            sendingClip = true;
        }
    }
    if (!sendingClip) return;

    const size_t clipBytes = clipSamples * sizeof(*clip);
    const size_t bytesToWrite = min(usbChunkBytes, clipBytes - usbBytesSent);
    if (Serial.availableForWrite() >= static_cast<int>(bytesToWrite)) {
        const auto *bytes = reinterpret_cast<const uint8_t *>(clip);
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

void publishClip() {
    if (!clipSamples) return;
    uint32_t info[2];
    {
        std::lock_guard<std::mutex> lock(clipMutex);
        if (++clipGeneration == 0) ++clipGeneration;
        publishedClipBytes = clipSamples * sizeof(*clip);
        bleBytesServed = 0;
        clipActivityAt = millis();
        info[0] = clipGeneration;
        info[1] = publishedClipBytes;
    }
    clipInfoCharacteristic->setValue(reinterpret_cast<uint8_t *>(info), sizeof(info));
    if (linked) clipInfoCharacteristic->notify();
}

void updateAudio(uint32_t now) {
    if (M5.BtnA.wasPressed()) {
        pressedAt = now;
        holdingForAudio = audioState != AudioState::Idle || sendingClip;
    }
    if (audioState == AudioState::Idle && M5.BtnA.isPressed() && !holdingForAudio &&
        now - pressedAt >= holdToRecordMs) {
        holdingForAudio = true;
        clipReadyForUsb = false;
        {
            std::lock_guard<std::mutex> lock(clipMutex);
            publishedClipBytes = 0;
        }
        clipSamples = 0;
        audioState = clip && M5.Mic.begin() ? AudioState::Recording : AudioState::Error;
        audioStateSince = now;
    }
    if (M5.BtnA.wasReleased() && !holdingForAudio) tapButton(now);

    switch (audioState) {
        case AudioState::Recording:
            if (M5.BtnA.isPressed() && clipSamples < maxSamples) {
                if (M5.Mic.isRecording() >= 2) break;
                if (M5.Mic.record(clip + clipSamples, chunkSamples, sampleRate)) {
                    clipSamples += chunkSamples;
                } else {
                    M5.Mic.end();
                    audioState = AudioState::Error;
                    audioStateSince = now;
                }
                break;
            }
            if (M5.Mic.isRecording()) break;
            M5.Mic.end();
            clipReadyForUsb = clipSamples > 0;
            publishClip();
            audioState = clipSamples ? AudioState::Idle : AudioState::Error;
            audioStateSince = now;
            break;
        case AudioState::Error:
            if (now - audioStateSince >= 1500) audioState = AudioState::Idle;
            break;
        case AudioState::Idle:
            break;
    }
}

void drawFace(uint32_t now) {
    frame.fillScreen(background);
    const bool phoneLinked = linked;
    frame.setTextSize(1);
    frame.setTextDatum(middle_left);
    frame.setTextColor(phoneLinked ? 0x7FF6 : 0xBDF7);
    frame.drawString(phoneLinked ? "PHONE LINKED" : "CHARM", 8, 26);

    char batteryText[6] = "--%";
    if (batteryPercent >= 0) snprintf(batteryText, sizeof(batteryText), "%d%%", batteryPercent);
    frame.setTextDatum(middle_right);
    frame.setTextColor(batteryPercent >= 0 && batteryPercent <= 20 ? 0xFD0F : 0xBDF7);
    frame.drawString(batteryText, 126, 26);
    frame.setTextDatum(middle_center);

    const int y = 103 + static_cast<int>(sin(now / 400.0f) * 4);
    const uint16_t color = moodColors[mood];
    frame.drawCircle(67, y, 45, color);
    frame.fillCircle(67, y, 38, color);
    const int eyeHeight = now % 3200 < 130 ? 1 : 5;
    frame.fillEllipse(54, y - 4, 3, eyeHeight, background);
    frame.fillEllipse(80, y - 4, 3, eyeHeight, background);
    frame.drawLine(61, y + 10, 67, y + 13, background);
    frame.drawLine(67, y + 13, 73, y + 10, background);

    frame.setTextColor(color);
    frame.setTextSize(2);
    const char *label = moodNames[mood];
    const bool recentTap = hasTapped && now - tappedAt < 1200;
    const char *hint = phoneLinked && recentTap ? "TAP SENT" : "HOLD TO RECORD";
    char transferText[14];
    switch (audioState) {
        case AudioState::Recording:
            label = "Listening";
            hint = "RELEASE TO SEND";
            break;
        case AudioState::Error:
            label = "Audio error";
            hint = "TRY AGAIN";
            break;
        case AudioState::Idle: {
            std::lock_guard<std::mutex> lock(clipMutex);
            if (!publishedClipBytes) break;
            const auto elapsed = millis() - clipActivityAt;
            if (bleBytesServed == publishedClipBytes && elapsed < sentDisplayMs) {
                label = "Sent 100%";
                hint = "TO PHONE";
            } else if (phoneLinked && bleBytesServed < publishedClipBytes && elapsed < transferIdleMs) {
                const auto percentage = static_cast<unsigned>(100 * bleBytesServed / publishedClipBytes);
                snprintf(transferText, sizeof(transferText), "Sending %u%%", percentage);
                label = transferText;
                hint = "TO PHONE";
            } else if (!phoneLinked && elapsed < sentDisplayMs) {
                label = "No phone";
                hint = "CONNECT FOR VOICE";
            }
            break;
        }
    }
    frame.drawString(label, 67, 177);
    frame.setTextSize(1);
    frame.setTextColor(0xBDF7);
    frame.drawString(hint, 67, 214);
    frame.pushSprite(0, 0);
}
}

void setup() {
    auto config = M5.config();
    config.internal_spk = false;
    M5.begin(config);
    batteryPercent = min(100, M5.Power.getBatteryLevel());
    Serial.setTxBufferSize(1024);
    Serial.begin(115200);
    Serial.setTxTimeoutMs(20);
    clip = static_cast<int16_t *>(heap_caps_malloc(
        maxSamples * sizeof(int16_t), MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT));
    M5.Display.setRotation(0);
    M5.Display.setBrightness(100);
    frame.createSprite(M5.Display.width(), M5.Display.height());

    BLEDevice::init("Charm");
    BLEDevice::setMTU(247);
    BLESecurity audioSecurity;
    audioSecurity.setAuthenticationMode(ESP_LE_AUTH_BOND);
    audioSecurity.setCapability(ESP_IO_CAP_NONE);
    audioSecurity.setInitEncryptionKey(ESP_BLE_ENC_KEY_MASK | ESP_BLE_ID_KEY_MASK);
    auto *server = BLEDevice::createServer();
    server->setCallbacks(&connectionCallbacks);
    auto *service = server->createService(BLEUUID(serviceId), 20);
    moodCharacteristic = service->createCharacteristic(
        moodId, BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_WRITE |
            BLECharacteristic::PROPERTY_NOTIFY);
    moodCharacteristic->setCallbacks(&moodCallbacks);
    moodCharacteristic->addDescriptor(new BLE2902());
    tapCharacteristic = service->createCharacteristic(tapId, BLECharacteristic::PROPERTY_NOTIFY);
    tapCharacteristic->addDescriptor(new BLE2902());
    clipInfoCharacteristic = service->createCharacteristic(clipInfoId, BLECharacteristic::PROPERTY_NOTIFY);
    clipInfoCharacteristic->addDescriptor(new BLE2902());
    auto *clipData = service->createCharacteristic(
        clipDataId, BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_WRITE);
    clipData->setAccessPermissions(ESP_GATT_PERM_READ_ENCRYPTED | ESP_GATT_PERM_WRITE_ENCRYPTED);
    clipData->setCallbacks(&clipCallbacks);
    setMood(Ready);
    service->start();

    auto *advertising = BLEDevice::getAdvertising();
    advertising->addServiceUUID(serviceId);
    advertising->setScanResponse(true);
    advertising->start();
}

void loop() {
    M5.update();
    if (restartAdvertising.exchange(false)) BLEDevice::startAdvertising();

    const int requestedMood = pendingMood.exchange(-1);
    if (requestedMood >= 0) setMood(static_cast<Mood>(requestedMood));

    const uint32_t now = millis();
    updateAudio(now);
    updateUsb(now);

    static uint32_t lastBatteryPoll = 0;
    if (now - lastBatteryPoll >= batteryPollMs) {
        lastBatteryPoll = now;
        batteryPercent = min(100, M5.Power.getBatteryLevel());
    }

    static uint32_t lastFrame = 0;
    if (now - lastFrame >= 33) {
        lastFrame = now;
        drawFace(now);
    }
    delay(5);
}
