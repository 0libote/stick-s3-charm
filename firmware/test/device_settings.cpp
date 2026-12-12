#include <cassert>
#include "device_settings.h"
using namespace charm;
constexpr auto legacy = DeviceSettings::fromLegacy(2, true);
constexpr auto alwaysOn = DeviceSettings::fromLegacy(0, false);
constexpr DeviceSettings custom{1, 180, 1, ledListening | ledLowBattery, 1};
int main() {
    constexpr DeviceSettings display{2, 180, 4, animation, 3, DisplayLayout::Minimal, true};
    constexpr auto restored = DeviceSettings::decode(display.encode());
    static_assert(restored.valid() && restored.encode() == display.encode(), "Display options round-trip");
    static_assert(restored.talkMode == 2 && restored.layout == DisplayLayout::Minimal && restored.hideBattery,
                  "Display options preserve talk mode");
    static_assert(legacy.layout == DisplayLayout::Focus && !legacy.hideBattery, "Legacy display defaults");
    static_assert(!DeviceSettings{0, 65, 0, 0, 0, DisplayLayout(3)}.valid(), "Unknown layout");
    assert(legacy.valid() && legacy.screenBrightness(14999) == 65);
    assert(legacy.screenBrightness(15000) == 16 && legacy.screenBrightness(30000) == 0);
    assert(alwaysOn.screenBrightness(UINT32_MAX) == 100);
    assert(custom.valid() && DeviceSettings::decode(custom.encode()).encode() == custom.encode());
    assert(!legacy.shouldStandby(29999, true, false) && legacy.shouldStandby(30000, true, false));
    assert(custom.shouldStandby(15000, true, false) && custom.shutdownDelayUs(15000) == 45000000ULL);
    assert(!custom.shouldStandby(15000, true, true));
    assert(!legacy.shouldStandby(59999, true, true));
    assert(legacy.shouldStandby(60000, true, true) && legacy.shutdownDelayUs(60000) == 0);
    assert(!legacy.shouldStandby(60000, false, false) && !alwaysOn.shouldStandby(3600000, true, false));
    assert(!display.shouldStandby(119999, true, false) && display.shouldStandby(120000, true, true));
    assert(display.shutdownDelayUs(120000) == 780000000ULL);
    assert(!custom.shouldStandby(60000, true, true) && custom.shutdownDelayUs(61000) == 0);
    constexpr DeviceSettings connected{2, 65, 1, ledListening, 2, DisplayLayout::Classic, true, true};
    constexpr auto saved = DeviceSettings::decode(connected.encode());
    static_assert(saved.keepConnected && saved.displayOptions() == 13, "Keep connected round-trip");
    assert(!saved.shouldStandby(60000, true, true) && saved.shouldPowerOff(300000));
    assert(!legacy.shouldPowerOff(UINT32_MAX));
    assert(!custom.shouldPowerOff(59999) && custom.shouldPowerOff(60000));
    assert(DeviceSettings::decode(legacy.encode()).powerOffTimeout == 0);
    assert((!DeviceSettings{0, 180, 1, 0, 6}.valid()));
    assert(custom.screenBrightness(7500) == 45 && custom.screenBrightness(15000) == 0);
    assert(custom.statusLight(true, false, false, 100));
    assert(custom.statusLight(false, false, false, 20));
    assert(!custom.statusLight(false, true, true, 21));
    assert(!custom.statusLight(false, true, true, -1));
    assert(!legacy.statusLight(true, true, true, 0));
    assert((!DeviceSettings{3, 180, 1, 0, 0}.valid()));
    assert((!DeviceSettings{0, 15, 1, 0, 0}.valid()));
    assert((!DeviceSettings{0, 180, 5, 0, 0}.valid()));
    assert((!DeviceSettings{0, 180, 1, 32, 0}.valid()));
}
