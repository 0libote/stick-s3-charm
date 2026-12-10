import Foundation

struct CharmAvatar: Codable, Equatable {
    enum Tint: String, Codable, CaseIterable, Identifiable {
        case ice, mint, amber, lavender
        var id: Self { self }
    }

    static let side = 12
    static let classicPacket = Data([0xA1, 0] + Array(repeating: 0, count: 18))

    var version = 1
    var name: String
    var color: Tint
    var pixels: [String]

    var isValid: Bool {
        version == 1 && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 40 &&
            !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) &&
            pixels.count == Self.side &&
            pixels.allSatisfy { $0.utf8.count == Self.side && $0.utf8.allSatisfy { $0 == 35 || $0 == 46 } } &&
            pixels.contains { $0.contains("#") }
    }

    var packet: Data {
        precondition(isValid)
        var bytes: [UInt8] = [0xA1, UInt8(Tint.allCases.firstIndex(of: color)!)] + Array(repeating: 0, count: 18)
        for (index, pixel) in pixels.joined().utf8.enumerated() where pixel == 35 {
            bytes[2 + index / 8] |= 0x80 >> (index % 8)
        }
        return Data(bytes)
    }

    static func checksum(_ packet: Data) -> UInt16 {
        packet.reduce(UInt16(0xffff)) { state, byte in
            var crc = state ^ (UInt16(byte) << 8)
            for _ in 0..<8 { crc = (crc << 1) ^ ((crc & 0x8000) == 0 ? 0 : 0x1021) }
            return crc
        }
    }

    static func read(_ data: Data) throws -> Self {
        guard data.count <= 4096 else { throw CocoaError(.fileReadCorruptFile) }
        let avatar = try JSONDecoder().decode(Self.self, from: data)
        guard avatar.isValid else { throw CocoaError(.fileReadCorruptFile) }
        return avatar
    }

    static func library(_ directory: URL) -> [Self] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { file in
                guard let data = try? Data(contentsOf: file) else { return nil }
                return try? read(data)
            }
    }
}
