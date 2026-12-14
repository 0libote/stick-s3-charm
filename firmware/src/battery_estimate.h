#pragma once

#include <array>
#include <cstddef>
#include <cstdint>

namespace charm {

// Resting discharge curve for the 1S Li-Co pack. The PMIC's linear 3350-4150 mV
// mapping reads about 20 points high through the mid-charge plateau, so the
// Stick dies while showing a comfortable percentage.
constexpr int lipoCurveMv[] = {3300, 3400, 3500, 3600, 3700, 3800, 3900, 4000, 4100, 4200};
constexpr int lipoCurvePct[] = {0, 4, 11, 20, 30, 45, 58, 72, 87, 100};

inline int lipoPercent(int mv) {
    if (mv <= 0) return -1;
    if (mv >= lipoCurveMv[sizeof(lipoCurveMv) / sizeof(*lipoCurveMv) - 1]) return 100;
    if (mv <= lipoCurveMv[0]) return 0;
    for (size_t i = 1; i < sizeof(lipoCurveMv) / sizeof(*lipoCurveMv); ++i) {
        if (mv < lipoCurveMv[i]) {
            return lipoCurvePct[i - 1] +
                (mv - lipoCurveMv[i - 1]) * (lipoCurvePct[i] - lipoCurvePct[i - 1]) /
                (lipoCurveMv[i] - lipoCurveMv[i - 1]);
        }
    }
    return 100;
}

// Keep this state in RTC memory so a wake under a different load doesn't reset the gauge.
class BatteryEstimate {
public:
    int update(int sample, bool batteryOnly) {
        if (sample < 0 || sample > 100) return percent_;
        if (percent_ < 0) {
            previous_ = older_ = percent_ = sample;
            filtered_ = sample;
            return percent_;
        }
        // Median of three rejects a single voltage dip or spike.
        const int low = previous_ < older_ ? previous_ : older_;
        const int high = previous_ > older_ ? previous_ : older_;
        const int median = sample < low ? low : sample > high ? high : sample;
        older_ = previous_;
        previous_ = sample;
        filtered_ += (median - filtered_) * 0.2f;
        const int estimate = static_cast<int>(filtered_ + 0.5f);
        if (estimate <= percent_ - 2 || estimate == 0) {
            percent_ = estimate;
        } else if (!batteryOnly && (estimate >= percent_ + 2 || estimate == 100)) {
            percent_ = estimate;
        } else if (batteryOnly && estimate >= percent_ + 2 && sample >= percent_ + 2) {
            // Require sustained recovery, then rise by at most one point per three polls.
            if (++recovery_ < 3) return percent_;
            ++percent_;
        }
        recovery_ = 0;
        return percent_;
    }

private:
    float filtered_ = 0;
    int percent_ = -1, previous_ = 0, older_ = 0;
    unsigned recovery_ = 0;
};

// One unplugged interval. Only the last snapshot is needed after shutdown.
struct BatterySession {
    uint64_t awakeMs = 0;
    uint64_t sleepMs = 0;
    uint32_t lastMs = 0;
    int startMv = 0, endMv = 0;
    int startPercent = -1, endPercent = -1;
    bool active = false;

    void advance(uint32_t now) {
        if (active) awakeMs += uint32_t(now - lastMs);
        lastMs = now;
    }

    void wake(uint64_t durationMs) {
        if (active) sleepMs += durationMs;
        lastMs = 0;
    }

    void sample(uint32_t now, bool onBattery, int mv, int percent) {
        advance(now);
        if (!onBattery) {
            active = false;
            return;
        }
        if (mv <= 0 || percent < 0) return;
        if (!active) {
            active = true;
            awakeMs = sleepMs = 0;
            startMv = mv;
            startPercent = percent;
        }
        endMv = mv;
        endPercent = percent;
    }

    // Versioned little-endian report fits a single default BLE payload.
    std::array<uint8_t, 20> report(int mv, int raw, int level) const {
        std::array<uint8_t, 20> bytes{};
        auto put = [&](int offset, uint32_t value, int count) {
            for (int i = 0; i < count; ++i) bytes[offset + i] = uint8_t(value >> (8 * i));
        };
        bytes[0] = 1;
        bytes[1] = active;
        bytes[2] = uint8_t(startPercent);
        bytes[3] = uint8_t(endPercent);
        put(4, awakeMs / 1000, 4);
        put(8, sleepMs / 1000, 4);
        put(12, startMv, 2);
        put(14, endMv, 2);
        put(16, mv > 0 ? mv : 0, 2);
        bytes[18] = uint8_t(raw);
        bytes[19] = uint8_t(level);
        return bytes;
    }
};
}
