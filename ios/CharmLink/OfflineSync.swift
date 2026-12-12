import CoreBluetooth
import Security
import SwiftUI

final class OfflineSync: ObservableObject {
    static let uuid = CBUUID(string: "F6913070-39B1-4FA6-BDAC-160DEEDD2A0A")
    enum Phase { case unavailable, off, syncing, empty, retry, blocked }
    @Published private(set) var phase: Phase = .unavailable
    @Published private(set) var status = ""
    private(set) var clip: OfflineClip?
    private weak var peripheral: CBPeripheral?
    private var control: CBCharacteristic?
    private var token = Data()
    private var session = UUID()
    private var timer: DispatchWorkItem?
    private let voice: CharmVoice

    init(voice: CharmVoice) { self.voice = voice }

    func disconnect() {
        session = UUID()
        timer?.cancel()
        timer = nil
        phase = .unavailable
        control = nil
        peripheral = nil
        clip = nil
        token = Data()
    }

    func connect(_ device: CBPeripheral, control: CBCharacteristic) {
        disconnect()
        peripheral = device
        self.control = control
        guard let key = Self.key(for: device.identifier) else {
            stop("Unlock this iPhone and reconnect to access offline recordings.", blocked: true)
            return
        }
        token = key
        refresh()
    }

    func refresh() {
        clip = nil
        status = "Checking offline recordings…"
        send(0)
    }

    func enable() { send(1) }
    func disable() { send(2) }

    func discard(_ id: UUID) {
        guard phase == .retry, let clip, clip.id == id else { return }
        acknowledge(clip)
    }

    private func acknowledge(_ saved: OfflineClip) {
        clip = nil
        status = "Updating queue…"
        send(4, payload: saved.identifier)
    }

    private func later(_ seconds: Double, action: @escaping (OfflineSync) -> Void) {
        timer?.cancel()
        let work = DispatchWorkItem { [weak self] in
            if let self { action(self) }
        }
        timer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func stop(_ message: String, blocked: Bool = false) {
        timer?.cancel()
        status = message
        phase = blocked ? .blocked : .retry
    }

    private func send(_ op: UInt8, payload: Data = Data()) {
        guard let peripheral, let control, token.count == 16 else { return }
        phase = .syncing
        peripheral.writeValue(Data([op]) + token + payload, for: control, type: .withResponse)
        later(15) { $0.stop("Sync timed out. Reconnect to try again.", blocked: true) }
    }

    func wrote(_ characteristic: CBCharacteristic, error: Error?) {
        guard characteristic === control, phase == .syncing else { return }
        guard error == nil else { stop("Couldn’t contact the Stick."); return }
        peripheral?.readValue(for: characteristic)
    }

    func received(_ characteristic: CBCharacteristic, error: Error?) {
        guard characteristic === control, phase == .syncing else { return }
        timer?.cancel()
        guard error == nil, let data = characteristic.value, let code = data.first else {
            stop("Couldn’t read offline recordings.")
            return
        }
        switch code {
        case 0:
            phase = .off
            status = "Off"
        case 1:
            phase = .empty
            status = "On · No recordings waiting"
        case 2:
            status = "Waiting for recording to finish…"
            later(1) { $0.refresh() }
        case 3:
            stop("Offline recordings are linked to another iPhone.", blocked: true)
        case 5, 7:
            guard let next = OfflineClip(data) else { stop("Invalid recording information."); return }
            if voice.history.entries.contains(where: { $0.id == next.id }) {
                // The previous acknowledgement may have been lost on disconnect.
                acknowledge(next)
                return
            }
            clip = next
            requestChunk()
        case 6:
            guard clip?.append(data) == true, let current = clip else { stop("Incomplete recording."); return }
            if current.audio.count < current.length { requestChunk() }
            else { transcribeWhenIdle() }
        default:
            stop("Check offline storage on the Stick and retry.")
        }
    }

    private func requestChunk() {
        guard let clip else { return }
        var payload = clip.identifier
        payload.appendLittleEndian(UInt32(clip.audio.count))
        status = "\(clip.count) waiting · Receiving \(100 * clip.audio.count / clip.length)%"
        send(3, payload: payload)
    }

    private func transcribeWhenIdle() {
        guard let clip else { return }
        if voice.busy {
            status = "Waiting for live transcription…"
            later(1) { $0.transcribeWhenIdle() }
            return
        }
        // A previous connection can finish transcription while this one downloads.
        if voice.history.entries.contains(where: { $0.id == clip.id }) {
            acknowledge(clip)
            return
        }
        guard let pcm = clip.decoded() else { stop("Recording verification failed. Retry sync."); return }
        status = "Transcribing offline recording…"
        let current = session
        voice.transcribe(pcm, offlineID: clip.id, recovered: clip.recovered) { [weak self] saved in
            guard let self, self.session == current else { return }
            if saved { self.acknowledge(clip) }
            else { self.stop("No transcript saved. The recording remains on the Stick.") }
        }
    }

    // Keep access across app launches and Bluetooth reconnects on this phone.
    private static func key(for id: UUID) -> Data? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: "personal.sticks3.charmlink.offline",
            kSecAttrAccount: id.uuidString
        ]
        var lookup = query
        lookup[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecSuccess { return result as? Data }
        guard status == errSecItemNotFound else { return nil }
        var bytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        var item = query
        item[kSecValueData] = Data(bytes)
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess ? Data(bytes) : nil
    }
}

struct OfflineSection: View {
    @ObservedObject var sync: OfflineSync
    @State private var discardID: UUID?
    @State private var confirmEnable = false

    var body: some View {
        if sync.phase != .unavailable {
            Section("Offline recordings") {
                Text(sync.status).font(.subheadline).foregroundStyle(.secondary)
                switch sync.phase {
                case .off:
                    Button("Enable offline recording") { confirmEnable = true }
                case .empty:
                    Button("Turn off offline recording", action: sync.disable)
                case .retry:
                    Button("Retry sync", action: sync.refresh)
                    if let clip = sync.clip {
                        Button("Discard oldest recording", role: .destructive) { discardID = clip.id }
                    }
                default: EmptyView()
                }
            }
            .confirmationDialog("Enable offline recording?", isPresented: $confirmEnable, titleVisibility: .visible) {
                Button("Enable on this iPhone", action: sync.enable)
            } message: {
                Text("The Stick stores up to five 30-second clips instead of USB capture when disconnected. Firmware 1.8 or later also saves wake recordings and can recover live recordings if Bluetooth drops within 30 seconds. Audio is unencrypted in flash. Sync before changing phones. Recovered live clips stay in History without automatic Dot delivery. Other clips follow your delivery setting.")
            }
            .confirmationDialog("Delete the oldest recording from the Stick?", isPresented: Binding(
                get: { discardID != nil }, set: { if !$0 { discardID = nil } }
            ), titleVisibility: .visible, presenting: discardID) { id in
                Button("Delete recording", role: .destructive) { sync.discard(id) }
            } message: { _ in Text("This permanently removes the audio and continues with the next recording.") }
        }
    }
}
