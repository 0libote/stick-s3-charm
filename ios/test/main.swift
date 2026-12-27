import CryptoKit
import Foundation

let batteryReport: [UInt8] = [1, 8, 0, 1, 1, 4, 3, 2, 1, 9, 0, 0, 0, 180, 4, 2]
let report = batteryReport + [62, 3, 0xfa, 0xd4]
let updated = CharmDeviceInfo(Data(report))!
precondition(updated.version.description == "1.8.0" && updated.talkMode == .toggle)
precondition(updated.recordings == 0x01020304 && updated.audioErrors == 9)
precondition(updated.batteryPercent == 62 && updated.avatarChecksum == 0xd4fa)
precondition(updated.settings.powerOffTimeout == .minutes15)
precondition(updated.settings.command == Data([1, 180, 4, 2, 3, 0]))
var combo = updated.settings
combo.setLight(.lowBattery, enabled: true)
combo.animates = true
precondition(combo.command == Data([1, 180, 4, 0x13, 3, 0]))
combo.setLight(.listening, enabled: false)
precondition(combo.command == Data([1, 180, 4, 0x11, 3, 0]))

for length in [0, 13, 16, 17, 18, 19] {
    precondition(CharmDeviceInfo(Data(report.prefix(length))) == nil)
}
for (index, value) in [(1, 7), (3, 3), (3, 12), (3, 64), (4, 2), (13, 15), (14, 9), (15, 32), (17, 6)] {
    var invalid = report
    invalid[index] = UInt8(value)
    precondition(CharmDeviceInfo(Data(invalid)) == nil)
}
var displayReport = report
displayReport[1] = 9
displayReport[3] = 1 | (2 << 2) | 0x10 | 0x20
let displayInfo = CharmDeviceInfo(Data(displayReport))!
precondition(displayInfo.settings.layout == .minimal && displayInfo.settings.hideBattery && displayInfo.settings.keepConnected)
precondition(displayInfo.settings.command == Data([1, 180, 4, 2, 3, 14]))
for level: UInt8 in [0, 20, 100, 255] {
    let info = CharmDeviceInfo(Data(batteryReport + [level, 3, 0xfa, 0xd4]))!
    precondition(info.batteryPercent == (level == 255 ? nil : Int(level)))
    precondition(info.settings == updated.settings)
}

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
// The firmware test encodes this wire vector. Split it across reads to check decoder state.
let encodedAudio = Data([0x70, 0x7f, 0x7f, 0x5f, 0x0a])
var audioDecoder = StickAudioDecoder()
let firstAudio = audioDecoder.decode(encodedAudio.prefix(2))
let lastAudio = audioDecoder.decode(encodedAudio.dropFirst(2))
precondition(firstAudio + lastAudio == [0, 11, -19, 44, -92, 201, -430, 565, -97, 23])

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

func testReconciledHistory() {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let history = CharmHistory(directory: directory)
    let id = UUID()
    precondition(history.append("Buy coffee", engine: "Apple Speech", isPartial: true, offlineID: id))
    precondition(history.matching("shopping", filter: .partial).count == 1)
    let original = history.entries[0]
    history.toggleFavorite(id)
    history.setTags(" Home, home, Weekend ", for: id)
    history.append("Buy coffee", engine: "Apple Speech", isPartial: true)
    let reopened = CharmHistory(directory: directory)
    precondition(!reopened.append(" ", engine: "Apple Speech", offlineID: id, recovered: true))
    precondition(!reopened.append("Unrelated", engine: "Apple Speech", offlineID: id))
    precondition(reopened.append("Buy coffee tomorrow. Call Sam.", engine: "Apple Speech", offlineID: id, recovered: true))
    precondition(!reopened.append("Duplicate", engine: "Voz", offlineID: id, recovered: true))
    let saved = CharmHistory(directory: directory)
    precondition(saved.entries.count == 2 && saved.matching("", filter: .partial).count == 1)
    let result = saved.matching("weekend", filter: .favorites)
    precondition(result.count == 1 && result[0].id == id && result[0].date == original.date)
    precondition(result[0].labels == ["Home", "Weekend"] && !result[0].isPartial)
    precondition(result[0].title == "Buy coffee tomorrow" && result[0].text.hasSuffix("Call Sam."))
}
testReconciledHistory()

func testStreamRecovery() {
    let stream = VoiceTransfer(generation: 7, length: 0, complete: false)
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
    let polling = VoiceTransfer(generation: 1, length: 160, complete: true)
    precondition(polling.nextReadSize(notifying: false) == 160)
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

let batteryPacket = Data([1, 0, 90, 88, 16, 0, 0, 0, 29, 1, 0, 0, 160, 15, 140, 15, 4, 16, 99, 98])
let session = BatteryDiagnostics(batteryPacket)!
precondition(!session.active && session.start == 90 && session.end == 88)
precondition(session.awake == 16 && session.asleep == 285 && session.hourlyDrop == nil)
precondition(session.startMV == 4000 && session.endMV == 3980 && session.currentMV == 4100)
precondition(session.raw == 99 && session.level == 98)
var longSession = batteryPacket
longSession[1] = 1
longSession[8] = 0
longSession[9] = 14
precondition(BatteryDiagnostics(longSession)?.hourlyDrop == 2)
let noSession = Data([1, 0, 255, 255] + Array(repeating: UInt8(0), count: 14) + [255, 255])
precondition(BatteryDiagnostics(noSession)?.start == nil && BatteryDiagnostics(noSession) != nil)
precondition(BatteryDiagnostics(batteryPacket.dropLast()) == nil)
for (index, value) in [(0, 2), (1, 2), (2, 255), (3, 101), (19, 200)] {
    var invalid = batteryPacket
    invalid[index] = UInt8(value)
    precondition(BatteryDiagnostics(invalid) == nil)
}

var power = updated.settings
power.timeout = .never
precondition(!power.canEnterStandby)
power.powerOffTimeout = .minute1
for timeout in StickSettings.ScreenTimeout.allCases {
    power.timeout = timeout
    precondition(power.canEnterStandby == (timeout == .seconds15 || timeout == .seconds30))
}
power.powerOffTimeout = .never
precondition(power.canEnterStandby)
power.keepConnected = true
precondition(power.powerSummary.contains("Bluetooth"))
power.keepConnected = false
precondition(power.powerSummary.contains("sync"))
