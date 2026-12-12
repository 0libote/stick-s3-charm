#include "capture.h"
#include <cassert>

int main() {
    using charm::WakePress;
    WakePress wake;
    assert(wake.poll(true, true, true, 500, 300) == WakePress::Normal);
    wake.arm();
    assert(wake.poll(true, false, true, 500, 300) == WakePress::Wait);
    assert(wake.poll(true, true, true, 501, 300) == WakePress::Record);
    assert(wake.poll(true, true, true, 510, 300) == WakePress::Normal);
    assert(wake.poll(false, false, true, 600, 300) == WakePress::Normal);
    wake.arm();
    assert(wake.poll(true, true, true, 299, 300) == WakePress::Wait);
    assert(wake.poll(false, true, true, 300, 300) == WakePress::Wait);
    assert(wake.poll(false, false, true, 320, 300) == WakePress::Wait);
    assert(wake.poll(true, true, true, 500, 300) == WakePress::Normal);
    wake.arm();
    assert(wake.poll(true, true, false, 1000, 300) == WakePress::Wait);
    assert(wake.poll(false, false, false, 1200, 300) == WakePress::Wait);

    charm::RecoveryBuffer buffer;
    int16_t destination[5] = {0, 0, 0, 0, 42};
    const int16_t before[] = {-7, 3}, after[] = {15, -21};
    buffer.begin(nullptr, 4);
    buffer.append(before, 2, true);
    assert(!buffer.available() && !buffer.size());
    buffer.begin(destination, 4);
    buffer.append(before, 2, true);
    assert(buffer.available() && !buffer.full());
    buffer.append(after, 2, true);
    assert(buffer.available() && buffer.full() && buffer.size() == 4);
    assert(destination[0] == -7 && destination[1] == 3 && destination[2] == 15 && destination[3] == -21);
    buffer.append(after, 2, true);
    assert(!buffer.available() && destination[4] == 42);
    buffer.begin(destination, 4);
    buffer.append(before, 2, false);
    assert(buffer.full() && buffer.available());
    assert(destination[0] == -7 && destination[1] == -7 && destination[2] == 3 && destination[3] == 3);
}
