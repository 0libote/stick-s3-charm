import CoreBluetooth
import SwiftUI
import UIKit

final class CharmConnection: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private static let rememberedKey = "RememberedCharmIdentifier"
    private static let restorationID = "personal.sticks3.charmlink.central"

    private let service = CBUUID(string: "F6913070-39B1-4FA6-BDAC-160DEEDD2A01")
    private let compatibilitySettingsID = CBUUID(string: "F6913070-39B1-4FA6-BDAC-160DEEDD2A02")
    private let tapID = CBUUID(string: "F6913070-39B1-4FA6-BDAC-160DEEDD2A03")
    private let clipInfoID = CBUUID(string: "F6913070-39B1-4FA6-BDAC-160DEEDD2A04")
    private let clipDataID = CBUUID(string: "F6913070-39B1-4FA6-BDAC-160DEEDD2A05")
    private let settingsID = CBUUID(string: "F6913070-39B1-4FA6-BDAC-160DEEDD2A06")
    private let deviceInfoID = CBUUID(string: "F6913070-39B1-4FA6-BDAC-160DEEDD2A07")
    private let firmwareUpdateID = CBUUID(string: "F6913070-39B1-4FA6-BDAC-160DEEDD2A08")
    @Published private(set) var firmwareUpdateAvailable = false
    @Published private(set) var firmwareUpdateStatus: String?
    @Published private(set) var firmwareUpdateProgress: Double?
    @Published private(set) var updatingFirmware = false
    private var firmwareControl: CBCharacteristic?
    private var firmwarePayload = Data()
    private var firmwareOffset = 0
    private var firmwareTimeout: DispatchWorkItem?
    private var firmwareDownload: Task<Void, Never>?
    private var firmwareLinkRestarted = false
    private var previousIdleTimerSetting: Bool?
    private var firmwareTarget: (id: UUID, version: Version)?
    private enum FirmwarePhase {
        case downloading, starting, receiving, committing, rebooting
    }
    private var firmwarePhase: FirmwarePhase?
    private let displayInfoID = CBUUID(string: "F6913070-39B1-4FA6-BDAC-160DEEDD2A09")
    private var settingsControl: CBCharacteristic?
    private var dedicatedSettingsControl: CBCharacteristic?
    private var pendingDeviceInfo: Set<CBUUID> = []
    private var expectedSettings: StickSettings?
    private var expectsDisplayLayout = false
    private var settingsTimeout: DispatchWorkItem?
    @Published private(set) var deviceInfo: CharmDeviceInfo?
    @Published private(set) var settingsStatus: String?
    @Published private(set) var deviceInfoStatus: String?
    var applyingSettings: Bool { expectedSettings != nil || pendingAvatarChecksum != nil }
    private static let customAvatarKey = "CharmCustomAvatars"
    private static let selectedAvatarKey = "CharmSelectedAvatar"
    private let builtInAvatars = Bundle.main.resourceURL.map { CharmAvatar.library($0.appendingPathComponent("avatars")) } ?? []
    private var defaultAvatar: CharmAvatar? {
        builtInAvatars.first { $0.name == "Sprout" } ?? builtInAvatars.first
    }
    @Published private(set) var customAvatars: [CharmAvatar] = []
    @Published private(set) var selectedAvatar: CharmAvatar?
    @Published private(set) var avatarStatus: String?
    @Published private(set) var avatarNeedsRetry = false
    private var pendingAvatarChecksum: UInt16?
    private var avatarTimeout: DispatchWorkItem?
    var avatarLibrary: [CharmAvatar] { builtInAvatars + customAvatars }

    private let chunkBytes = VoiceTransfer.chunkBytes
    private var clipData: CBCharacteristic?
    private var requestingWideband = false
    private var requestedWideband = false
    private var transfer: VoiceTransfer?
    private var lastStreamGeneration: UInt32?
    private var transferTimeout: DispatchWorkItem?

    let diagnostics: CharmDiagnostics
    let voice: CharmVoice
    lazy var offline = OfflineSync(voice: voice)
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var rememberedID: UUID?
    private var wantsConnection = false
    private var retry: DispatchWorkItem?
    private var discovering = false
    private var accessorySetup: AnyObject?

    @Published private(set) var status = "Disconnected"
    @Published private(set) var connecting = false
    @Published private(set) var connected = false
    @Published private(set) var lastTap: Date?

    override init() {
        let diagnostics = CharmDiagnostics()
        self.diagnostics = diagnostics
        voice = CharmVoice(diagnostics: diagnostics)
        super.init()
        if let bytes = UserDefaults.standard.data(forKey: Self.customAvatarKey) {
            customAvatars = ((try? JSONDecoder().decode([CharmAvatar].self, from: bytes)) ?? []).filter(\.isValid)
        }
        if let bytes = UserDefaults.standard.data(forKey: Self.selectedAvatarKey) {
            selectedAvatar = try? CharmAvatar.read(bytes)
        }
        if selectedAvatar == nil { selectedAvatar = defaultAvatar }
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
        if firmwarePhase == .rebooting {
            finishFirmwareUpdate("Reconnect to confirm the installed firmware version.")
        }
        clearLink()
        status = "Disconnected"
    }

    func selectAvatar(_ avatar: CharmAvatar?) {
        selectedAvatar = avatar
        if let avatar {
            UserDefaults.standard.set(try? JSONEncoder().encode(avatar), forKey: Self.selectedAvatarKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.selectedAvatarKey)
        }
        retryAvatar()
    }

    func addAvatar(_ avatar: CharmAvatar) {
        guard avatar.isValid else { return }
        if !avatarLibrary.contains(avatar) {
            customAvatars.append(avatar)
            UserDefaults.standard.set(try? JSONEncoder().encode(customAvatars), forKey: Self.customAvatarKey)
        }
        selectAvatar(avatar)
    }

    func deleteSelectedAvatar() {
        guard let selectedAvatar, customAvatars.contains(selectedAvatar) else { return }
        customAvatars.removeAll { $0 == selectedAvatar }
        UserDefaults.standard.set(try? JSONEncoder().encode(customAvatars), forKey: Self.customAvatarKey)
        selectAvatar(defaultAvatar)
    }

    func retryAvatar() {
        avatarNeedsRetry = false
        if pendingAvatarChecksum == nil { avatarStatus = nil }
        syncAvatarIfNeeded()
    }

    private func syncAvatarIfNeeded() {
        guard !updatingFirmware, connected, let peripheral, let settingsControl, let current = deviceInfo?.avatarChecksum,
              pendingAvatarChecksum == nil, expectedSettings == nil, !avatarNeedsRetry else { return }
        guard let packet = selectedAvatar?.packet else { return }
        let checksum = CharmAvatar.checksum(packet)
        guard current != checksum else { return }
        pendingAvatarChecksum = checksum
        avatarStatus = "Syncing to Stick…"
        peripheral.writeValue(packet, for: settingsControl, type: .withResponse)
        let timeout = DispatchWorkItem { [weak self] in
            self?.finishAvatar("Stick hasn’t confirmed the avatar. Finish recording or reconnect, then retry.")
        }
        avatarTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: timeout)
    }

    private func finishAvatar(_ error: String?) {
        avatarTimeout?.cancel()
        avatarTimeout = nil
        pendingAvatarChecksum = nil
        avatarNeedsRetry = error != nil
        avatarStatus = error ?? "Avatar saved on Stick."
    }

    func setDeviceSettings(_ settings: StickSettings) {
        guard !updatingFirmware, let peripheral, let settingsControl, let deviceInfo, expectedSettings == nil,
              deviceInfo.settings != settings, pendingAvatarChecksum == nil else { return }
        expectedSettings = settings
        expectsDisplayLayout = deviceInfo.supportsDisplayLayout
        settingsStatus = "Applying on Stick…"
        let command = deviceInfo.supportsCustomSettings ? settings.command(includePowerOff: deviceInfo.supportsPowerOff,
                             includeLayout: deviceInfo.supportsDisplayLayout) :
            Data([settings.mode.rawValue, settings.timeout == .never ? 0 : 1])
        peripheral.writeValue(command, for: settingsControl, type: .withResponse)
        let timeout = DispatchWorkItem { [weak self] in
            self?.finishSettings("Stick hasn’t confirmed the change. Finish recording or reconnect and check again.")
            self?.syncAvatarIfNeeded()
        }
        settingsTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: timeout)
    }

    private func finishSettings(_ error: String?) {
        settingsTimeout?.cancel()
        settingsTimeout = nil
        expectedSettings = nil
        settingsStatus = error
        diagnostics.record(error == nil ? .settingsApplied : .settingsFailed)
    }

    private func clearLink() {
        offline.disconnect()
        firmwareControl = nil
        firmwareUpdateAvailable = false
        if firmwarePhase == .rebooting {
            firmwareLinkRestarted = true
        } else if updatingFirmware {
            finishFirmwareUpdate("Stick disconnected. Reconnect and check its installed version before retrying.")
        }
        avatarTimeout?.cancel()
        avatarTimeout = nil
        pendingAvatarChecksum = nil
        avatarStatus = nil
        avatarNeedsRetry = false
        if connected { diagnostics.record(.disconnected) }
        settingsTimeout?.cancel()
        settingsTimeout = nil
        expectedSettings = nil
        settingsStatus = nil
        deviceInfo = nil
        deviceInfoStatus = nil
        settingsControl = nil
        dedicatedSettingsControl = nil
        pendingDeviceInfo.removeAll()
        clipData = nil
        requestingWideband = false
        requestedWideband = false
        lastStreamGeneration = nil
        discovering = false
        if transfer != nil { failTransfer("Charm disconnected during audio transfer.") }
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
        peripheral.discoverCharacteristics(nil, for: charmService)
    }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard self.peripheral == peripheral, wantsConnection,
              invalidatedServices.contains(where: { $0.uuid == service }) else { return }
        clearLink()
        discoverLink(peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard self.peripheral == peripheral else { return }
        guard error == nil,
              let tap = service.characteristics?.first(where: { $0.uuid == tapID }) else {
            failSetup(peripheral)
            return
        }
        if !tap.isNotifying { peripheral.setNotifyValue(true, for: tap) }
        if let info = service.characteristics?.first(where: { $0.uuid == clipInfoID }),
           let data = service.characteristics?.first(where: { $0.uuid == clipDataID }) {
            clipData = data
            if !info.isNotifying { peripheral.setNotifyValue(true, for: info) }
            if data.properties.contains(.notify), !data.isNotifying {
                peripheral.setNotifyValue(true, for: data)
            }
        }
        if let control = service.characteristics?.first(where: { $0.uuid == OfflineSync.uuid }) {
            offline.connect(peripheral, control: control)
        }
        firmwareControl = service.characteristics?.first {
            $0.uuid == firmwareUpdateID && $0.properties.contains([.read, .write])
        }
        firmwareUpdateAvailable = firmwareControl != nil
        dedicatedSettingsControl = service.characteristics?.first(where: { $0.uuid == settingsID })
        let infoChannels = (service.characteristics ?? []).filter {
            $0.uuid == compatibilitySettingsID ||
                ([deviceInfoID, displayInfoID].contains($0.uuid) && dedicatedSettingsControl != nil)
        }
        pendingDeviceInfo = Set(infoChannels.map(\.uuid))
        deviceInfoStatus = infoChannels.isEmpty ? "Stick settings weren’t discovered." : "Reading Stick settings…"
        for info in infoChannels {
            if !info.isNotifying { peripheral.setNotifyValue(true, for: info) }
            peripheral.readValue(for: info)
        }
        finishLinkIfReady(peripheral, characteristics: service.characteristics)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard self.peripheral == peripheral else { return }
        if [deviceInfoID, compatibilitySettingsID, displayInfoID].contains(characteristic.uuid) {
            if error == nil, characteristic.isNotifying, deviceInfo == nil {
                peripheral.readValue(for: characteristic)
            }
            return
        }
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
        guard !connected,
              characteristics?.contains(where: { $0.uuid == tapID && $0.isNotifying }) == true else { return }
        rememberedID = peripheral.identifier
        UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: Self.rememberedKey)
        discovering = false
        connecting = false
        connected = true
        diagnostics.record(.connected)
        status = "Charm connected"
        syncAvatarIfNeeded()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral == peripheral else { return }
        if characteristic.uuid == OfflineSync.uuid {
            offline.received(characteristic, error: error)
            return
        }
        if characteristic == firmwareControl {
            receiveFirmwareStatus(characteristic, error: error)
            return
        }
        if [deviceInfoID, compatibilitySettingsID, displayInfoID].contains(characteristic.uuid) {
            pendingDeviceInfo.remove(characteristic.uuid)
            guard error == nil, let data = characteristic.value, let info = CharmDeviceInfo(data, includesLayout: characteristic.uuid == displayInfoID) else {
                if deviceInfo == nil && pendingDeviceInfo.isEmpty {
                    deviceInfoStatus = "Couldn’t read Stick settings. Disconnect and reconnect to try again."
                }
                return
            }
            if characteristic.uuid == compatibilitySettingsID {
                settingsControl = characteristic
            } else if settingsControl == nil {
                settingsControl = dedicatedSettingsControl
            }
            if deviceInfo?.supportsDisplayLayout == true && !info.supportsDisplayLayout { return }
            deviceInfoStatus = nil
            deviceInfo = info
            if firmwarePhase == .rebooting, firmwareLinkRestarted, let target = firmwareTarget,
               peripheral.identifier == target.id {
                if info.version == target.version {
                    finishFirmwareUpdate("Stick firmware \(target.version) installed.")
                } else {
                    finishFirmwareUpdate("The Stick restarted with firmware \(info.version). Try installing the update again.")
                }
            }
            requestWidebandIfReady()
            if let expectedSettings {
                var confirmed = info.settings
                if !expectsDisplayLayout {
                    confirmed.layout = expectedSettings.layout
                    confirmed.hideBattery = expectedSettings.hideBattery
                }
                if confirmed == expectedSettings { finishSettings(nil) }
            }
            if let pendingAvatarChecksum, info.avatarChecksum == pendingAvatarChecksum {
                finishAvatar(nil)
            }
            syncAvatarIfNeeded()
            return
        }
        if characteristic.uuid == clipInfoID || characteristic.uuid == clipDataID {
            guard error == nil, let data = characteristic.value else {
                failTransfer("Couldn’t read the voice clip.")
                return
            }
            if characteristic.uuid == clipInfoID { startTransfer(data) }
            else { receiveChunk(data) }
            return
        }
        if characteristic.uuid == tapID, error == nil, characteristic.value?.count == 1 {
            lastTap = .now
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral == peripheral else { return }
        if characteristic.uuid == OfflineSync.uuid {
            offline.wrote(characteristic, error: error)
            return
        }
        if characteristic == firmwareControl {
            advanceFirmwareUpdate(peripheral, characteristic: characteristic, error: error)
            return
        }
        if characteristic.uuid == settingsID || characteristic.uuid == compatibilitySettingsID {
            if error != nil {
                if pendingAvatarChecksum != nil {
                    finishAvatar("Couldn’t send the avatar. Check Bluetooth pairing and retry.")
                } else if expectedSettings != nil {
                    finishSettings("Couldn’t apply Stick settings. Check Bluetooth pairing and try again.")
                    syncAvatarIfNeeded()
                }
            }
        } else if characteristic.uuid == clipDataID {
            if requestingWideband {
                requestingWideband = false
                advanceTransfer(characteristic)
                return
            }
            guard transfer != nil else { return }
            if error == nil { peripheral.readValue(for: characteristic) }
            else { failTransfer("Couldn’t request audio. Check Bluetooth pairing and try again.") }
        }
    }

    func installFirmware(_ version: Version) {
        guard !updatingFirmware, connected, let peripheral, firmwareControl != nil,
              let installed = deviceInfo?.version, installed < version else { return }
        guard transfer == nil, !applyingSettings, offline.phase != .syncing else {
            firmwareUpdateStatus = "Wait for the current Stick operation to finish, then retry."
            return
        }
        firmwareTarget = (peripheral.identifier, version)
        firmwarePhase = .downloading
        updatingFirmware = true
        firmwareUpdateStatus = "Downloading firmware…"
        firmwareDownload = Task { @MainActor [weak self] in
            do {
                let image = try await StickFirmware.download(version: version)
                try Task.checkCancellation()
                self?.startFirmwareTransfer(image)
            } catch {
                guard !Task.isCancelled else { return }
                self?.finishFirmwareUpdate("Couldn’t download the firmware release. Try again.")
            }
        }
    }

    private func startFirmwareTransfer(_ image: StickFirmware) {
        guard firmwarePhase == .downloading, connected, let peripheral,
              peripheral.identifier == firmwareTarget?.id, let firmwareControl, transfer == nil else {
            finishFirmwareUpdate("The Stick is busy or disconnected. Reconnect and try again.")
            return
        }
        previousIdleTimerSetting = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        firmwarePayload = image.payload
        firmwareOffset = 0
        firmwarePhase = .starting
        firmwareUpdateStatus = "Preparing Stick…"
        var packet = Data([1])
        packet.append(image.metadata)
        peripheral.writeValue(packet, for: firmwareControl, type: .withResponse)
        armFirmwareTimeout()
    }

    private func advanceFirmwareUpdate(_ peripheral: CBPeripheral, characteristic: CBCharacteristic, error: Error?) {
        guard let firmwarePhase, firmwarePhase != .downloading, firmwarePhase != .rebooting else { return }
        guard error == nil else {
            interruptFirmwareUpdate("Bluetooth couldn’t send the firmware. Reconnect and try again.")
            return
        }
        armFirmwareTimeout()
        if firmwarePhase == .receiving {
            firmwareUpdateProgress = Double(firmwareOffset) / Double(firmwarePayload.count)
            sendFirmwareChunk(peripheral, characteristic: characteristic)
        } else {
            peripheral.readValue(for: characteristic)
        }
    }

    private func receiveFirmwareStatus(_ characteristic: CBCharacteristic, error: Error?) {
        guard let peripheral, let phase = firmwarePhase, phase == .starting || phase == .committing else { return }
        guard error == nil, let value = characteristic.value, value.count == 1, let state = value.first else {
            interruptFirmwareUpdate("Couldn’t read the Stick’s update status. Check its installed version after reconnecting.")
            return
        }
        switch (phase, state) {
        case (.starting, 1):
            firmwarePhase = .receiving
            firmwareUpdateStatus = "Sending firmware. Keep Charm Link open and near the Stick."
            firmwareUpdateProgress = 0
            armFirmwareTimeout()
            sendFirmwareChunk(peripheral, characteristic: characteristic)
        case (.committing, 2):
            firmwarePhase = .rebooting
            firmwarePayload = Data()
            firmwareUpdateProgress = nil
            firmwareUpdateStatus = "Waiting for the Stick to restart…"
            armFirmwareTimeout()
        case (.starting, 4):
            finishFirmwareUpdate("The Stick is busy. Finish recording and try again.")
        case (.starting, 5):
            finishFirmwareUpdate("Charge the Stick to at least 40% and try again.")
        default:
            interruptFirmwareUpdate("The Stick rejected the update. Check its installed version and try again.")
        }
    }

    private func sendFirmwareChunk(_ peripheral: CBPeripheral, characteristic: CBCharacteristic) {
        if firmwareOffset == firmwarePayload.count {
            firmwarePhase = .committing
            firmwareUpdateStatus = "Verifying firmware on the Stick…"
            peripheral.writeValue(Data([3]), for: characteristic, type: .withResponse)
            return
        }
        let capacity = min(480, peripheral.maximumWriteValueLength(for: .withResponse)) - 5
        guard capacity > 0 else {
            interruptFirmwareUpdate("The Bluetooth connection can’t transfer firmware.")
            return
        }
        let end = min(firmwareOffset + capacity, firmwarePayload.count)
        var packet = Data([2])
        packet.appendLittleEndian(UInt32(firmwareOffset))
        packet.append(firmwarePayload[firmwareOffset..<end])
        firmwareOffset = end
        peripheral.writeValue(packet, for: characteristic, type: .withResponse)
    }

    private func armFirmwareTimeout() {
        firmwareTimeout?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.firmwarePhase == .rebooting {
                self.finishFirmwareUpdate("Couldn’t confirm the installed version. Reconnect and check the Stick firmware version.")
            } else {
                self.interruptFirmwareUpdate("The firmware update timed out. Check the installed version after reconnecting.")
            }
        }
        firmwareTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + (firmwarePhase == .rebooting ? 60 : 20), execute: timeout)
    }

    private func interruptFirmwareUpdate(_ message: String) {
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        finishFirmwareUpdate(message)
    }

    private func finishFirmwareUpdate(_ message: String) {
        if let previousIdleTimerSetting {
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimerSetting
            self.previousIdleTimerSetting = nil
        }
        firmwareTimeout?.cancel()
        firmwareTimeout = nil
        firmwareDownload?.cancel()
        firmwareDownload = nil
        firmwareTarget = nil
        firmwareLinkRestarted = false
        firmwarePhase = nil
        firmwarePayload = Data()
        firmwareUpdateProgress = nil
        updatingFirmware = false
        firmwareUpdateStatus = message
    }

    private func requestWidebandIfReady() {
        guard !updatingFirmware, !requestedWideband, transfer == nil, let peripheral, let clipData,
              let deviceInfo, deviceInfo.version >= Version(components: [1, 4, 0]) else { return }
        requestedWideband = true
        requestingWideband = true
        var command = Data()
        command.appendLittleEndian(UInt32(0))
        command.appendLittleEndian(StickAudioFormat.imaAdpcm.rawValue)
        peripheral.writeValue(command, for: clipData, type: .withResponse)
    }

    private func startTransfer(_ info: Data) {
        guard let clipData, [8, 12, 16].contains(info.count) else { return }
        func field(_ offset: Int) -> UInt32 {
            info.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
        }
        let generation = field(0)
        let length = Int(field(4))
        let live = info.count >= 12
        let format: StickAudioFormat
        if info.count == 16 {
            guard field(12) == StickAudioFormat.imaAdpcm.rawValue else { return }
            format = .imaAdpcm
        } else {
            format = .muLaw
        }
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
            guard transfer.generation == generation, transfer.live == live, transfer.format == format, length >= transfer.length else { return }
            transfer.length = length
            transfer.complete = state == 1
        } else {
            guard !live || lastStreamGeneration != generation else { return }
            voice.cancel()
            diagnostics.record(.audioStarted)
            transfer = VoiceTransfer(generation: generation, length: length, live: live, complete: state == 1, format: format)
            if live {
                lastStreamGeneration = generation
                voice.beginLive(format: format)
            } else {
                voice.status = "Receiving voice clip…"
            }
        }
        advanceTransfer(clipData)
    }

    private func advanceTransfer(_ characteristic: CBCharacteristic) {
        guard !requestingWideband, let transfer, transfer.pendingBytes == 0 else { return }
        let remaining = transfer.length - transfer.offset
        if remaining == 0 && transfer.complete {
            transferTimeout?.cancel()
            transferTimeout = nil
            self.transfer = nil
            diagnostics.record(.audioReceived)
            if transfer.live { voice.endLive() }
            else { voice.transcribe(transfer.audio) }
            requestWidebandIfReady()
            return
        }
        let readSize = transfer.nextReadSize(notifying: characteristic.isNotifying)
        if readSize > 0 {
            transfer.pendingBytes = readSize
            var command = Data()
            command.appendLittleEndian(transfer.generation)
            command.appendLittleEndian(UInt32(transfer.offset))
            peripheral?.writeValue(command, for: characteristic, type: .withResponse)
        }
        transferTimeout?.cancel()
        let recoverTail = transfer.waitingForTail
        let timeout = DispatchWorkItem { [weak self, weak transfer] in
            guard let self, let transfer, self.transfer === transfer else { return }
            if recoverTail {
                // The final length can arrive before the last notification.
                transfer.requestRecovery(through: transfer.length)
                self.advanceTransfer(characteristic)
            } else {
                self.failTransfer("Voice transfer timed out. Try another recording.")
            }
        }
        transferTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + (recoverTail ? 0.5 : 12), execute: timeout)
    }

    private func receiveChunk(_ data: Data) {
        guard let clipData, let transfer else { return }
        let chunk: Data
        switch transfer.receive(data, notifying: clipData.isNotifying) {
        case .ignored: return
        case .invalid:
            failTransfer("Recording changed or the audio transfer was incomplete.")
            return
        case .gap:
            advanceTransfer(clipData)
            return
        case .audio(let bytes): chunk = bytes
        }
        if transfer.live {
            voice.appendLive(chunk)
        } else {
            transfer.audio.append(chunk)
            let percentage = transfer.offset * 100 / transfer.length
            if percentage - transfer.displayedPercentage >= 5 {
                transfer.displayedPercentage = percentage
                voice.status = "Receiving voice clip… \(percentage)%"
            }
        }
        advanceTransfer(clipData)
    }

    private func failTransfer(_ message: String) {
        diagnostics.record(.audioFailed)
        transferTimeout?.cancel()
        transferTimeout = nil
        if transfer?.live == true { voice.interruptTransfer() }
        transfer = nil
        voice.status = message
    }

    private func failSetup(_ peripheral: CBPeripheral) {
        diagnostics.record(.setupFailed)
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
        WindowGroup {
            let charm = appDelegate.charm
            TabView {
                CharmLinkView(charm: charm)
                    .tabItem { Label("Charm", systemImage: "waveform") }
                CharmHistoryView(history: charm.voice.history)
                    .tabItem { Label("History", systemImage: "clock") }
                CharmSettingsView(charm: charm, voice: charm.voice, delivery: charm.voice.delivery, diagnostics: charm.diagnostics)
                    .tabItem { Label("Settings", systemImage: "gearshape") }
            }
            #if canImport(Voz)
            .task { charm.voice.restoreEnginePreference() }
            #endif
        }
    }
}


private struct CharmLinkView: View {
    @ObservedObject var charm: CharmConnection
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "waveform")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Stick S3")
                                .font(.body.weight(.semibold))
                            Text(charm.status)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)

                    if charm.connected, let percent = charm.deviceInfo?.batteryPercent {
                        LabeledContent("Battery", value: "\(percent)%")
                    }
                    if let lastTap = charm.lastTap {
                        LabeledContent("Last press", value: lastTap.formatted(date: .omitted, time: .standard))
                    }
                    if !charm.connected && !charm.connecting {
                        Button("Connect Stick S3", action: charm.connect)
                    }
                }
                OfflineSection(sync: charm.offline).disabled(charm.updatingFirmware)
                Section("Transcript") {
                    CharmTranscriptView(voice: charm.voice, instruction: charm.connected ?
                        (charm.deviceInfo?.talkMode ?? .pushToTalk).instruction :
                        "Connect your Stick to record and transcribe on this iPhone.")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Charm Link")
        }
        .onChange(of: scenePhase, initial: true) {
            if scenePhase == .active { charm.voice.delivery.resume() }
        }
    }
}
