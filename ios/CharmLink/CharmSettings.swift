import SwiftUI

private struct CharmVersions: Decodable {
    let app: Version
    let firmware: Version
    let bridge: Version
    var firmwareOTA: Version? = nil

    static let bundled = Self(app: Version("1.4.0")!, firmware: Version("1.9.0")!, bridge: Version("1.2.0")!)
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
        case bridgeReply = "Dot reply received"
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

    func record(_ stage: Stage) { append(stage.rawValue) }

    func recordBattery(_ report: BatteryDiagnostics) {
        guard let start = report.start, let end = report.end else { return }
        let summary = "Battery \(report.active ? "active" : "ended") \(start)% → \(end)%, awake \(report.awake)s, asleep \(report.asleep)s"
        if let prior = entries.last(where: { $0.stage.hasPrefix("Battery ") }) {
            if prior.stage == summary { return }
            if report.active && prior.stage.hasPrefix("Battery active") && Date.now.timeIntervalSince(prior.date) < 1800 { return }
        }
        append(summary)
    }

    private func append(_ message: String) {
        entries.append(Entry(date: .now, stage: message))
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
                    }
                    if let status = charm.settingsStatus { Text(status).foregroundStyle(.secondary) }
                }
                if let info = charm.deviceInfo {
                    powerSettings(info)
                    displaySettings(info)
                    lightSettings(info)
                }
                Section("Appearance") {
                    NavigationLink {
                        StickDisplayPreview(charm: charm)
                    } label: {
                        Label("Display preview", systemImage: "rectangle.portrait")
                    }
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
                            Button("Install firmware \(available.description)") { charm.installFirmware(available) }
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
                    NavigationLink {
                        BatteryDiagnosticsView(charm: charm)
                    } label: {
                        Label("Battery diagnostics", systemImage: "battery.75percent")
                    }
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
                    Text("Logs contain timestamps, event stages and battery session readings. Audio, transcripts, and credentials are excluded.")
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

    private func powerSettings(_ info: CharmDeviceInfo) -> some View {
        Section {
            Picker("Screen timeout", selection: setting(info, \.timeout)) {
                ForEach(StickSettings.ScreenTimeout.allCases) { Text($0.title).tag($0) }
            }
            Picker("When the screen turns off on battery", selection: setting(info, \.keepConnected)) {
                VStack(alignment: .leading) {
                    Text("Stay connected")
                    Text("Keep Bluetooth ready for the phone. Uses more battery than deep sleep.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }.tag(true)
                VStack(alignment: .leading) {
                    Text("Deep sleep")
                    Text("Save the most battery. Bluetooth disconnects. Tap the blue button to wake and reconnect.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }.tag(false)
            }
            .pickerStyle(.inline)
            .disabled(!info.settings.canEnterStandby)
            Picker("Auto power off", selection: setting(info, \.powerOffTimeout)) {
                ForEach(StickSettings.PowerOffTimeout.allCases) { Text($0.title).tag($0) }
            }
        } header: {
            Text("Power & standby")
        } footer: {
            Text(info.settings.powerSummary)
        }
        .disabled(charm.applyingSettings)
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
            Toggle("Animate face", isOn: setting(info, \.animates))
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

private struct StickDisplayPreview: View {
    private enum Screen: String, CaseIterable, Identifiable {
        case ready = "Ready"
        case listening = "Listening"
        case latched = "Hands-free listening"
        case sending = "Sending"
        case sent = "Sent"
        case offline = "Offline"
        case disconnected = "No phone"
        case error = "Audio error"
        case tapped = "Tap sent"

        var id: Self { self }
        var linked: Bool { self != .offline && self != .disconnected }
        var active: Bool { self != .ready && linked }
        var recording: Bool { self == .listening || self == .latched }
    }

    @ObservedObject var charm: CharmConnection
    @State private var layout: StickSettings.DisplayLayout?
    @State private var animates: Bool?
    @State private var hideBattery: Bool?
    @State private var screen = Screen.ready
    @State private var previewTalkMode: TalkMode?

    private var currentLayout: StickSettings.DisplayLayout {
        layout ?? charm.deviceInfo?.settings.layout ?? .focus
    }

    private var currentAnimation: Bool { animates ?? charm.deviceInfo?.settings.animates ?? false }
    private var batteryHidden: Bool { hideBattery ?? charm.deviceInfo?.settings.hideBattery ?? false }
    private var talkMode: TalkMode { previewTalkMode ?? charm.deviceInfo?.settings.mode ?? .pushToTalk }

    var body: some View {
        Form {
            Section {
                display
                    .frame(width: 162, height: 288)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                Picker("Preview state", selection: $screen) {
                    ForEach(Screen.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Preview talk mode", selection: Binding(get: { talkMode }, set: { previewTalkMode = $0 })) {
                    ForEach(TalkMode.allCases) { Text($0.title).tag($0) }
                }
            }
            Section {
                Picker("Layout", selection: Binding(get: { currentLayout }, set: { layout = $0 })) {
                    ForEach(StickSettings.DisplayLayout.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Animate face", isOn: Binding(get: { currentAnimation }, set: { animates = $0 }))
                Toggle("Show battery only when low", isOn: Binding(get: { batteryHidden }, set: { hideBattery = $0 }))
                NavigationLink("Choose or draw an avatar") {
                    CharmAvatarView(charm: charm)
                }
            } footer: {
                Text("Focus shrinks the face during activity. Minimal hides it during activity. Classic keeps the original layout.")
            }
            Section {
                if let info = charm.deviceInfo {
                    Button("Apply to Stick") {
                        var settings = info.settings
                        settings.layout = currentLayout
                        settings.animates = currentAnimation
                        settings.hideBattery = batteryHidden
                        charm.setDeviceSettings(settings)
                    }
                    .disabled(charm.applyingSettings ||
                              (currentLayout == info.settings.layout && currentAnimation == info.settings.animates &&
                               batteryHidden == info.settings.hideBattery))
                    if let status = charm.settingsStatus { Text(status).foregroundStyle(.secondary) }
                } else {
                    Text("Connect your Stick to apply display changes.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Display preview")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var display: some View {
        let classic = currentLayout == .classic
        let compact = !classic && screen.active
        let minimal = compact && currentLayout == .minimal
        let background = color(0x0863)
        let muted = color(0xBDF7)
        let ice = color(0xA6DF)
        let mint = color(0x7FF6)
        let red = color(0xFC10)
        let amber = color(0xFD6E)
        let battery = charm.deviceInfo?.batteryPercent ?? 72
        let batteryText = charm.deviceInfo != nil && charm.deviceInfo?.batteryPercent == nil ? "--%" : "\(battery)%"
        let batteryAccessibility = !batteryHidden || battery <= 20 ? ", \(batteryText)" : ""
        let headerY: CGFloat = classic ? 26 : 15
        let labelY: CGFloat = classic ? 177 : compact ? 145 : 169
        let accent: Color = switch screen {
        case .listening, .latched, .error: red
        case .sending: amber
        case .sent, .tapped: mint
        default: ice
        }
        let recordingHint = screen == .latched || talkMode == .toggle ? "TAP TO SEND" : "RELEASE TO SEND"
        let idleHint: String = switch talkMode {
        case .pushToTalk: "HOLD TO RECORD"
        case .toggle: "TAP TO RECORD"
        case .both: "TAP OR HOLD\nTO RECORD"
        }
        let label: String = switch screen {
        case .listening, .latched: "Listening"
        case .sending: classic ? "Sending 64%" : "Sending"
        case .sent: classic ? "Sent 100%" : "Sent"
        case .offline: "Offline"
        case .disconnected: "No phone"
        case .error: classic ? "Audio error" : "Mic error"
        case .tapped: classic ? "Ready" : "Tap sent"
        default: "Ready"
        }
        let hint: String = switch screen {
        case .listening, .latched: recordingHint
        case .sending, .sent: "TO PHONE"
        case .disconnected: classic ? "CONNECT FOR VOICE" : "OPEN CHARM LINK"
        case .error: "TRY AGAIN"
        case .tapped: classic ? "TAP SENT" : idleHint
        default: idleHint
        }

        return GeometryReader { proxy in
            let scale = proxy.size.width / 135
            ZStack(alignment: .topLeading) {
                background
                if !classic {
                    Circle().fill(screen.linked ? mint : .clear)
                        .overlay { Circle().strokeBorder(screen.linked ? mint : muted) }
                        .frame(width: 6, height: 6).position(x: 13, y: 15)
                    Rectangle().fill(color(0x29CA)).frame(width: 115, height: 1).position(x: 67.5, y: 28)
                }
                lcdText(classic ? (screen.linked ? "PHONE LINKED" : "CHARM") : (screen.linked ? "Linked" : "Offline"),
                        size: 9, color: classic && screen.linked ? mint : muted)
                    .frame(width: classic ? 80 : 66, alignment: .leading).position(x: classic ? 48 : 54, y: headerY)
                if !batteryHidden || battery <= 20 {
                    lcdText(batteryText, size: 9, color: battery <= 20 ? color(0xFD0F) : muted)
                        .frame(width: 30, alignment: .trailing).position(x: classic ? 111 : 109, y: headerY)
                }
                if !minimal, let avatar = charm.selectedAvatar {
                    let size: CGFloat = compact ? 60 : 84
                    let y: CGFloat = (classic ? 103 : compact ? 79 : 101)
                    AvatarPreview(avatar: avatar, animated: currentAnimation)
                        .id(screen)
                        .frame(width: size, height: size).position(x: 67, y: y)
                }
                if !classic && screen.recording {
                    Circle().fill(red).frame(width: minimal ? 20 : 6, height: minimal ? 20 : 6)
                        .position(x: 67, y: minimal ? 79 : 125)
                }
                lcdText(label, size: 17, color: classic ? ice : accent)
                    .frame(width: 119).position(x: 67, y: labelY)
                if !classic && screen == .sending {
                    Rectangle().fill(color(0x29CA)).frame(width: 109, height: 5).position(x: 67.5, y: 168.5)
                    Rectangle().fill(accent).frame(width: 69, height: 5).position(x: 47.5, y: 168.5)
                    lcdText("64%", size: 9, color: accent).position(x: 67, y: 184)
                }
                if !classic {
                    Rectangle().fill(color(0x1947)).frame(width: 119, height: 28).position(x: 67.5, y: 214)
                }
                lcdText(hint, size: 9, color: classic ? muted : color(0xEFBF))
                    .frame(width: 109).position(x: 67, y: 214)
            }
            .frame(width: 135, height: 240)
            .scaleEffect(scale, anchor: .topLeading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(screen.linked ? "Phone linked" : "Phone offline")\(batteryAccessibility), \(label), \(hint)")
        }
    }

    private func lcdText(_ string: String, size: CGFloat, color: Color) -> some View {
        Text(string).font(.system(size: size, weight: .medium, design: .monospaced))
            .foregroundStyle(color).multilineTextAlignment(.center)
            .lineLimit(string.contains("\n") ? 2 : 1)
            .minimumScaleFactor(0.7)
    }

    private func color(_ value: UInt16) -> Color {
        Color(red: Double(value >> 11) / 31, green: Double((value >> 5) & 63) / 63,
              blue: Double(value & 31) / 31)
    }
}

private struct BatteryDiagnosticsView: View {
    @ObservedObject var charm: CharmConnection
    @Environment(\.scenePhase) private var phase

    var body: some View {
        List {
            if let info = charm.deviceInfo, info.version < BatteryDiagnostics.minimumFirmware {
                if let percent = info.batteryPercent {
                    LabeledContent("Battery level", value: "\(percent)%")
                }
                Text("Update the Stick to firmware \(BatteryDiagnostics.minimumFirmware.description) or later for voltage and battery sessions.")
            } else {
                if !charm.connected {
                    Label("Stick disconnected. Wake it to refresh the readings.", systemImage: "antenna.radiowaves.left.and.right.slash")
                } else if charm.batteryReadFailed {
                    Text("Couldn’t read the battery report. Reconnect the Stick to try again.")
                } else if charm.batteryReport == nil {
                    ProgressView("Waiting for a battery reading…")
                }
                if let report = charm.batteryReport {
                    readings(report)
                }
            }
        }
        .navigationTitle("Battery diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: charm.connected && phase == .active) {
            guard charm.connected, phase == .active else { return }
            while !Task.isCancelled {
                charm.refreshBattery()
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }

    private func duration(_ seconds: Int) -> String {
        Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
    }

    @ViewBuilder private func readings(_ report: BatteryDiagnostics) -> some View {
        Section {
            if let level = report.level {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(level)%").font(.largeTitle.bold()).monospacedDigit()
                    ProgressView(value: Double(level), total: 100)
                        .tint(level <= 20 ? .orange : .green)
                        .accessibilityLabel("Battery level")
                }
                .padding(.vertical, 6)
            }
            if report.currentMV > 0 { LabeledContent("Voltage", value: "\(report.currentMV) mV") }
            if let raw = report.raw { LabeledContent("Raw estimate", value: "\(raw)%") }
            LabeledContent("Received") {
                Text(report.received, format: .dateTime.day().month().hour().minute().second())
            }
        } header: {
            Text("Last reading")
        } footer: {
            Text("The displayed level smooths out short voltage changes. Readings pause during recording, transfers and deep sleep. They may update less often with the screen off.")
        }

        if let start = report.start, let end = report.end {
            Section {
                LabeledContent("Battery level", value: "\(start)% → \(end)%")
                LabeledContent("Voltage", value: "\(report.startMV) → \(report.endMV) mV")
                LabeledContent("Time on battery", value: duration(report.duration))
                LabeledContent("Awake or in light sleep", value: duration(report.awake))
                LabeledContent("Deep sleep", value: duration(report.asleep))
                if let drop = report.hourlyDrop {
                    LabeledContent("Estimated drain", value: "\(drop.formatted(.number.precision(.fractionLength(1)))) pts/hr")
                }
            } header: {
                Text(report.active && charm.connected ? "Current battery session" : "Last battery session")
            } footer: {
                Text("Estimated drain uses the percentage points lost per hour, including sleep. It appears after 30 minutes if the level hasn’t risen.")
            }
        } else {
            Section("Battery session") {
                Text("Unplug the Stick and use it on battery for a few seconds. Wake it to see time awake, deep sleep and the change in charge.")
            }
        }
    }
}
