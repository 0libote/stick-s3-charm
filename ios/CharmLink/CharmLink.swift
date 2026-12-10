import CoreBluetooth
import SwiftUI
import UIKit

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
    private static let rememberedKey = "RememberedCharmIdentifier"
    private static let restorationID = "personal.sticks3.charmlink.central"

    private let service = CBUUID(string: "F6913070-39B1-4FA6-BDAC-160DEEDD2A01")
    private let moodID = CBUUID(string: "F6913070-39B1-4FA6-BDAC-160DEEDD2A02")
    private let tapID = CBUUID(string: "F6913070-39B1-4FA6-BDAC-160DEEDD2A03")
    private let clipInfoID = CBUUID(string: "F6913070-39B1-4FA6-BDAC-160DEEDD2A04")
    private let clipDataID = CBUUID(string: "F6913070-39B1-4FA6-BDAC-160DEEDD2A05")
    private let chunkBytes = 480
    private var clipData: CBCharacteristic?
    private var transfer: VoiceTransfer?
    private var lastStreamGeneration: UInt32?
    private var transferTimeout: DispatchWorkItem?

    let voice = CharmVoice()
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var moodControl: CBCharacteristic?
    private var rememberedID: UUID?
    private var wantsConnection = false
    private var retry: DispatchWorkItem?
    private var discovering = false
    private var accessorySetup: AnyObject?

    @Published private(set) var status = "Disconnected"
    @Published private(set) var connecting = false
    @Published private(set) var connected = false
    @Published private(set) var selectedMood: Mood?
    @Published private(set) var lastTap: Date?

    override init() {
        super.init()
        rememberedID = UserDefaults.standard.string(forKey: Self.rememberedKey)
            .flatMap(UUID.init(uuidString:))
        if #available(iOS 18.0, *) {
            accessorySetup = CharmAccessorySetup(service: service) { [weak self] identifier in
                guard self?.rememberedID == identifier else { return }
                self?.disconnect()
            }
        }
        if rememberedID != nil { connect() }
    }

    func connect() {
        wantsConnection = true
        connecting = true
        if rememberedID == nil, #available(iOS 18.0, *),
           let setup = accessorySetup as? CharmAccessorySetup {
            status = "Choose your Stick S3…"
            setup.choose { [weak self] identifier in
                guard let self, self.wantsConnection else { return }
                guard let identifier else {
                    self.disconnect()
                    return
                }
                self.rememberedID = identifier
                self.startBluetooth()
            }
        } else {
            startBluetooth()
        }
    }

    private func startBluetooth() {
        status = "Starting Bluetooth…"
        if let central {
            centralManagerDidUpdateState(central)
        } else {
            central = CBCentralManager(
                delegate: self,
                queue: .main,
                options: [CBCentralManagerOptionRestoreIdentifierKey: Self.restorationID]
            )
        }
    }

    func disconnect() {
        wantsConnection = false
        if #available(iOS 18.0, *) {
            (accessorySetup as? CharmAccessorySetup)?.cancelChoice()
        }
        rememberedID = nil
        UserDefaults.standard.removeObject(forKey: Self.rememberedKey)
        retry?.cancel()
        retry = nil
        if let central, central.state == .poweredOn {
            central.stopScan()
            if let peripheral { central.cancelPeripheralConnection(peripheral) }
        }
        peripheral = nil
        clearLink()
        status = "Disconnected"
    }

    func setMood(_ mood: Mood) {
        guard connected, let moodControl else { return }
        peripheral?.writeValue(Data([mood.rawValue]), for: moodControl, type: .withResponse)
    }

    private func clearLink() {
        moodControl = nil
        clipData = nil
        lastStreamGeneration = nil
        discovering = false
        if transfer != nil { failTransfer("Charm disconnected during audio transfer.") }
        selectedMood = nil
        lastTap = nil
        connecting = false
        connected = false
    }

    private func findCharm(_ central: CBCentralManager) {
        guard wantsConnection, central.state == .poweredOn, retry == nil else { return }
        if let peripheral {
            switch peripheral.state {
            case .connected: discoverLink(peripheral)
            case .disconnected: requestConnection(peripheral, via: central)
            default: break
            }
            return
        }
        connecting = true
        if let rememberedID, let known = central.retrievePeripherals(withIdentifiers: [rememberedID]).first {
            peripheral = known
            known.delegate = self
            if known.state == .connected { discoverLink(known) }
            else if known.state == .disconnected { requestConnection(known, via: central) }
        } else if !central.isScanning {
            status = "Looking for your charm…"
            central.scanForPeripherals(withServices: [service])
        }
    }

    private func requestConnection(_ peripheral: CBPeripheral, via central: CBCentralManager) {
        connecting = true
        status = rememberedID == nil ? "Connecting…" : "Waiting for your charm…"
        central.connect(peripheral, options: [CBConnectPeripheralOptionEnableAutoReconnect: true])
    }

    private func discoverLink(_ peripheral: CBPeripheral) {
        guard !discovering, !connected else { return }
        discovering = true
        connecting = true
        peripheral.discoverServices([service])
    }

    private func retryConnection(_ central: CBCentralManager) {
        guard wantsConnection else { return }
        connecting = true
        status = "Waiting for your charm…"
        retry?.cancel()
        let retry = DispatchWorkItem { [weak self, weak central] in
            guard let self, let central else { return }
            self.retry = nil
            self.findCharm(central)
        }
        self.retry = retry
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: retry)
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] else { return }
        for candidate in restored {
            if wantsConnection && candidate.identifier == rememberedID {
                peripheral = candidate
                candidate.delegate = self
                clipData = candidate.services?.first(where: { $0.uuid == service })?
                    .characteristics?.first(where: { $0.uuid == clipDataID })
            } else if central.state == .poweredOn {
                central.cancelPeripheralConnection(candidate)
            }
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn: findCharm(central)
        case .poweredOff, .unauthorized, .unsupported, .resetting:
            retry?.cancel()
            retry = nil
            peripheral = nil
            clearLink()
            switch central.state {
            case .poweredOff: status = "Turn on Bluetooth to connect"
            case .unauthorized: status = "Allow Bluetooth in Settings"
            case .unsupported: status = "Bluetooth LE is unavailable"
            default: status = "Bluetooth is restarting…"
            }
        default: break
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard wantsConnection, self.peripheral == nil,
              rememberedID == nil || rememberedID == peripheral.identifier else { return }
        central.stopScan()
        self.peripheral = peripheral
        peripheral.delegate = self
        requestConnection(peripheral, via: central)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard wantsConnection, self.peripheral == peripheral else {
            central.cancelPeripheralConnection(peripheral)
            return
        }
        discoverLink(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard self.peripheral == peripheral else { return }
        clearLink()
        if rememberedID == nil { self.peripheral = nil }
        retryConnection(central)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        timestamp: CFAbsoluteTime, isReconnecting: Bool, error: Error?) {
        guard self.peripheral == peripheral else { return }
        clearLink()
        guard wantsConnection else { return }
        if isReconnecting {
            connecting = true
            status = "Reconnecting to your charm…"
        } else {
            if rememberedID == nil { self.peripheral = nil }
            retryConnection(central)
        }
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
        if !mood.isNotifying { peripheral.setNotifyValue(true, for: mood) }
        if !tap.isNotifying { peripheral.setNotifyValue(true, for: tap) }
        if let info = service.characteristics?.first(where: { $0.uuid == clipInfoID }),
           let data = service.characteristics?.first(where: { $0.uuid == clipDataID }) {
            clipData = data
            if !info.isNotifying { peripheral.setNotifyValue(true, for: info) }
        }
        finishLinkIfReady(peripheral, characteristics: service.characteristics)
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
        finishLinkIfReady(peripheral, characteristics: characteristic.service?.characteristics)
    }

    private func finishLinkIfReady(_ peripheral: CBPeripheral, characteristics: [CBCharacteristic]?) {
        guard !connected, let moodControl, moodControl.isNotifying,
              characteristics?.contains(where: { $0.uuid == tapID && $0.isNotifying }) == true else { return }
        rememberedID = peripheral.identifier
        UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: Self.rememberedKey)
        discovering = false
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
        guard let clipData, info.count == 8 || info.count == 12 else { return }
        func field(_ offset: Int) -> UInt32 {
            info.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
        }
        let generation = field(0)
        let length = Int(field(4))
        let live = info.count == 12
        let state = live ? field(8) : 1
        guard generation > 0 else { return }
        if live {
            if state == 2 {
                lastStreamGeneration = generation
                failTransfer("Live audio was interrupted. Move the Stick closer and try again.")
                return
            }
            guard state <= 1, state == 1 || length.isMultiple(of: chunkBytes) else { return }
        } else {
            guard length > 0, length <= CharmVoice.maxClipBytes, length.isMultiple(of: 2) else { return }
        }
        if let transfer {
            guard transfer.generation == generation, transfer.live == live, length >= transfer.length else { return }
            transfer.length = length
            transfer.complete = state == 1
        } else {
            guard !live || lastStreamGeneration != generation else { return }
            voice.cancel()
            transfer = VoiceTransfer(generation: generation, length: length, live: live, complete: state == 1)
            if live {
                lastStreamGeneration = generation
                voice.beginLive()
            } else {
                voice.status = "Receiving voice clip…"
            }
        }
        advanceTransfer(clipData)
    }

    private func advanceTransfer(_ characteristic: CBCharacteristic) {
        guard let transfer, transfer.pendingBytes == 0 else { return }
        let remaining = transfer.length - transfer.offset
        if remaining == 0 && transfer.complete {
            transferTimeout?.cancel()
            transferTimeout = nil
            self.transfer = nil
            if transfer.live { voice.endLive() }
            else { voice.transcribe(transfer.audio) }
            return
        }
        if remaining > 0 {
            transfer.pendingBytes = min(chunkBytes, remaining)
            var command = Data()
            command.appendLittleEndian(transfer.generation)
            command.appendLittleEndian(UInt32(transfer.offset))
            peripheral?.writeValue(command, for: characteristic, type: .withResponse)
        }
        transferTimeout?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            self?.failTransfer("Voice transfer timed out. Try another recording.")
        }
        transferTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: timeout)
    }

    private func receiveChunk(_ data: Data) {
        guard let clipData, let transfer, transfer.pendingBytes > 0 else { return }
        guard data.count == transfer.pendingBytes else {
            failTransfer("Recording changed or the audio transfer was incomplete.")
            return
        }
        transfer.offset += data.count
        transfer.pendingBytes = 0
        if transfer.live {
            voice.appendLive(data)
        } else {
            transfer.audio.append(data)
            let percentage = transfer.offset * 100 / transfer.length
            if percentage - transfer.displayedPercentage >= 5 {
                transfer.displayedPercentage = percentage
                voice.status = "Receiving voice clip… \(percentage)%"
            }
        }
        advanceTransfer(clipData)
    }

    private func failTransfer(_ message: String) {
        transferTimeout?.cancel()
        transferTimeout = nil
        if transfer?.live == true { voice.interruptLive() }
        transfer = nil
        voice.status = message
    }

    private func failSetup(_ peripheral: CBPeripheral) {
        if rememberedID != nil, let central {
            clearLink()
            central.cancelPeripheralConnection(peripheral)
            retryConnection(central)
        } else {
            disconnect()
            status = "Couldn’t set up the charm. Try again."
        }
    }
}

final class CharmAppDelegate: NSObject, UIApplicationDelegate {
    let charm = CharmConnection()
}

@main
struct CharmLinkApp: App {
    @UIApplicationDelegateAdaptor(CharmAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup { CharmLinkView(charm: appDelegate.charm) }
    }
}

private struct CharmLinkView: View {
    @ObservedObject var charm: CharmConnection
    @Environment(\.scenePhase) private var scenePhase
    @State private var previewMood: Mood = .ready

    var body: some View {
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
                CharmDeliveryControls(delivery: charm.voice.delivery)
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
        .onChange(of: scenePhase, initial: true) {
            if scenePhase == .active { charm.voice.delivery.resume() }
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
