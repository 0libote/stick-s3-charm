#pragma once

#include <LittleFS.h>
#include <esp_partition.h>
#include <mbedtls/sha256.h>
#include "offline_queue.h"
#include "ima_adpcm.h"

namespace charm {
class OfflineAudio : public BLECharacteristicCallbacks {
public:
    explicit OfflineAudio(std::mutex &lock) : lock(lock) {}

    void begin(Preferences &prefs) {
        preferences = &prefs;
        enabled = prefs.isKey("offlineKey");
        if (enabled) healthy = prefs.getBytes("offlineKey", key, sizeof(key)) == sizeof(key) && mount(false);
    }

    bool enabled = false;
    bool recording = false;
    bool healthy = true;
    bool full() const { return queue.size() >= OfflineQueue::capacity; }
    unsigned count() const { return queue.size(); }
    uint32_t activity = 0;

    // Called only after the microphone has drained. Compress in place in PSRAM.
    bool save(int16_t *samples, size_t n, bool recovered = false) {
        auto *bytes = reinterpret_cast<uint8_t *>(samples);
        ImaAdpcm encoder;
        for (size_t i = 0; i + 1 < n; i += 2) {
            const auto low = encoder.encode(samples[i]);
            bytes[i / 2] = low | (encoder.encode(samples[i + 1]) << 4);
        }
        OfflineQueue::Header item{};
        esp_fill_random(item.id, sizeof(item.id));
        // Reserve a namespace in the opaque ID, retaining 96 random bits and
        // the existing on-disk layout across firmware upgrades.
        if (recovered) memcpy(item.id, "RCVR", 4);
        item.length = n / 2;
        return mbedtls_sha256_ret(bytes, item.length, item.digest, 0) == 0 && queue.save(item, bytes);
    }

    void disconnect() { replySize = 0; }

private:
    std::mutex &lock;
    Preferences *preferences = nullptr;
    OfflineQueue queue{"/littlefs/charm"};
    uint8_t key[16]{};
    uint8_t reply[481]{};
    size_t replySize = 0;
    uint16_t connection = 0;
    enum Status : uint8_t { Off, Empty, Recording, Denied, Failed, Clip, Audio, Recovered };

    bool mount(bool initialize) {
        // Never format a non-empty or unreadable partition.
        if (initialize) {
            const auto *part = esp_partition_find_first(ESP_PARTITION_TYPE_DATA, ESP_PARTITION_SUBTYPE_DATA_SPIFFS, "spiffs");
            if (!part) return false;
            uint8_t buffer[512];
            bool blank = true;
            for (size_t offset = 0; blank && offset < part->size; offset += sizeof(buffer)) {
                if (esp_partition_read(part, offset, buffer, sizeof(buffer)) != ESP_OK) return false;
                for (auto b : buffer) if (b != 0xff) { blank = false; break; }
            }
            if (!LittleFS.begin(blank, "/littlefs")) return false;
            if (!LittleFS.exists("/charm") && !LittleFS.mkdir("/charm")) return false;
        } else if (!LittleFS.begin(false, "/littlefs") || !LittleFS.exists("/charm")) return false;
        return queue.load();
    }

    void onWrite(BLECharacteristic *c, esp_ble_gatts_cb_param_t *event) override {
        std::lock_guard<std::mutex> guard(lock);
        const auto command = c->getValue();
        const auto *data = reinterpret_cast<const uint8_t *>(command.data());
        connection = event->write.conn_id;
        replySize = 1;
        reply[0] = Failed;
        if (command.size() < 17) return;
        const uint8_t op = data[0];
        if (!enabled) {
            if (op != 1) { reply[0] = Off; return; }
            if (!preferences || !mount(true) || count() || preferences->putBytes("offlineKey", data + 1, 16) != 16) return;
            memcpy(key, data + 1, 16);
            enabled = healthy = true;
        }
        if (memcmp(key, data + 1, 16)) { reply[0] = Denied; return; }
        if (!healthy) return;
        if (recording) { reply[0] = Recording; return; }
        if (op == 2) {
            if (count() || !preferences->remove("offlineKey")) return;
            enabled = false;
            reply[0] = Off;
            return;
        }
        if (op == 3 && command.size() == 37) {
            uint32_t offset;
            memcpy(&offset, data + 33, 4);
            const auto n = queue.read(data + 17, offset, reply + 1, sizeof(reply) - 1);
            if (n) { activity = millis(); reply[0] = Audio; replySize += n; }
            return;
        }
        if (op == 4 && (command.size() != 33 || !queue.acknowledge(data + 17))) return;
        const auto *head = queue.first();
        if (!head) { reply[0] = Empty; return; }
        // Older apps must not auto-deliver interrupted comparison recordings.
        reply[0] = memcmp(head->id, "RCVR", 4) == 0 ? Recovered : Clip;
        reply[1] = count();
        memcpy(reply + 2, head->id, 16);
        memcpy(reply + 18, &head->length, 4);
        memcpy(reply + 22, head->digest, 32);
        replySize = 54;
    }

    void onRead(BLECharacteristic *c, esp_ble_gatts_cb_param_t *event) override {
        std::lock_guard<std::mutex> guard(lock);
        c->setValue(reply, event->read.conn_id == connection ? replySize : 0);
        replySize = 0;
    }
};
}
