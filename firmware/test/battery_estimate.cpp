#include "battery_estimate.h"
#include <cassert>

int main() {
    charm::BatteryEstimate battery;
    assert(battery.update(-1, true) == -1);
    assert(battery.update(64, true) == 64);
    assert(battery.update(58, true) == 64);
    assert(battery.update(-1, true) == 64);
    assert(battery.update(64, true) == 64);
    for (int i = 0; i < 15; ++i) assert(battery.update(70, true) == 64);
    for (int i = 0; i < 15; ++i) battery.update(55, true);
    assert(battery.update(55, true) <= 57);
    for (int i = 0; i < 30; ++i) battery.update(0, true);
    assert(battery.update(0, true) == 0);
    for (int i = 0; i < 30; ++i) battery.update(100, false);
    assert(battery.update(100, false) == 100);
}
