import Foundation

let legacy = CharmDeviceInfo(Data([1, 1, 2, 2, 1, 4, 3, 2, 1, 9, 0, 0, 0]))!
precondition(!legacy.supportsCustomSettings && legacy.powerSaving && legacy.talkMode == .both)
precondition(legacy.recordings == 0x01020304 && legacy.audioErrors == 9)
let updated = CharmDeviceInfo(Data([1, 2, 0, 1, 1, 4, 0, 0, 0, 0, 0, 0, 0, 180, 4, 2]))!
precondition(updated.supportsCustomSettings && updated.version.description == "1.2.0")
precondition(updated.settings.command(includePowerOff: false) == Data([1, 180, 4, 2]))
var combo = updated.settings
combo.setLight(.lowBattery, enabled: true)
combo.animates = true
precondition(combo.command(includePowerOff: false) == Data([1, 180, 4, 0x13]))
combo.setLight(.listening, enabled: false)
precondition(combo.command(includePowerOff: false) == Data([1, 180, 4, 0x11]))
precondition(CharmDeviceInfo(Data([1, 2, 0, 1, 1, 4, 0, 0, 0, 0, 0, 0, 0, 180, 9, 2])) == nil)


precondition(legacy.batteryPercent == nil && updated.batteryPercent == nil)
let batteryReport: [UInt8] = [1, 2, 2, 1, 1, 4, 0, 0, 0, 0, 0, 0, 0, 180, 4, 2]
for level: UInt8 in [0, 20, 100] {
    let info = CharmDeviceInfo(Data(batteryReport + [level]))
    precondition(info?.batteryPercent == Int(level))
    precondition(info?.settings == updated.settings)
}
precondition(CharmDeviceInfo(Data(batteryReport + [255]))?.batteryPercent == nil)


let powerReport = CharmDeviceInfo(Data(batteryReport + [62, 3]))!
precondition(powerReport.supportsPowerOff && powerReport.batteryPercent == 62)
precondition(powerReport.settings.powerOffTimeout == .minutes15)
precondition(powerReport.settings.command(includePowerOff: true) == Data([1, 180, 4, 2, 3]))
precondition(CharmDeviceInfo(Data(batteryReport + [62, 6])) == nil)


let avatars = CharmAvatar.library(URL(fileURLWithPath: "avatars", isDirectory: true))
precondition(Set(avatars.map(\.name)).isSuperset(of: ["Sprout", "Orbit", "Ember"]))
let sprout = avatars.first(where: { $0.name == "Sprout" })!
precondition(sprout.packet.count == 20 && sprout.packet.prefix(2) == Data([0xa1, 1]))
precondition(CharmAvatar.checksum(sprout.packet) == 0xd4fa)
let roundTrip = try CharmAvatar.read(JSONEncoder().encode(sprout))
precondition(roundTrip == sprout)
var invalidAvatar = sprout
invalidAvatar.pixels[0] = "????????????"
precondition((try? CharmAvatar.read(JSONEncoder().encode(invalidAvatar))) == nil)
let avatarInfo = CharmDeviceInfo(Data(batteryReport + [62, 3, 0xfa, 0xd4]))!
precondition(avatarInfo.supportsPowerOff && avatarInfo.batteryPercent == 62 && avatarInfo.avatarChecksum == 0xd4fa)

// The firmware test encodes this wire vector. Split it across reads to check decoder state.
var displayReport = batteryReport + [62, 3, 0xfa, 0xd4]
displayReport[3] = 1 | (2 << 2) | 0x10
let displayInfo = CharmDeviceInfo(Data(displayReport), includesLayout: true)!
precondition(displayInfo.supportsDisplayLayout && !avatarInfo.supportsDisplayLayout)
precondition(displayInfo.settings.layout == .minimal && displayInfo.settings.hideBattery)
precondition(displayInfo.settings.command(includePowerOff: true, includeLayout: true) == Data([1, 180, 4, 2, 3, 6]))
precondition(displayInfo.settings.command(includePowerOff: true) == Data([1, 180, 4, 2, 3]))
precondition(CharmDeviceInfo(Data(displayReport)) == nil)
displayReport[3] = 1 | (3 << 2)
precondition(CharmDeviceInfo(Data(displayReport), includesLayout: true) == nil)

let encodedAudio = Data([0x70, 0x7f, 0x7f, 0x5f, 0x0a])
var audioDecoder = StickAudioDecoder(format: .imaAdpcm)
let firstAudio = audioDecoder.decode(encodedAudio.prefix(2))
let lastAudio = audioDecoder.decode(encodedAudio.dropFirst(2))
precondition(firstAudio + lastAudio == [0, 11, -19, 44, -92, 201, -430, 565, -97, 23])
var legacyAudioDecoder = StickAudioDecoder(format: .muLaw)
precondition(legacyAudioDecoder.decode(Data([0xff, 0x00, 0x80])) == [0, -32124, 32124])
