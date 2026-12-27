import Foundation

enum TalkMode: UInt8, CaseIterable, Identifiable {
    case pushToTalk, toggle, both
    var id: Self { self }

    var title: String {
        switch self {
        case .pushToTalk: "Push to talk"
        case .toggle: "Toggle"
        case .both: "Both"
        }
    }

    var instruction: String {
        switch self {
        case .pushToTalk: "Hold the blue button to talk. Release to finish."
        case .toggle: "Tap the blue button to start. Tap again to finish."
        case .both: "Tap to start or stop hands-free recording, or hold to talk and release to finish."
        }
    }
}

struct StickSettings: Equatable {
    enum DisplayLayout: UInt8, CaseIterable, Identifiable {
        case focus, classic, minimal
        var id: Self { self }

        var title: String {
            switch self {
            case .focus: "Focus"
            case .classic: "Classic"
            case .minimal: "Minimal"
            }
        }
    }

    enum ScreenTimeout: UInt8, CaseIterable, Identifiable {
        case never, seconds15, seconds30, minute1, minutes2
        var id: Self { self }

        var title: String {
            switch self {
            case .never: "Never"
            case .seconds15: "15 seconds"
            case .seconds30: "30 seconds"
            case .minute1: "1 minute"
            case .minutes2: "2 minutes"
            }
        }
    }

    enum PowerOffTimeout: UInt8, CaseIterable, Identifiable {
        case never, minute1, minutes5, minutes15, minutes30, hour1
        var id: Self { self }

        var title: String {
            switch self {
            case .never: "Never"
            case .minute1: "1 minute"
            case .minutes5: "5 minutes"
            case .minutes15: "15 minutes"
            case .minutes30: "30 minutes"
            case .hour1: "1 hour"
            }
        }
    }

    enum LightCondition: String, CaseIterable, Identifiable {
        case listening = "Listening"
        case sending = "Sending to phone"
        case connected = "Phone connected"
        case lowBattery = "Battery at 20% or less"
        var id: Self { self }

        var bit: UInt8 {
            switch self {
            case .listening: 1 << 1
            case .sending: 1 << 2
            case .connected: 1 << 3
            case .lowBattery: 1 << 4
            }
        }
    }

    var mode: TalkMode
    var brightness: UInt8
    var timeout: ScreenTimeout
    var flags: UInt8
    var powerOffTimeout: PowerOffTimeout = .never
    var layout: DisplayLayout = .focus
    var hideBattery = false
    var keepConnected = false

    var canEnterStandby: Bool {
        timeout != .never && !(powerOffTimeout == .minute1 && (timeout == .minute1 || timeout == .minutes2))
    }

    var powerSummary: String {
        let standby: String
        if timeout == .never {
            standby = "The screen stays on. Choose a screen timeout to enable standby."
        } else if !canEnterStandby {
            standby = "The Stick powers off before standby can start. Choose a shorter screen timeout or a longer power-off delay."
        } else if keepConnected {
            standby = "After \(timeout.title) of inactivity the screen turns off and Bluetooth stays available."
        } else {
            standby = "After \(timeout.title) of inactivity the Stick can sleep. Pending clips get at least one minute to sync unless the Stick powers off first."
        }
        if powerOffTimeout == .never {
            return standby + " The Stick won’t power off automatically."
        }
        return standby + " After \(powerOffTimeout.title) from the last activity, the Stick shuts down. Use the side power button to restart."
    }

    var animates: Bool {
        get { flags & 1 != 0 }
        set { flags = newValue ? flags | 1 : flags & ~1 }
    }

    var command: Data {
        let display = layout.rawValue | (hideBattery ? 4 : 0) | (keepConnected ? 8 : 0)
        return Data([mode.rawValue, brightness, timeout.rawValue, flags, powerOffTimeout.rawValue, display])
    }

    func lightEnabled(_ condition: LightCondition) -> Bool { flags & condition.bit != 0 }

    mutating func setLight(_ condition: LightCondition, enabled: Bool) {
        flags = enabled ? flags | condition.bit : flags & ~condition.bit
    }
}

struct CharmDeviceInfo {
    let version: Version
    let settings: StickSettings
    static let minimumFirmware = Version(components: [1, 8, 0])
    var talkMode: TalkMode { settings.mode }
    let recordings: UInt32
    let audioErrors: UInt32
    let batteryPercent: Int?
    let avatarChecksum: UInt16

    init?(_ data: Data) {
        let bytes = Array(data)
        guard bytes.count == 20, bytes[3] & 0xc0 == 0, bytes[4] <= 1,
              let mode = TalkMode(rawValue: bytes[3] & 3),
              let layout = StickSettings.DisplayLayout(rawValue: bytes[3] >> 2 & 3),
              bytes[13] >= 16, let timeout = StickSettings.ScreenTimeout(rawValue: bytes[14]),
              bytes[15] & 0xe0 == 0, let powerOff = StickSettings.PowerOffTimeout(rawValue: bytes[17]) else { return nil }
        version = Version(components: bytes.prefix(3).map(Int.init))
        guard version >= Self.minimumFirmware else { return nil }
        settings = StickSettings(mode: mode, brightness: bytes[13], timeout: timeout,
                                 flags: bytes[15], powerOffTimeout: powerOff, layout: layout,
                                 hideBattery: bytes[3] & 0x10 != 0, keepConnected: bytes[3] & 0x20 != 0)
        batteryPercent = bytes[16] <= 100 ? Int(bytes[16]) : nil
        avatarChecksum = UInt16(bytes[18]) | (UInt16(bytes[19]) << 8)
        recordings = bytes[5..<9].reversed().reduce(0) { ($0 << 8) | UInt32($1) }
        audioErrors = bytes[9..<13].reversed().reduce(0) { ($0 << 8) | UInt32($1) }
    }
}

struct Version: Decodable, Comparable, CustomStringConvertible {
    let components: [Int]
    var description: String { components.map(String.init).joined(separator: ".") }

    init(components: [Int]) { self.components = components }

    init?(_ string: String) {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { Int($0) }
        guard parts.count == 3, numbers.count == 3, numbers.allSatisfy({ (0...65535).contains($0) }) else { return nil }
        self.init(components: numbers)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let version = Version(try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected a numeric version.")
        }
        self = version
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.components.lexicographicallyPrecedes(rhs.components)
    }
}


struct BatteryDiagnostics {
    static let minimumFirmware = Version(components: [1, 8, 2])
    let received = Date()
    let active: Bool
    let awake, asleep, startMV, endMV, currentMV: Int
    let start, end, raw, level: Int?

    var duration: Int { awake + asleep }
    var hourlyDrop: Double? {
        guard duration >= 1800, let start, let end, start >= end else { return nil }
        return Double(start - end) * 3600 / Double(duration)
    }

    init?(_ data: Data) {
        let b = Array(data)
        guard b.count == 20, b[0] == 1, b[1] <= 1,
              [2, 3, 18, 19].allSatisfy({ b[$0] <= 100 || b[$0] == 255 }) else { return nil }
        func number(_ index: Int, _ count: Int = 2) -> Int {
            b[index..<(index + count)].reversed().reduce(0) { ($0 << 8) | Int($1) }
        }
        func percent(_ index: Int) -> Int? { b[index] == 255 ? nil : Int(b[index]) }
        active = b[1] == 1
        start = percent(2)
        end = percent(3)
        awake = number(4, 4)
        asleep = number(8, 4)
        startMV = number(12)
        endMV = number(14)
        currentMV = number(16)
        raw = percent(18)
        level = percent(19)
        guard (start != nil && end != nil && startMV > 0 && endMV > 0) ||
            (!active && start == nil && end == nil && startMV == 0 && endMV == 0 && duration == 0) else { return nil }
    }
}
