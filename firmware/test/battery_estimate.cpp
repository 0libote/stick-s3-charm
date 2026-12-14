#include "battery_estimate.h"
#include <cassert>

int main() {
    assert(charm::lipoPercent(0) == -1);
    assert(charm::lipoPercent(-1) == -1);
    assert(charm::lipoPercent(3200) == 0);
    assert(charm::lipoPercent(3300) == 0);
    assert(charm::lipoPercent(3350) == 2);
    assert(charm::lipoPercent(3500) == 11);
    assert(charm::lipoPercent(3550) == 15);
    assert(charm::lipoPercent(3650) == 25);
    assert(charm::lipoPercent(3750) == 37);
    assert(charm::lipoPercent(3800) == 45);
    assert(charm::lipoPercent(3950) == 65);
    assert(charm::lipoPercent(4150) == 93);
    assert(charm::lipoPercent(4200) == 100);
    assert(charm::lipoPercent(4300) == 100);

    charm::BatteryEstimate battery;
    assert(battery.update(-1, true) == -1);
    assert(battery.update(64, true) == 64);
    assert(battery.update(0, true) == 64);
    assert(battery.update(-1, true) == 64);
    assert(battery.update(64, true) == 64);
    assert(battery.update(100, true) == 64);
    assert(battery.update(64, true) == 64);
    assert(battery.update(64, true) == 64);
    for (int i = 0; i < 3; ++i) assert(battery.update(70, true) == 64);
    for (int i = 0; i < 15; ++i) battery.update(70, true);
    assert(battery.update(70, true) == 69);
    for (int i = 0; i < 15; ++i) battery.update(55, true);
    assert(battery.update(55, true) <= 57);
    for (int i = 0; i < 30; ++i) battery.update(0, true);
    assert(battery.update(0, true) == 0);
    for (int i = 0; i < 30; ++i) battery.update(100, false);
    assert(battery.update(100, false) == 100);

    charm::BatterySession session;
    session.sample(500, false, 4100, 100);
    session.sample(1000, true, 4000, 90);
    session.advance(16000);
    session.wake(285000);
    session.sample(500, true, 3980, 88);
    session.sample(1000, false, 4120, 98);
    session.advance(20000);
    assert(!session.active && session.awakeMs == 16000 && session.sleepMs == 285000);
    assert(session.startMv == 4000 && session.endMv == 3980);
    assert(session.startPercent == 90 && session.endPercent == 88);
    const std::array<uint8_t, 20> expected = {1, 0, 90, 88, 16, 0, 0, 0, 29, 1, 0, 0,
        160, 15, 140, 15, 4, 16, 99, 98};
    assert(session.report(4100, 99, 98) == expected);
    const auto empty = charm::BatterySession{}.report(-1, -1, -1);
    assert(empty[2] == 255 && empty[16] == 0 && empty[19] == 255);
    session.sample(UINT32_MAX - 9, true, 3900, 75);
    session.sample(10, true, 0, -1);
    assert(session.awakeMs == 20 && session.sleepMs == 0 && session.endMv == 3900);
}
