import Security
import SwiftUI
import UIKit

@MainActor
final class CharmDelivery: ObservableObject {
    struct Device: Codable {
        let url: URL
        let id: String
        let token: String
    }

    private struct Request: Codable {
        let requestId: UUID
        let text: String
        let created: Date
        var attempts = 0
    }

    private struct DeliveryReply: Decodable {
        let state: String
        let reply: String?
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    @Published private(set) var deviceID: String?
    @Published private(set) var status: String?
    @Published private(set) var enabled = false
    @Published private(set) var busy = false
    @Published private(set) var answer: String?
    @Published private(set) var waitingForReply = false
    var showOnStick: ((String) -> Void)?
    private var replyTask: Task<Void, Never>?
    private static let pendingKey = "CharmPendingReply"
    private var device: Device?
    private var outbox: [Request] = []
    private var delivery: Task<Void, Never>?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    private static let service = "personal.sticks3.charmlink.bridge"
    private static let enabledKey = "CharmBridgeAutomaticDelivery"
    private static let outboxURL = URL.applicationSupportDirectory
        .appending(path: "CharmDelivery", directoryHint: .isDirectory)
        .appending(path: "outbox.json")

    private let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)

    private let diagnostics: CharmDiagnostics

    init(diagnostics: CharmDiagnostics) {
        self.diagnostics = diagnostics
        loadDevice()
    }

    func resume() {
        if device == nil { loadDevice() }
        if replyTask == nil { checkReply() }
        startDelivery()
    }

    private func loadDevice() {
        // After a restart, protected Keychain items are available after the first unlock.
        var query = Self.keyQuery
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let saved = try? JSONDecoder().decode(Device.self, from: data) else { return }
        device = saved
        deviceID = saved.id
        enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        if enabled, let data = try? Data(contentsOf: Self.outboxURL) {
            outbox = (try? JSONDecoder().decode([Request].self, from: data)) ?? []
        }
    }

    func setEnabled(_ value: Bool) {
        guard device != nil else { return }
        enabled = value
        UserDefaults.standard.set(value, forKey: Self.enabledKey)
        if value {
            status = "Automatic transcript delivery is on."
            startDelivery()
        } else {
            clearReply()
            delivery?.cancel()
            outbox.removeAll()
            try? saveOutbox()
            status = "Delivery paused. New transcripts stay on this iPhone."
        }
    }

    private func clearReply() {
        replyTask?.cancel()
        replyTask = nil
        waitingForReply = false
        answer = nil
        UserDefaults.standard.removeObject(forKey: Self.pendingKey)
    }

    // Keep just the latest request ID across launches. Never resubmit text to check delivery.
    func refreshReply() {
        replyTask?.cancel()
        replyTask = nil
        checkReply()
    }

    private func checkReply() {
        guard enabled, let device, replyTask == nil,
              let id = UserDefaults.standard.string(forKey: Self.pendingKey) else { return }
        waitingForReply = true
        replyTask = Task { @MainActor [weak self] in
            defer { if !Task.isCancelled { self?.replyTask = nil } }
            var accepted = false
            for delay in [1, 2, 4, 8, 15, 30, 60] {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard let self, self.enabled, !Task.isCancelled else { return }
                guard let (data, response) = try? await self.call(device.url, path: "device/result",
                    body: ["requestId": id], token: device.token), !Task.isCancelled else { continue }
                if [401, 403, 404].contains(response.statusCode) {
                    self.clearReply()
                    return
                }
                guard response.statusCode == 200,
                      let result = try? JSONDecoder().decode(DeliveryReply.self, from: data) else { continue }
                if result.state == "failed" {
                    self.clearReply()
                    self.status = "The bridge couldn’t deliver this transcript."
                    self.diagnostics.record(.bridgeFailed)
                    return
                }
                guard result.state == "delivered" else { continue }
                if !accepted {
                    self.diagnostics.record(.bridgeAccepted)
                    self.status = "ChatGPT accepted the transcript."
                    accepted = true
                }
                guard let reply = result.reply, !reply.isEmpty, reply.utf8.count <= 72,
                      reply.utf8.allSatisfy({ (32...126).contains($0) }) else { continue }
                self.clearReply()
                self.answer = reply
                self.diagnostics.record(.bridgeReply)
                if UserDefaults.standard.bool(forKey: "CharmDisplayReplies") { self.showOnStick?(reply) }
                return
            }
        }
    }

    func pair(url rawURL: String, code: String) async {
        guard device == nil, !busy,
              let parts = URLComponents(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.port == nil, parts.query == nil,
              parts.fragment == nil, ["", "/"].contains(parts.path),
              let url = parts.url else {
            status = "Enter the HTTPS address of your bridge."
            return
        }
        busy = true
        defer { busy = false }
        do {
            let (data, response) = try await call(url, path: "device/pair", body: ["code": code.trimmingCharacters(in: .whitespacesAndNewlines)])
            guard response.statusCode == 200 else {
                status = "Pairing failed. Check the address and one-time code."
                return
            }
            let reply = try JSONDecoder().decode([String: String].self, from: data)
            guard let id = reply["id"], UUID(uuidString: id) != nil,
                  let token = reply["token"], token.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else {
                status = "The bridge returned an invalid pairing response."
                return
            }
            let paired = Device(url: url, id: id, token: token)
            var item = Self.keyQuery
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            item[kSecValueData as String] = try JSONEncoder().encode(paired)
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
                status = "Couldn’t save the phone credential. Revoke this device ID on your bridge: \(id)"
                return
            }
            device = paired
            deviceID = id
            status = "Phone paired. Turn on automatic delivery when you’re ready."
        } catch {
            status = "Couldn’t reach the bridge for pairing."
        }
    }

    func revoke() async {
        guard let device, !busy else { return }
        setEnabled(false)
        busy = true
        defer { busy = false }
        do {
            let (_, response) = try await call(device.url, path: "device/revoke", body: Empty(), token: device.token)
            guard response.statusCode == 200 || response.statusCode == 401 else {
                status = "Couldn’t revoke the phone. Use the bridge’s owner page or try again."
                return
            }
            guard [errSecSuccess, errSecItemNotFound].contains(SecItemDelete(Self.keyQuery as CFDictionary)) else {
                status = "The bridge revoked the phone, but iOS couldn’t delete the saved credential."
                return
            }
            self.device = nil
            deviceID = nil
            status = "Phone unpaired. Transcripts stay on this iPhone."
        } catch {
            status = "Couldn’t revoke the phone. Use the bridge’s owner page or try again."
        }
    }

    private static let maxTextBytes = 64 * 1024
    private static let maxBodyBytes = 128 * 1024

    private static func fits(_ text: String) -> Bool {
        guard text.utf8.count <= maxTextBytes else { return false }
        let body = ["requestId": "00000000-0000-0000-0000-000000000000", "text": text]
        return (try? JSONEncoder().encode(body).count).map { $0 <= maxBodyBytes } ?? false
    }

    private static func deliveryParts(_ transcript: String) -> [String] {
        if fits(transcript) { return [transcript] }
        var pieces: [String] = []
        var start = transcript.startIndex
        var end = start
        var textBytes = 0
        var jsonBytes = 0
        // Reserve room for the numbering and the fixed request fields.
        while end < transcript.endIndex {
            let character = transcript[end]
            let bytes = character.utf8.count
            let escapedBytes = character.unicodeScalars.reduce(0) { total, scalar in
                switch scalar.value {
                case 0...31: total + 6
                case 34, 47, 92: total + 2
                default: total + scalar.utf8.count
                }
            }
            if start < end && (textBytes + bytes > maxTextBytes - 32 || jsonBytes + escapedBytes > maxBodyBytes - 128) {
                pieces.append(String(transcript[start..<end]))
                start = end
                textBytes = 0
                jsonBytes = 0
            }
            textBytes += bytes
            jsonBytes += escapedBytes
            transcript.formIndex(after: &end)
        }
        if start < end { pieces.append(String(transcript[start..<end])) }
        return pieces.enumerated().map { "(\($0.offset + 1)/\(pieces.count)) \($0.element)" }
    }

    func accept(_ transcript: String) {
        guard enabled, device != nil else { return }
        outbox.removeAll { Date().timeIntervalSince($0.created) >= 3600 }
        let parts = Self.deliveryParts(transcript)
        guard parts.count <= 12 - outbox.count, parts.allSatisfy(Self.fits) else {
            status = "Couldn’t queue the full transcript. Copy or share it from Charm Link."
            return
        }
        let created = Date.now
        let requests = parts.map { Request(requestId: UUID(), text: $0, created: created) }
        outbox.append(contentsOf: requests)
        do { try saveOutbox() }
        catch {
            outbox.removeLast(requests.count)
            status = "Couldn’t save the outgoing transcript."
            return
        }
        clearReply()
        status = requests.count == 1 ? "Queued on this iPhone." : "Queued \(requests.count) transcript parts on this iPhone."
        startDelivery()
    }

    private static var keyQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "device"]
    }

    private func saveOutbox() throws {
        var folder = Self.outboxURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var metadata = URLResourceValues()
        metadata.isExcludedFromBackup = true
        try folder.setResourceValues(metadata)
        try JSONEncoder().encode(outbox).write(
            to: Self.outboxURL,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    private func startDelivery() {
        guard enabled, let device, !outbox.isEmpty, delivery == nil else { return }
        delivery = Task { @MainActor [weak self] in await self?.drain(to: device) }
    }

    private func drain(to device: Device) async {
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Submit charm transcript") { [weak self] in
            self?.delivery?.cancel()
            self?.endBackgroundTask()
        }
        defer {
            endBackgroundTask()
            delivery = nil
        }
        let maxAttempts = 5
        while enabled && !Task.isCancelled, let first = outbox.first {
            if Date().timeIntervalSince(first.created) >= 3600 || first.attempts >= maxAttempts {
                outbox.removeFirst()
                try? saveOutbox()
                status = "Delivery expired. Copy or share the latest transcript if needed."
                continue
            }
            outbox[0].attempts += 1
            do { try saveOutbox() }
            catch { status = "Couldn’t save delivery progress."; return }
            var throttled = false
            do {
                let body = ["requestId": first.requestId.uuidString, "text": first.text]
                let (data, response) = try await call(device.url, path: "transcripts", body: body, token: device.token)
                guard !Task.isCancelled, enabled else { return }
                throttled = response.statusCode == 429 || response.value(forHTTPHeaderField: "Retry-After") != nil
                guard outbox.first?.requestId == first.requestId else {
                    if throttled { try? await Task.sleep(for: .seconds(2 << first.attempts)) }
                    continue
                }
                if response.statusCode == 401 || response.statusCode == 403 {
                    setEnabled(false)
                    status = "Bridge rejected this phone. Re-pair it to send again."
                    diagnostics.record(.bridgeFailed)
                    return
                }
                if response.statusCode == 200 || response.statusCode == 202 {
                    let reply = try JSONDecoder().decode(DeliveryReply.self, from: data)
                    switch reply.state {
                    case "queued": diagnostics.record(.bridgeQueued); status = "Queued by your bridge."
                    case "delivered": diagnostics.record(.bridgeAccepted); status = "Bridge reports ChatGPT accepted this event."
                    case "failed": diagnostics.record(.bridgeFailed); status = "The bridge couldn’t deliver this transcript."
                    default: throw URLError(.cannotParseResponse)
                    }
                    outbox.removeFirst()
                    try? saveOutbox()
                    if outbox.isEmpty && reply.state != "failed" {
                        UserDefaults.standard.set(first.requestId.uuidString, forKey: Self.pendingKey)
                        checkReply()
                    }
                    continue
                }
                if response.statusCode < 500 && response.statusCode != 429 {
                    outbox.removeFirst()
                    try? saveOutbox()
                    status = "Bridge rejected this transcript."
                    diagnostics.record(.bridgeFailed)
                    continue
                }
            } catch {
                guard !Task.isCancelled, enabled else { return }
                guard outbox.first?.requestId == first.requestId else { continue }
            }
            if first.attempts + 1 >= maxAttempts {
                outbox.removeFirst()
                try? saveOutbox()
                status = "Delivery expired. Copy or share the latest transcript if needed."
                diagnostics.record(.bridgeFailed)
                guard throttled else { continue }
            } else {
                status = "Queued on this iPhone. Retrying bridge delivery."
                diagnostics.record(.bridgeRetry)
            }
            try? await Task.sleep(for: .seconds(2 << first.attempts))
        }
    }

    private func endBackgroundTask() {
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }

    func readVersion() async -> Version? {
        guard let device else { return nil }
        struct Reply: Decodable { let version: Version }
        guard let (data, response) = try? await call(device.url, path: "device/version", body: Empty(), token: device.token),
              response.statusCode == 200 else { return nil }
        return (try? JSONDecoder().decode(Reply.self, from: data))?.version
    }

    private struct Empty: Encodable {}

    private func call<T: Encodable>(_ origin: URL, path: String, body: T, token: String? = nil) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: origin.appending(path: path), timeoutInterval: 8)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, data.count <= 4096 else {
            throw URLError(.badServerResponse)
        }
        return (data, response)
    }
}

struct CharmDeliverySettings: View {
    @ObservedObject var delivery: CharmDelivery
    @AppStorage("CharmDisplayReplies") private var displayReplies = false
    @State private var url = ""
    @State private var code = ""

    var body: some View {
        Form {
            Section(delivery.deviceID == nil ? "Pair this iPhone" : "Transcript delivery") {
                if let id = delivery.deviceID {
                    Toggle("Send new transcripts automatically", isOn: Binding(
                        get: { delivery.enabled },
                        set: { delivery.setEnabled($0) }
                    ))
                    Text("When enabled, completed transcripts go to your bridge. Recordings stay on the phone.")
                        .foregroundStyle(.secondary)
                    Toggle("Show Dot replies on Stick", isOn: $displayReplies)
                        .disabled(!delivery.enabled)
                    Text("Anyone nearby can see replies for 12 seconds on a connected Stick with firmware 1.9.0 or later.")
                        .font(.footnote).foregroundStyle(.secondary)
                    LabeledContent("Device ID", value: id).textSelection(.enabled)
                    Button("Revoke this phone", role: .destructive) { Task { await delivery.revoke() } }
                        .disabled(delivery.busy)
                } else {
                    TextField("Bridge HTTPS address", text: $url)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("One-time pairing code", text: $code)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Pair phone") {
                        Task {
                            await delivery.pair(url: url, code: code)
                            code = ""
                        }
                    }
                    .disabled(delivery.busy || url.isEmpty || code.isEmpty)
                }
                if let status = delivery.status { Text(status).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Private Dot bridge")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct CharmDeliveryStatus: View {
    @ObservedObject var delivery: CharmDelivery

    var body: some View {
        if let answer = delivery.answer {
            Label("Dot", systemImage: "bubble.left").font(.headline)
            Text(answer).textSelection(.enabled)
        } else if delivery.waitingForReply {
            Button("Check for a Dot reply") { delivery.refreshReply() }
        }
        if let status = delivery.status { Text(status).font(.subheadline).foregroundStyle(.secondary) }
    }
}
