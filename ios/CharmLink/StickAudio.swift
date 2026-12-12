import CryptoKit
import Foundation

enum StickAudioFormat: UInt32 {
    case muLaw = 8_000
    case imaAdpcm = 16_000

    var samplesPerByte: Int { self == .imaAdpcm ? 2 : 1 }
}

struct StickAudioDecoder {
    let format: StickAudioFormat
    private var predictor = 0
    private var index = 0

    init(format: StickAudioFormat) {
        self.format = format
    }

    mutating func decode(_ bytes: Data) -> [Int16] {
        switch format {
        case .muLaw:
            return bytes.map { byte in
                let code = Int(~byte)
                let magnitude = (((code & 15) << 3) + 132) << ((code >> 4) & 7)
                return Int16(code & 128 == 0 ? magnitude - 132 : 132 - magnitude)
            }
        case .imaAdpcm:
            var samples: [Int16] = []
            samples.reserveCapacity(bytes.count * format.samplesPerByte)
            for byte in bytes {
                samples.append(decodeNibble(Int(byte & 15)))
                samples.append(decodeNibble(Int(byte >> 4)))
            }
            return samples
        }
    }

    private mutating func decodeNibble(_ code: Int) -> Int16 {
        let step = Self.steps[index]
        var delta = step >> 3
        if code & 4 != 0 { delta += step }
        if code & 2 != 0 { delta += step >> 1 }
        if code & 1 != 0 { delta += step >> 2 }
        predictor = min(32_767, max(-32_768, predictor + (code & 8 == 0 ? delta : -delta)))
        index = min(88, max(0, index + Self.adjustment[code & 7]))
        return Int16(predictor)
    }

    private static let adjustment = [-1, -1, -1, -1, 2, 4, 6, 8]
    private static let steps = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37,
        41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143, 157, 173,
        190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658,
        724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066,
        2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894,
        6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289,
        16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767
    ]
}

final class VoiceTransfer {
    let generation: UInt32
    var length: Int
    let live: Bool
    let format: StickAudioFormat
    var complete: Bool
    var offset = 0
    var pendingBytes = 0
    var audio = Data()
    var displayedPercentage = 0

    init(generation: UInt32, length: Int, live: Bool, complete: Bool, format: StickAudioFormat) {
        self.generation = generation
        self.length = length
        self.live = live
        self.format = format
        self.complete = complete
        if !live { audio.reserveCapacity(length) }
    }

    static let chunkBytes = 480
    private var recoverThrough = 0

    // Notifications can outrun the periodic length report. Remember the entire
    // skipped range, including notifications that arrive during a read.
    func requestRecovery(through end: Int) {
        recoverThrough = max(recoverThrough, end)
    }

    func nextReadSize(notifying: Bool) -> Int {
        guard pendingBytes == 0 else { return 0 }
        let end = notifying ? min(length, recoverThrough) : length
        return min(Self.chunkBytes, max(0, end - offset))
    }

    var waitingForTail: Bool {
        complete && offset < length && pendingBytes == 0 && recoverThrough <= offset
    }

    enum Packet {
        case ignored, invalid, gap
        case audio(Data)
    }

    func receive(_ data: Data, notifying: Bool) -> Packet {
        if pendingBytes > 0, data.count == pendingBytes {
            offset += pendingBytes
            pendingBytes = 0
            return .audio(data)
        }

        // Notifications have an 8-byte header and whole 20 ms audio frames.
        // A notification may arrive while a raw read response is pending.
        let size = data.count - 8
        guard notifying, size > 0, size <= Self.chunkBytes, size.isMultiple(of: 160) else { return .invalid }
        let packetGeneration = data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
        let start = Int(data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) })
        guard packetGeneration == generation, start >= offset else { return .ignored }
        guard start.isMultiple(of: Self.chunkBytes), !complete || start + size <= length else { return .invalid }
        if start > offset || pendingBytes > 0 {
            requestRecovery(through: start + size)
            return pendingBytes > 0 ? .ignored : .gap
        }
        offset += size
        return .audio(Data(data.dropFirst(8)))
    }
}

struct OfflineClip {
    let recovered: Bool
    let id: UUID
    let count: Int
    let length: Int
    private let digest: Data
    private(set) var audio = Data()

    init?(_ header: Data) {
        guard header.count == 54, (header.first == 5 || header.first == 7), (1...5).contains(header[1]) else { return nil }
        recovered = header.first == 7
        count = Int(header[1])
        id = UUID(uuid: header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 2, as: uuid_t.self) })
        length = Int(header.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 18, as: UInt32.self)) })
        guard length > 0, length <= 240_000, length.isMultiple(of: 160) else { return nil }
        digest = header.suffix(32)
    }

    var identifier: Data { withUnsafeBytes(of: id.uuid) { Data($0) } }

    mutating func append(_ packet: Data) -> Bool {
        guard packet.first == 6, audio.count < length, packet.count == 1 + min(480, length - audio.count) else { return false }
        audio.append(packet.dropFirst())
        return true
    }

    func decoded() -> Data? {
        guard audio.count == length, Data(SHA256.hash(data: audio)) == digest else { return nil }
        var decoder = StickAudioDecoder(format: .imaAdpcm)
        return decoder.decode(audio).withUnsafeBytes { Data($0) }
    }
}
