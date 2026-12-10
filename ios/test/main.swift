import Foundation

let legacy = CharmDeviceInfo(Data([1, 1, 2, 2, 1, 4, 3, 2, 1, 9, 0, 0, 0]))!
precondition(!legacy.supportsCustomSettings && legacy.powerSaving && legacy.talkMode == .both)
precondition(legacy.recordings == 0x01020304 && legacy.audioErrors == 9)
let updated = CharmDeviceInfo(Data([1, 2, 0, 1, 1, 4, 0, 0, 0, 0, 0, 0, 0, 180, 4, 2]))!
precondition(updated.supportsCustomSettings && updated.version.description == "1.2.0")
precondition(updated.settings.command == Data([1, 180, 4, 2]))
var combo = updated.settings
combo.setLight(.lowBattery, enabled: true)
combo.animates = true
precondition(combo.command == Data([1, 180, 4, 0x13]))
combo.setLight(.listening, enabled: false)
precondition(combo.command == Data([1, 180, 4, 0x11]))
precondition(CharmDeviceInfo(Data([1, 2, 0, 1, 1, 4, 0, 0, 0, 0, 0, 0, 0, 180, 9, 2])) == nil)


precondition(legacy.batteryPercent == nil && updated.batteryPercent == nil)
let batteryReport: [UInt8] = [1, 2, 2, 1, 1, 4, 0, 0, 0, 0, 0, 0, 0, 180, 4, 2]
for level: UInt8 in [0, 20, 100] {
    let info = CharmDeviceInfo(Data(batteryReport + [level]))
    precondition(info?.batteryPercent == Int(level))
    precondition(info?.settings == updated.settings)
}
precondition(CharmDeviceInfo(Data(batteryReport + [255]))?.batteryPercent == nil)
