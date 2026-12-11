import SwiftUI

private struct CharmVersions: Decodable {
    let app: Version
    let firmware: Version
    let bridge: Version
    var firmwareOTA: Version? = nil

    static let bundled = Self(app: Version("1.3.0")!, firmware: Version("1.3.0")!, bridge: Version("1.1.0")!)
    static let source = URL(string: "https://raw.githubusercontent.com/0libote/stick-s3-charm/main/versions.json")!
}

final class CharmDiagnostics: ObservableObject {
    enum Stage: String {
        case connected = "Bluetooth connected"
        case disconnected = "Bluetooth disconnected"
        case setupFailed = "Bluetooth setup failed"
        case audioStarted = "Audio transfer started"
        case audioReceived = "Audio transfer complete"
        case audioFailed = "Audio transfer interrupted"
        case settingsApplied = "Stick settings applied"
        case settingsFailed = "Stick settings write failed"
        case transcriptionComplete = "On-device transcription complete"
        case transcriptionEmpty = "No speech recognized"
        case transcriptionFailed = "On-device transcription failed"
        case bridgeQueued = "Bridge queued transcript"
        case bridgeAccepted = "ChatGPT accepted bridge callback"
        case bridgeFailed = "Bridge delivery failed"
        case bridgeRetry = "Bridge delivery retry scheduled"
        case bridgeChecked = "Bridge version read"
        case bridgeCheckFailed = "Bridge version unavailable"
    }

    private struct Entry: Codable {
        let date: Date
        let stage: String
    }

    private static let key = "CharmDiagnosticStages"
    @Published private var entries = (UserDefaults.standard.data(forKey: key)
        .flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []).suffix(100)

    func record(_ stage: Stage) {
        entries.append(Entry(date: .now, stage: stage.rawValue))
        entries = entries.suffix(100)
        UserDefaults.standard.set(try? JSONEncoder().encode(Array(entries)), forKey: Self.key)
    }

    func clear() {
        entries = []
        UserDefaults.standard.removeObject(forKey: Self.key)
    }

    var report: String {
        entries.map { "\($0.date.ISO8601Format()) \($0.stage)" }.joined(separator: "\n")
    }
}

struct CharmSettingsView: View {
    @ObservedObject var charm: CharmConnection
    @ObservedObject var voice: CharmVoice
    @ObservedObject var delivery: CharmDelivery
    @ObservedObject var diagnostics: CharmDiagnostics
    @State private var latest = CharmVersions.bundled
    @State private var checking = false
    @State private var updateStatus: String?
    @State private var bridgeVersion: Version?
    @State private var bridgeStatus: String?
    private let appVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap(Version.init)

    var body: some View {
        NavigationStack {
            List {
                Section("Stick S3") {
                    LabeledContent("Connection", value: charm.status)
                    if charm.connected || charm.connecting {
                        Button(charm.connected ? "Disconnect" : "Cancel connection", action: charm.disconnect)
                    } else {
                        Button("Connect Stick S3", action: charm.connect)
                    }
                    if let info = charm.deviceInfo {
                        Picker("Talk mode", selection: setting(info, \.mode)) {
                            ForEach(TalkMode.allCases) { Text($0.title).tag($0) }
                        }
                        .disabled(charm.applyingSettings)
                        Text(info.talkMode.instruction).font(.subheadline).foregroundStyle(.secondary)
                        if info.supportsPowerOff {
                            Picker("Auto power off", selection: setting(info, \.powerOffTimeout)) {
                                ForEach(StickSettings.PowerOffTimeout.allCases) { Text($0.title).tag($0) }
                            }
                            .disabled(charm.applyingSettings)
                            Text("Powers off after inactivity. Press the side power button to turn the Stick back on.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        if !info.supportsCustomSettings {
                            Toggle("Power saving", isOn: Binding(
                                get: { info.powerSaving },
                                set: { charm.setDeviceSettings(.legacy(mode: info.talkMode, saving: $0)) }
                            ))
                            .disabled(charm.applyingSettings)
                            Text("Firmware 1.2.0 adds display and status light controls.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    } else if charm.connected {
                        Text(charm.deviceInfoStatus ?? "Reading Stick settings…")
                            .foregroundStyle(.secondary)
                    }
                    if let status = charm.settingsStatus { Text(status).foregroundStyle(.secondary) }
                }
                if let info = charm.deviceInfo, info.supportsCustomSettings {
                    displaySettings(info)
                    lightSettings(info)
                }
                Section("Appearance") {
                    NavigationLink {
                        CharmAvatarView(charm: charm)
                    } label: {
                        Label("Avatars", systemImage: "face.smiling")
                    }
                }
                #if canImport(Voz)
                Section("Transcription") {
                    Picker("Engine", selection: Binding(
                        get: { voice.vozEnabled },
                        set: { useVoz in
                            if useVoz { voice.prepareVoz(select: true) }
                            else { voice.useAppleSpeech() }
                        }
                    )) {
                        Text("Apple Speech").tag(false)
                        Text("Voz (Recommended)").tag(true)
                    }
                    .disabled(voice.tryingVoz)
                    Text("Voz transcribes live on your iPhone and reviews short recordings in full when you release. It needs a one-time download of about 337 MB.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    if let progress = voice.vozProgress {
                        ProgressView(value: progress) {
                            Text(voice.vozStatus ?? "Downloading Voz…")
                        } currentValueLabel: {
                            Text(progress.formatted(.percent.precision(.fractionLength(0))))
                        }
                    } else if let status = voice.vozStatus {
                        Text(status).font(.subheadline).foregroundStyle(.secondary)
                    }
                    if voice.testArmed {
                        Button("Cancel test", action: voice.disarmTest)
                        Text("Open the Charm tab and record within two minutes.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        Button("Test Apple Speech and Voz") { voice.prepareVoz(select: false) }
                            .disabled(voice.tryingVoz || !charm.connected)
                        Text("Compare both engines on one recording. Automatic delivery is paused for that recording.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                #endif
                Section("Private Dot bridge") {
                    NavigationLink {
                        CharmDeliverySettings(delivery: delivery)
                    } label: {
                        Label("Pairing and delivery", systemImage: "link")
                    }
                }
                Section("Software versions") {
                    versionRow("App", installed: appVersion, latest: latest.app, unavailable: "Unknown")
                    versionRow("Stick firmware", installed: charm.deviceInfo?.version, latest: latest.firmware,
                               unavailable: charm.connected ? "Version unavailable" : "Disconnected")
                    versionRow("Dot bridge", installed: bridgeVersion, latest: latest.bridge,
                               unavailable: bridgeStatus ?? (delivery.deviceID == nil ? "Unpaired" : "Not checked"))
                    Button(checking ? "Checking…" : "Check for updates") { Task { await checkVersions() } }
                        .disabled(checking)
                    if let available = latest.firmwareOTA, available == latest.firmware,
                       let installed = charm.deviceInfo?.version, installed < available {
                        if charm.firmwareUpdateAvailable {
                            Button("Install firmware \(available)") { charm.installFirmware(available) }
                                .disabled(charm.updatingFirmware || charm.applyingSettings)
                        } else if charm.connected {
                            Text("Install OTA-capable firmware over USB to enable Bluetooth updates.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let progress = charm.firmwareUpdateProgress {
                        ProgressView(value: progress)
                            .accessibilityLabel("Firmware transfer")
                    }
                    if let status = charm.firmwareUpdateStatus {
                        Text(status).foregroundStyle(.secondary)
                    }
                    if let updateStatus { Text(updateStatus).foregroundStyle(.secondary) }
                    Link("Installation instructions", destination: URL(string: "https://github.com/0libote/stick-s3-charm#readme")!)
                }
                Section("Diagnostics") {
                    if let info = charm.deviceInfo {
                        LabeledContent("Recordings since boot", value: String(info.recordings))
                        LabeledContent("Audio errors since boot", value: String(info.audioErrors))
                    }
                    if diagnostics.report.isEmpty {
                        Text("No events logged yet.").foregroundStyle(.secondary)
                    } else {
                        NavigationLink("View event log") {
                            List {
                                Text(diagnostics.report)
                                    .font(.footnote.monospaced())
                                    .textSelection(.enabled)
                            }
                            .navigationTitle("Event log")
                            .navigationBarTitleDisplayMode(.inline)
                        }
                        ShareLink(item: diagnosticReport) { Label("Share diagnostics", systemImage: "square.and.arrow.up") }
                        Button("Clear event log", role: .destructive) { diagnostics.clear() }
                    }
                    Text("Logs contain timestamps and event stages. Audio, transcripts, and credentials are excluded.")
                        .foregroundStyle(.secondary)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Settings")
            .task(id: delivery.deviceID) { await refreshBridge() }
        }
    }

    private func setting<Value>(_ info: CharmDeviceInfo, _ key: WritableKeyPath<StickSettings, Value>) -> Binding<Value> {
        Binding(get: { info.settings[keyPath: key] }, set: { value in
            var settings = info.settings
            settings[keyPath: key] = value
            charm.setDeviceSettings(settings)
        })
    }

    private func displaySettings(_ info: CharmDeviceInfo) -> some View {
        Section("Display") {
            Picker("Brightness", selection: setting(info, \.brightness)) {
                Text("Low").tag(UInt8(32))
                Text("Medium").tag(UInt8(65))
                Text("Bright").tag(UInt8(100))
                Text("Very bright").tag(UInt8(180))
                Text("Maximum").tag(UInt8(255))
                if ![32, 65, 100, 180, 255].contains(info.settings.brightness) {
                    Text("Custom").tag(info.settings.brightness)
                }
            }
            Picker("Turn screen off after", selection: setting(info, \.timeout)) {
                ForEach(StickSettings.ScreenTimeout.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Animate face", isOn: setting(info, \.animates))
            Text("The screen dims halfway to the timeout. The blue button wakes it and still works for recording.")
                .font(.subheadline).foregroundStyle(.secondary)
        }
        .disabled(charm.applyingSettings)
    }

    private func lightSettings(_ info: CharmDeviceInfo) -> some View {
        Section("Green status light") {
            Text("Turn on when any selected condition is true. Leave all off to keep it dark during normal use.")
                .font(.subheadline).foregroundStyle(.secondary)
            ForEach(StickSettings.LightCondition.allCases) { condition in
                Toggle(condition.rawValue, isOn: Binding(
                    get: { info.settings.lightEnabled(condition) },
                    set: { enabled in
                        var settings = info.settings
                        settings.setLight(condition, enabled: enabled)
                        charm.setDeviceSettings(settings)
                    }
                ))
            }
            Text("The Stick still controls the light in firmware download mode.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .disabled(charm.applyingSettings)
    }

    private var diagnosticReport: String {
        """
        Charm Link \(appVersion?.description ?? "unknown")
        Stick \(charm.deviceInfo?.version.description ?? "unknown")
        Bridge \(bridgeVersion?.description ?? "unknown")
        Recordings since boot: \(charm.deviceInfo.map { String($0.recordings) } ?? "unknown")
        Audio errors since boot: \(charm.deviceInfo.map { String($0.audioErrors) } ?? "unknown")

        \(diagnostics.report)
        """
    }

    private func versionRow(_ name: String, installed: Version?, latest: Version, unavailable: String) -> some View {
        LabeledContent(name) {
            VStack(alignment: .trailing) {
                Text(installed?.description ?? unavailable)
                if let installed, installed < latest {
                    Text("Update available · \(latest.description)").font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }

    private func refreshBridge() async {
        bridgeVersion = nil
        bridgeStatus = nil
        guard let deviceID = delivery.deviceID else { return }
        let result = await delivery.readVersion()
        guard !Task.isCancelled, delivery.deviceID == deviceID else { return }
        bridgeVersion = result
        bridgeStatus = result == nil ? "Version unavailable" : nil
        diagnostics.record(result == nil ? .bridgeCheckFailed : .bridgeChecked)
    }

    private func checkVersions() async {
        checking = true
        defer { checking = false }
        await refreshBridge()
        do {
            var request = URLRequest(url: CharmVersions.source, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
            request.httpShouldHandleCookies = false
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 1024 else {
                throw URLError(.badServerResponse)
            }
            latest = try JSONDecoder().decode(CharmVersions.self, from: data)
            updateStatus = "Compared with the versions published in the project repository."
        } catch {
            latest = .bundled
            updateStatus = "Couldn’t check published versions. Showing the versions listed by this app build."
        }
    }
}
