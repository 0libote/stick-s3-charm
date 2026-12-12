import CryptoKit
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
precondition(Set(avatars.map(\.name)).isSuperset(of: ["Sprout", "Orbit", "Ember", "Miso", "Echo", "Bun", "Inky", "Snap", "Wisp"]))
let motions = AvatarMotion.library(URL(fileURLWithPath: "avatars", isDirectory: true))
precondition(motions.count >= 9)
for avatar in avatars {
    guard let motion = motions[avatar.packet] else { continue }
    precondition(motion.steps.count == 20 && motion.steps.last == [0, 0, 0])
    for pixels in motion.poses {
        var pose = avatar
        pose.pixels = pixels
        precondition(pose.isValid && pose != avatar)
    }
}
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
displayReport[3] |= 0x20
precondition(CharmDeviceInfo(Data(displayReport), includesLayout: true) == nil)
displayReport[1] = 7
let standby = CharmDeviceInfo(Data(displayReport), includesLayout: true)!
precondition(standby.supportsStandby && standby.settings.keepConnected && standby.settings.hideBattery)
precondition(standby.settings.command(includePowerOff: true, includeLayout: true) == Data([1, 180, 4, 2, 3, 14]))
precondition(!displayInfo.supportsStandby && !displayInfo.settings.keepConnected)
precondition(!standby.supportsWakeRecording)
displayReport[1] = 8
precondition(CharmDeviceInfo(Data(displayReport), includesLayout: true)!.supportsWakeRecording)
displayReport[3] = 1 | (3 << 2)
precondition(CharmDeviceInfo(Data(displayReport), includesLayout: true) == nil)

let encodedAudio = Data([0x70, 0x7f, 0x7f, 0x5f, 0x0a])
var audioDecoder = StickAudioDecoder(format: .imaAdpcm)
let firstAudio = audioDecoder.decode(encodedAudio.prefix(2))
let lastAudio = audioDecoder.decode(encodedAudio.dropFirst(2))
precondition(firstAudio + lastAudio == [0, 11, -19, 44, -92, 201, -430, 565, -97, 23])
var legacyAudioDecoder = StickAudioDecoder(format: .muLaw)
precondition(legacyAudioDecoder.decode(Data([0xff, 0x00, 0x80])) == [0, -32124, 32124])

func testHistory() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let history = CharmHistory(directory: directory)
    precondition(!history.readFailed && history.entries.isEmpty)
    history.append("  \n", engine: "Apple Speech")
    history.append("Buy coffee", engine: "Apple Speech")
    history.append("Call Sam", engine: "Voz", isPartial: true)
    precondition(history.entries.count == 2 && !history.saveFailed)

    // A missing favourite field is the original on-disk format.
    let reopened = CharmHistory(directory: directory)
    precondition(!reopened.readFailed && reopened.entries.count == 2)
    let partial = reopened.matching(" sam ", filter: .partial)
    precondition(partial.count == 1 && partial[0].isPartial)
    precondition(reopened.matching("coffee", filter: .partial).isEmpty)
    precondition(reopened.matching("VOZ", filter: .all).count == 1)
    let id = partial[0].id
    reopened.toggleFavorite(id)
    let saved = CharmHistory(directory: directory)
    precondition(saved.matching("", filter: .favorites).map(\.id) == [id])
    saved.toggleFavorite(id)
    precondition(CharmHistory(directory: directory).matching("", filter: .favorites).isEmpty)
    saved.delete(id)
    precondition(CharmHistory(directory: directory).entries.map(\.text) == ["Buy coffee"])

    try Data("invalid".utf8).write(to: directory.appending(path: "broken.json"))
    let damaged = CharmHistory(directory: directory)
    precondition(damaged.readFailed && damaged.entries.count == 1)
    damaged.clear()
    precondition(damaged.entries.isEmpty && !damaged.readFailed && damaged.editError == nil)
    let cleared = CharmHistory(directory: directory)
    precondition(cleared.entries.isEmpty && !cleared.readFailed)
    cleared.append("After clear", engine: "Apple Speech")
    precondition(CharmHistory(directory: directory).entries.count == 1)
}
try testHistory()

func testStreamRecovery() {
    let stream = VoiceTransfer(generation: 7, length: 0, live: true, complete: false, format: .imaAdpcm)
    func packet(_ index: UInt8, generation: UInt8 = 7) -> Data {
        let start = Int(index) * 480
        return Data([generation, 0, 0, 0, UInt8(truncatingIfNeeded: start), UInt8(start >> 8), 0, 0])
            + Data(repeating: index, count: 480)
    }
    guard case .ignored = stream.receive(packet(0, generation: 6), notifying: true),
          case .audio(let first) = stream.receive(packet(0), notifying: true),
          case .ignored = stream.receive(packet(0), notifying: true),
          case .gap = stream.receive(packet(2), notifying: true) else { preconditionFailure() }
    precondition(first.count == 480 && stream.offset == 480 && stream.nextReadSize(notifying: true) == 0)
    stream.length = 1920
    stream.pendingBytes = stream.nextReadSize(notifying: true)
    precondition(stream.pendingBytes == 480 && stream.nextReadSize(notifying: true) == 0)
    guard case .ignored = stream.receive(packet(3), notifying: true) else { preconditionFailure() }
    for index in 1...3 {
        let raw = Data(repeating: UInt8(index), count: 480)
        guard case .audio(let bytes) = stream.receive(raw, notifying: true) else { preconditionFailure() }
        precondition(bytes == raw && stream.offset == (index + 1) * 480)
        stream.pendingBytes = stream.nextReadSize(notifying: true)
    }
    precondition(stream.pendingBytes == 0 && !stream.waitingForTail)
    stream.length += 160
    stream.complete = true
    precondition(stream.waitingForTail)
    stream.requestRecovery(through: stream.length)
    stream.pendingBytes = stream.nextReadSize(notifying: true)
    precondition(stream.pendingBytes == 160)
    guard case .audio = stream.receive(Data(repeating: 1, count: 160), notifying: true) else { preconditionFailure() }
    precondition(stream.offset == stream.length && !stream.waitingForTail)
    let legacy = VoiceTransfer(generation: 1, length: 120, live: false, complete: true, format: .muLaw)
    precondition(legacy.nextReadSize(notifying: false) == 120)
}
testStreamRecovery()

func testOfflineAudio() throws {
    let payload = Data(repeating: 0, count: 640)
    let id = UUID()
    let key = withUnsafeBytes(of: id.uuid) { Data($0) }
    let header = Data([5, 2]) + key + Data([128, 2, 0, 0]) + Data(SHA256.hash(data: payload))
    precondition(OfflineClip(header.dropLast()) == nil)
    var clip = OfflineClip(header)!
    precondition(!clip.recovered)
    var recovered = header
    recovered[0] = 7
    precondition(OfflineClip(recovered)?.recovered == true)
    recovered[0] = 6
    precondition(OfflineClip(recovered) == nil)
    precondition(clip.id == id && clip.identifier == key && clip.count == 2)
    precondition(!clip.append(Data([6, 0])))
    precondition(clip.append(Data([6]) + payload.prefix(480)) && clip.decoded() == nil)
    var damaged = clip
    precondition(damaged.append(Data([6]) + Data(repeating: 1, count: 160)) && damaged.decoded() == nil)
    precondition(clip.append(Data([6]) + payload.suffix(160)))
    precondition(clip.decoded() == Data(repeating: 0, count: 2560))

    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let history = CharmHistory(directory: directory)
    precondition(!history.append(" ", engine: "Apple Speech", offlineID: id))
    precondition(history.append("Offline", engine: "Apple Speech", offlineID: id))
    let reopened = CharmHistory(directory: directory)
    precondition(reopened.entries.first?.id == id)
    precondition(!reopened.append("Duplicate", engine: "Apple Speech", offlineID: id))
    precondition(reopened.entries.count == 1)
    let unwritable = CharmHistory(directory: directory.appending(path: id.uuidString + ".json"))
    precondition(!unwritable.append("Retry", engine: "Voz", offlineID: UUID()))
    precondition(unwritable.entries.isEmpty)
}
try testOfflineAudio()
