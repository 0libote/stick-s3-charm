import CoreBluetooth
import SwiftUI

enum Mood: UInt8, CaseIterable, Identifiable {
    case ready, working, done

    var id: Self { self }

    var title: String {
        switch self {
        case .ready: "Ready"
        case .working: "Working"
        case .done: "Done"
        }
    }

    var color: Color {
        switch self {
        case .ready: Color(red: 0.64, green: 0.86, blue: 1)
        case .working: Color(red: 1, green: 0.67, blue: 0.47)
        case .done: Color(red: 0.49, green: 1, blue: 0.70)
        }
    }
}

final class CharmConnection: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private let service = CBUUID(string: "F6913070-39B1-4FA6-BDAC-160DEEDD2A01")
    private let moodID = CBUUID(string: "F6913070-39B1-4FA6-BDAC-160DEEDD2A02")
    private let tapID = CBUUID(string: "F6913070-39B1-4FA6-BDAC-160DEEDD2A03")
    private let clipInfoID = CBUUID(string: "F6913070-39B1-4FA6-BDAC-160DEEDD2A04")
    private let clipDataID = CBUUID(string: "F6913070-39B1-4FA6-BDAC-160DEEDD2A05")
    private let chunkBytes = 480
    private var clipData: CBCharacteristic?
    private var transfer: VoiceTransfer?
    private var transferTimeout: DispatchWorkItem?

    let voice = CharmVoice()
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var moodControl: CBCharacteristic?

    @Published private(set) var status = "Disconnected"
    @Published private(set) var connecting = false
    @Published private(set) var connected = false
    @Published private(set) var selectedMood: Mood?
    @Published private(set) var lastTap: Date?

    func connect() {
        connecting = true
        status = "Starting Bluetooth…"
        if let central {
            centralManagerDidUpdateState(central)
        } else {
            central = CBCentralManager(delegate: self, queue: .main)
        }
    }

    func disconnect() {
        central?.stopScan()
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        reset(status: "Disconnected")
    }

    func setMood(_ mood: Mood) {
        guard connected, let moodControl else { return }
        peripheral?.writeValue(Data([mood.rawValue]), for: moodControl, type: .withResponse)
    }

    private func reset(status: String) {
        peripheral = nil
        moodControl = nil
        clipData = nil
        if transfer != nil { failTransfer("Charm disconnected during audio transfer.") }
        selectedMood = nil
        lastTap = nil
        connecting = false
        connected = false
        self.status = status
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            guard connecting, peripheral == nil else { return }
            status = "Looking for your charm…"
            central.scanForPeripherals(withServices: [service])
        case .poweredOff: reset(status: "Turn on Bluetooth to connect")
        case .unauthorized: reset(status: "Allow Bluetooth in Settings")
        case .unsupported: reset(status: "Bluetooth LE is unavailable")
        case .resetting: reset(status: "Bluetooth restarted. Try again.")
        default: break
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard connecting, self.peripheral == nil else { return }
        central.stopScan()
        self.peripheral = peripheral
        status = "Connecting…"
        peripheral.delegate = self
        central.connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard self.peripheral == peripheral else { return }
        peripheral.discoverServices([service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard self.peripheral == peripheral else { return }
        reset(status: "Connection failed. Try again.")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard self.peripheral == peripheral else { return }
        reset(status: "Charm disconnected")
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard self.peripheral == peripheral else { return }
        guard error == nil, let charmService = peripheral.services?.first(where: { $0.uuid == service }) else {
            failSetup(peripheral)
            return
        }
        peripheral.discoverCharacteristics([moodID, tapID, clipInfoID, clipDataID], for: charmService)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard self.peripheral == peripheral else { return }
        guard error == nil,
              let mood = service.characteristics?.first(where: { $0.uuid == moodID }),
              let tap = service.characteristics?.first(where: { $0.uuid == tapID }) else {
            failSetup(peripheral)
            return
        }
        moodControl = mood
        peripheral.setNotifyValue(true, for: mood)
        peripheral.setNotifyValue(true, for: tap)
        if let info = service.characteristics?.first(where: { $0.uuid == clipInfoID }),
           let data = service.characteristics?.first(where: { $0.uuid == clipDataID }) {
            clipData = data
            peripheral.setNotifyValue(true, for: info)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard self.peripheral == peripheral else { return }
        if characteristic.uuid == clipInfoID {
            if error != nil || !characteristic.isNotifying {
                voice.status = "Voice clips unavailable on this connection."
            }
            return
        }
        guard error == nil, characteristic.isNotifying else {
            failSetup(peripheral)
            return
        }
        let characteristics = characteristic.service?.characteristics
        guard let moodControl, moodControl.isNotifying,
              characteristics?.contains(where: { $0.uuid == tapID && $0.isNotifying }) == true else { return }
        connecting = false
        connected = true
        status = "Charm connected"
        peripheral.readValue(for: moodControl)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral == peripheral else { return }
        if characteristic.uuid == clipInfoID || characteristic.uuid == clipDataID {
            guard error == nil, let data = characteristic.value else {
                failTransfer("Couldn’t read the voice clip.")
                return
            }
            if characteristic.uuid == clipInfoID { startTransfer(data) }
            else { receiveChunk(data) }
            return
        }
        guard error == nil, let value = characteristic.value, value.count == 1,
              let byte = value.first else { return }
        if characteristic.uuid == moodID {
            selectedMood = Mood(rawValue: byte)
            if connected { status = "Charm connected" }
        } else if characteristic.uuid == tapID {
            lastTap = .now
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral == peripheral else { return }
        if characteristic.uuid == clipDataID {
            guard transfer != nil else { return }
            if error == nil { peripheral.readValue(for: characteristic) }
            else { failTransfer("Couldn’t request audio. Check Bluetooth pairing and try again.") }
        } else if error != nil {
            status = "Mood update failed. Try again."
        }
    }

    private func startTransfer(_ info: Data) {
        guard transfer == nil, let clipData, info.count == 8 else { return }
        let generation = info.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
        let length = Int(info.withUnsafeBytes {
            UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
        })
        guard generation > 0, length > 0, length <= 180_000, length.isMultiple(of: 2) else { return }
        voice.cancel()
        voice.status = "Receiving voice clip…"
        transfer = VoiceTransfer(generation: generation, length: length)
        requestChunk(clipData)
    }

    private func requestChunk(_ characteristic: CBCharacteristic) {
        guard let transfer else { return }
        var command = Data()
        command.appendLittleEndian(transfer.generation)
        command.appendLittleEndian(UInt32(transfer.audio.count))
        peripheral?.writeValue(command, for: characteristic, type: .withResponse)

        transferTimeout?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            self?.failTransfer("Voice transfer timed out. Try another recording.")
        }
        transferTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: timeout)
    }

    private func receiveChunk(_ data: Data) {
        guard let clipData, let transfer else { return }
        let expected = min(chunkBytes, transfer.length - transfer.audio.count)
        guard data.count == expected else {
            failTransfer("Recording changed or the audio transfer was incomplete.")
            return
        }
        transfer.audio.append(data)
        let percentage = transfer.audio.count * 100 / transfer.length
        if percentage - transfer.displayedPercentage >= 5 {
            transfer.displayedPercentage = percentage
            voice.status = "Receiving voice clip… \(percentage)%"
        }
        if transfer.audio.count == transfer.length {
            transferTimeout?.cancel()
            transferTimeout = nil
            self.transfer = nil
            voice.transcribe(transfer.audio)
        } else {
            requestChunk(clipData)
        }
    }

    private func failTransfer(_ message: String) {
        transferTimeout?.cancel()
        transferTimeout = nil
        transfer = nil
        voice.status = message
    }

    private func failSetup(_ peripheral: CBPeripheral) {
        central?.cancelPeripheralConnection(peripheral)
        reset(status: "Couldn’t set up the charm. Try again.")
    }
}

@main
struct CharmLinkApp: App {
    @StateObject private var charm = CharmConnection()
    @State private var previewMood: Mood = .ready

    var body: some Scene {
        WindowGroup {
            ScrollView {
                VStack(spacing: 28) {
                    VStack(spacing: 8) {
                        Text("Charm Link").font(.largeTitle.bold())
                        Label(charm.status, systemImage: charm.connected ? "checkmark.circle.fill" : "antenna.radiowaves.left.and.right")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    face
                    VStack(alignment: .leading, spacing: 12) {
                        Text(charm.connected ? "Demo mood" : "Preview mood").font(.headline)
                        HStack {
                            ForEach(Mood.allCases) { mood in
                                Button(mood.title) {
                                    if charm.connected { charm.setMood(mood) }
                                    else { previewMood = mood }
                                }
                                .frame(maxWidth: .infinity)
                                .buttonStyle(.bordered)
                                .tint(mood == currentMood ? mood.color : .secondary)
                                .accessibilityAddTraits(mood == currentMood ? .isSelected : [])
                            }
                        }
                    }
                    if let lastTap = charm.lastTap {
                        Label("Charm pressed at \(lastTap.formatted(date: .omitted, time: .standard))",
                              systemImage: "hand.tap")
                            .font(.subheadline)
                    }
                    VoiceResultView(voice: charm.voice)
                    Button {
                        if charm.connecting || charm.connected { charm.disconnect() }
                        else { charm.connect() }
                    } label: {
                        Text(charm.connected ? "Disconnect" : charm.connecting ? "Cancel connection" : "Connect Stick S3")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(currentMood.color)
                    .foregroundStyle(.black)
                }
                .padding(28)
                .frame(maxWidth: 440)
                .frame(maxWidth: .infinity)
            }
            .background(Color(red: 0.035, green: 0.06, blue: 0.085).ignoresSafeArea())
            .preferredColorScheme(.dark)
        }
    }

    private var currentMood: Mood { charm.selectedMood ?? previewMood }

    private var face: some View {
        ZStack {
            Circle().strokeBorder(currentMood.color.opacity(0.5))
                .frame(width: 181, height: 181)
            Circle().fill(currentMood.color)
                .frame(width: 151, height: 151)
            VStack(spacing: 14) {
                HStack(spacing: 29) {
                    Capsule().frame(width: 8, height: 16)
                    Capsule().frame(width: 8, height: 16)
                }
                Image(systemName: "chevron.down").font(.caption.bold())
            }
            .foregroundStyle(Color(red: 0.035, green: 0.06, blue: 0.085))
        }
        .frame(height: 210)
        .animation(.easeInOut, value: currentMood)
        .accessibilityHidden(true)
    }
}
