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
    void append(const int16_t *frame, size_t count) {
        if (!samples || count > limit - used) {
            samples = nullptr;
            return;
        }
        std::memcpy(samples + used, frame, count * sizeof(*samples));
        used += count;
    }
private:
    int16_t *samples = nullptr;
    size_t used = 0;
    size_t limit = 0;
};
}
