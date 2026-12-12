#pragma once

#include <cstddef>
#include <cstdint>
#include <cstring>

namespace charm {
// Consume a wake tap, including the debounced release. A sustained press
// is always momentary, even when ordinary taps toggle recording.
class WakePress {
public:
    enum Action { Normal, Wait, Record };
    bool waiting() const { return pending; }
    void arm() { pending = true; }
    Action poll(bool down, bool debounced, bool enabled, uint32_t uptime, uint32_t holdMs) {
        if (!pending) return Normal;
        if (!down && !debounced) pending = false;
        if (down && debounced && enabled && uptime >= holdMs) {
            pending = false;
            return Record;
        }
        return Wait;
    }
private:
    bool pending = false;
};

// Mirror complete microphone frames in the existing offline PCM allocation.
// A long live stream must never produce a truncated automatic delivery.
class RecoveryBuffer {
public:
    void begin(int16_t *storage, size_t capacity) {
        samples = storage;
        limit = capacity;
        used = 0;
    }
    bool available() const { return samples != nullptr; }
    size_t size() const { return used; }
    bool full() const { return used == limit; }
    void append(const int16_t *frame, size_t count, bool wideband) {
        const size_t length = wideband ? count : count * 2;
        if (!samples || length > limit - used) {
            samples = nullptr;
            return;
        }
        if (wideband) {
            std::memcpy(samples + used, frame, length * sizeof(*samples));
        } else {
            // Legacy live capture is 8 kHz. Offline playback expects 16 kHz.
            for (size_t i = 0; i < count; ++i)
                samples[used + 2 * i] = samples[used + 2 * i + 1] = frame[i];
        }
        used += length;
    }
private:
    int16_t *samples = nullptr;
    size_t used = 0;
    size_t limit = 0;
};
}
