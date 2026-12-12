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

    var animates: Bool {
        get { flags & 1 != 0 }
        set { flags = newValue ? flags | 1 : flags & ~1 }
    }

    func command(includePowerOff: Bool, includeLayout: Bool = false) -> Data {
        var data = Data([mode.rawValue, brightness, timeout.rawValue, flags])
        if includePowerOff || includeLayout { data.append(powerOffTimeout.rawValue) }
        if includeLayout { data.append(layout.rawValue | (hideBattery ? 4 : 0) | (keepConnected ? 8 : 0)) }
        return data
    }

    static func legacy(mode: TalkMode, saving: Bool) -> Self {
        Self(mode: mode, brightness: saving ? 65 : 100, timeout: saving ? .seconds30 : .never, flags: saving ? 0 : 1)
    }

    func lightEnabled(_ condition: LightCondition) -> Bool { flags & condition.bit != 0 }

    mutating func setLight(_ condition: LightCondition, enabled: Bool) {
        flags = enabled ? flags | condition.bit : flags & ~condition.bit
    }
}

struct CharmDeviceInfo {
    let version: Version
    let settings: StickSettings
    let supportsCustomSettings: Bool
    let supportsPowerOff: Bool
    let supportsDisplayLayout: Bool
    var supportsStandby: Bool { supportsDisplayLayout && version >= Version(components: [1, 7, 0]) }
    var supportsWakeRecording: Bool { supportsStandby && version >= Version(components: [1, 8, 0]) }
    var talkMode: TalkMode { settings.mode }
    var powerSaving: Bool { settings.timeout != .never }
    let recordings: UInt32
    let audioErrors: UInt32
    let batteryPercent: Int?
    let avatarChecksum: UInt16?

    init?(_ data: Data, includesLayout: Bool = false) {
        let bytes = Array(data)
        guard [13, 16, 17, 18, 20].contains(bytes.count),
              let mode = TalkMode(rawValue: includesLayout ? bytes[3] & 3 : bytes[3]), bytes[4] <= 1,
              !includesLayout || (bytes.count == 20 && bytes[3] & 0xc0 == 0),
              let layout = StickSettings.DisplayLayout(rawValue: includesLayout ? bytes[3] >> 2 & 3 : 0) else { return nil }
        supportsDisplayLayout = includesLayout
        supportsCustomSettings = bytes.count >= 16
        supportsPowerOff = bytes.count >= 18
        if supportsCustomSettings {
            guard bytes[13] >= 16, let timeout = StickSettings.ScreenTimeout(rawValue: bytes[14]),
                  bytes[15] & 0xe0 == 0 else { return nil }
            let powerOffValue = supportsPowerOff ? bytes[17] : 0
            guard let powerOff = StickSettings.PowerOffTimeout(rawValue: powerOffValue) else { return nil }
            settings = StickSettings(mode: mode, brightness: bytes[13], timeout: timeout,
                                     flags: bytes[15], powerOffTimeout: powerOff, layout: layout,
                                     hideBattery: includesLayout && bytes[3] & 0x10 != 0,
                                     keepConnected: includesLayout && bytes[3] & 0x20 != 0)
        } else {
            settings = .legacy(mode: mode, saving: bytes[4] == 1)
        }
        batteryPercent = bytes.count >= 17 && bytes[16] <= 100 ? Int(bytes[16]) : nil
        avatarChecksum = bytes.count == 20 ? UInt16(bytes[18]) | (UInt16(bytes[19]) << 8) : nil
        version = Version(components: bytes.prefix(3).map(Int.init))
        if settings.keepConnected && version < Version(components: [1, 7, 0]) { return nil }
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

