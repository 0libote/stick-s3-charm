#pragma once

#include <cstdint>

namespace charm {
constexpr uint8_t animation = 1 << 0;
constexpr uint8_t ledListening = 1 << 1;
constexpr uint8_t ledSending = 1 << 2;
constexpr uint8_t ledConnected = 1 << 3;
constexpr uint8_t ledLowBattery = 1 << 4;
constexpr uint8_t allowedFlags = animation | ledListening | ledSending | ledConnected | ledLowBattery;
constexpr uint32_t powerOffTimeoutMs[] = {0, 60000, 300000, 900000, 1800000, 3600000};
constexpr uint32_t screenTimeoutMs[] = {0, 15000, 30000, 60000, 120000};

struct DeviceSettings {
    uint8_t talkMode;
    uint8_t brightness;
    uint8_t timeout;
    uint8_t flags;
    uint8_t powerOffTimeout;

    constexpr uint32_t encode() const {
        return talkMode | (uint32_t(brightness) << 8) | (uint32_t(timeout) << 16) | (uint32_t(flags | (powerOffTimeout << 5)) << 24);
    }

    static constexpr DeviceSettings decode(uint32_t value) {
        return {uint8_t(value), uint8_t(value >> 8), uint8_t(value >> 16), uint8_t((value >> 24) & 0x1f), uint8_t(value >> 29)};
    }

    constexpr bool valid() const {
        return talkMode <= 2 && brightness >= 16 && timeout < sizeof(screenTimeoutMs) / sizeof(*screenTimeoutMs)
            && (flags & ~allowedFlags) == 0 && powerOffTimeout < sizeof(powerOffTimeoutMs) / sizeof(*powerOffTimeoutMs);
    }

    static constexpr DeviceSettings fromLegacy(uint8_t mode, bool saving) {
        return {mode, uint8_t(saving ? 65 : 100), uint8_t(saving ? 2 : 0), uint8_t(saving ? 0 : animation), 0};
    }

    constexpr bool statusLight(bool listening, bool sending, bool connected, int batteryPercent) const {
        return ((flags & ledListening) && listening) ||
            ((flags & ledSending) && sending) ||
            ((flags & ledConnected) && connected) ||
            ((flags & ledLowBattery) && batteryPercent >= 0 && batteryPercent <= 20);
    }

    constexpr bool shouldPowerOff(uint32_t idle) const {
        return powerOffTimeout != 0 && idle >= powerOffTimeoutMs[powerOffTimeout];
    }

    uint8_t screenBrightness(uint32_t idle) const {
        const uint32_t limit = screenTimeoutMs[timeout];
        if (!limit || idle < limit / 2) return brightness;
        return idle < limit ? brightness / 4 : 0;
    }
};
}
