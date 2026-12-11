#pragma once

#include <Arduino.h>
#include <esp_ota_ops.h>
#include <mbedtls/pk.h>
#include <mbedtls/sha256.h>

#if __has_include("firmware_update_key.h")
#include "firmware_update_key.h"
#else
constexpr char firmwareUpdatePublicKey[] = "";
#endif

namespace charm {
class FirmwareUpdate {
public:
    enum Status : uint8_t { Idle, Receiving, Committed, Failed, Busy, LowBattery };

    explicit FirmwareUpdate(const uint8_t (&version)[3]) : version(version) {}

    bool available() const {
        return firmwareUpdatePublicKey[0] && esp_ota_get_next_update_partition(nullptr);
    }

    Status status() const { return state; }

    bool tick(bool connected, uint32_t now) {
        if (state == Committed && now - activity >= 1800) ESP.restart();
        if (state == Receiving && (!connected || now - activity >= 15000)) abort(Failed);
        return state == Receiving || state == Committed;
    }

    void write(const uint8_t *bytes, size_t length, bool idle, int battery) {
        if (!length || state == Committed) return;
        activity = millis();
        switch (bytes[0]) {
            case 1:
                abort(Idle);
                if (length != 8) return abort(Failed);
                if (!idle) return abort(Busy);
                if (battery < 40) return abort(LowBattery);
                begin(bytes + 1);
                break;
            case 2:
                if (state == Receiving) append(bytes + 1, length - 1);
                break;
            case 3:
                if (state == Receiving) {
                    if (length == 1) finish();
                    else abort(Failed);
                }
                break;
            default:
                abort(Failed);
        }
    }

    void disconnected() {
        if (state != Committed) abort(Idle);
    }

private:
    static uint32_t littleEndian(const uint8_t *bytes) {
        return uint32_t(bytes[0]) | (uint32_t(bytes[1]) << 8) |
            (uint32_t(bytes[2]) << 16) | (uint32_t(bytes[3]) << 24);
    }

    void begin(const uint8_t *metadata) {
        partition = esp_ota_get_next_update_partition(nullptr);
        imageSize = littleEndian(metadata);
        if (!partition || !imageSize || imageSize > partition->size ||
            memcmp(metadata + 4, version, sizeof(version)) <= 0 ||
            esp_ota_begin(partition, imageSize, &handle) != ESP_OK) {
            return abort(Failed);
        }
        state = Receiving;
        mbedtls_sha256_init(&hash);
        constexpr char domain[] = "Stick S3 Charm firmware v1";
        if (mbedtls_sha256_starts_ret(&hash, 0) != 0 ||
            mbedtls_sha256_update_ret(&hash, reinterpret_cast<const uint8_t *>(domain), sizeof(domain) - 1) != 0 ||
            mbedtls_sha256_update_ret(&hash, metadata, 7) != 0) {
            abort(Failed);
        }
    }

    void append(const uint8_t *bytes, size_t length) {
        if (length <= 4 || littleEndian(bytes) != offset ||
            length - 4 > imageSize + sizeof(signature) - offset) return abort(Failed);
        bytes += 4;
        length -= 4;
        const size_t imageBytes = offset < imageSize ? min(length, size_t(imageSize - offset)) : 0;
        if (imageBytes && (esp_ota_write(handle, bytes, imageBytes) != ESP_OK ||
            mbedtls_sha256_update_ret(&hash, bytes, imageBytes) != 0)) return abort(Failed);

        if (length > imageBytes) {
            memcpy(signature + offset + imageBytes - imageSize, bytes + imageBytes, length - imageBytes);
        }
        offset += length;
    }

    void finish() {
        if (offset <= imageSize) return abort(Failed);
        uint8_t digest[32];
        if (mbedtls_sha256_finish_ret(&hash, digest) != 0) return abort(Failed);
        mbedtls_pk_context key;
        mbedtls_pk_init(&key);
        const bool verified = mbedtls_pk_parse_public_key(&key,
            reinterpret_cast<const uint8_t *>(firmwareUpdatePublicKey), sizeof(firmwareUpdatePublicKey)) == 0 &&
            mbedtls_pk_can_do(&key, MBEDTLS_PK_ECDSA) &&
            mbedtls_pk_verify(&key, MBEDTLS_MD_SHA256, digest, sizeof(digest),
                signature, offset - imageSize) == 0;
        mbedtls_pk_free(&key);
        if (!verified) return abort(Failed);

        mbedtls_sha256_free(&hash);
        const auto result = esp_ota_end(handle);
        state = result == ESP_OK && esp_ota_set_boot_partition(partition) == ESP_OK ? Committed : Failed;
        activity = millis();
    }

    void abort(Status next) {
        if (state == Receiving) {
            esp_ota_abort(handle);
            mbedtls_sha256_free(&hash);
        }
        state = next;
        offset = 0;
    }

    const uint8_t (&version)[3];
    Status state = Idle;
    const esp_partition_t *partition = nullptr;
    esp_ota_handle_t handle = 0;
    mbedtls_sha256_context hash{};
    uint32_t imageSize = 0;
    uint32_t offset = 0;
    uint32_t activity = 0;
    uint8_t signature[72]{};
};
}
