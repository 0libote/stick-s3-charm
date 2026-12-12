import AVFoundation
import Speech
import SwiftUI
import UIKit
import UniformTypeIdentifiers
#if canImport(Voz)
import Voz
#endif

extension Data {
    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var littleEndian = value.littleEndian
        Swift.withUnsafeBytes(of: &littleEndian) { append(contentsOf: $0) }
    }
}

final class CharmVoice: ObservableObject {
    private static let sampleRate: UInt32 = 18_000
    // Match the Stick firmware's 30-second cap for 16-bit mono PCM.
    static let maxClipBytes = Int(sampleRate) * MemoryLayout<Int16>.size * 30

    @Published var status: String?
    @Published private(set) var transcript: String?
    let history: CharmHistory
    private let diagnostics: CharmDiagnostics
    @MainActor lazy var delivery = CharmDelivery(diagnostics: diagnostics)

    init(diagnostics: CharmDiagnostics, canDeliver: Bool = true, history: CharmHistory = CharmHistory()) {
        self.history = history
        self.diagnostics = diagnostics
        self.canDeliver = canDeliver
    }

    // Both Bluetooth formats transmit 8,000 encoded bytes per second.
    private static let segmentBytes = 32_000
    private var liveDecoder = StickAudioDecoder(format: .muLaw)
    private var liveID: UUID?
    private var liveEngine = "Apple Speech"
    private var liveAuthorized = false
    private var liveEnded = false
    private var liveBuffer = Data()
    private var recognizedLive = ""
    private var liveRequest: SFSpeechAudioBufferRecognitionRequest?
    private var liveSegmentBytes = 0
    private var liveTimeout: DispatchWorkItem?

    private let recognizer = SFSpeechRecognizer()
    private var task: SFSpeechRecognitionTask?
    private var activeClip: UUID?
    private var audioFile: URL?
    private let canDeliver: Bool
    private var deliverRecording = true
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    func cancel() {
        interruptTransfer()
        #if canImport(Voz)
        comparison = nil
        #endif
        transcript = nil
    }

    func interruptTransfer() {
        preserveInterruptedLive()
        #if canImport(Voz)
        if let comparison {
            comparison.preserveInterruptedLive()
            comparison.status = "Test recording interrupted."
        }
        #endif
    }

    func beginLive(format: StickAudioFormat) {
        cancel()
        deliverRecording = true
        #if canImport(Voz)
        if testArmed || preparingTest {
            deliverRecording = false
            if testArmed, let voz {
                disarmTest()
                let comparison = CharmVoice(diagnostics: diagnostics, canDeliver: false, history: history)
                comparison.voz = voz
                comparison.vozEnabled = true
                self.comparison = comparison
                comparison.beginLive(format: format)
            }
        }
        #endif
        let id = UUID()
        liveID = id
        liveDecoder = StickAudioDecoder(format: format)
        liveEngine = "Apple Speech"
        #if canImport(Voz)
        if deliverRecording, vozEnabled {
            liveEngine = "Voz"
            if let voz {
                beginVoz(voz, id: id)
            } else {
                status = "Preparing Voz for this recording…"
                vozSession = Task { @MainActor [weak self] in
                    guard !Task.isCancelled else { return }
                    self?.prepareVoz(select: true)
                    await self?.vozPreparation?.value
                    guard let self, self.liveID == id, !Task.isCancelled else { return }
                    guard let voz = self.voz else {
                        self.failLive("Voz couldn’t load. Try again or switch to Apple Speech in Settings.")
                        return
                    }
                    let buffered = self.liveBuffer
                    self.liveBuffer.removeAll()
                    self.beginVoz(voz, id: id)
                    for offset in stride(from: 0, to: buffered.count, by: 8_000) {
                        self.appendLive(buffered[offset..<min(offset + 8_000, buffered.count)])
                    }
                    if self.liveEnded {
                        self.status = "Finishing with Voz…"
                        self.vozInput?.finish()
                    }
                }
            }
            return
        }
        #endif
        status = "Listening with Apple Speech…"
        SFSpeechRecognizer.requestAuthorization { [weak self] authorization in
            DispatchQueue.main.async {
                guard let self, self.liveID == id else { return }
                guard authorization == .authorized else {
                    self.failLive("Allow Speech Recognition in Settings to transcribe clips.")
                    return
                }
                self.liveAuthorized = true
                self.processLiveAudio()
            }
        }
    }

    func appendLive(_ compressed: Data) {
        #if canImport(Voz)
        comparison?.appendLive(compressed)
        #endif
        guard liveID != nil else { return }
        #if canImport(Voz)
        if let vozInput {
            let samples = liveDecoder.decode(compressed).map { Float($0) / 32_768 }
            if let count = vozFinalSamples?.count {
                if count + samples.count <= Int(liveDecoder.format.rawValue) * 30 {
                    vozFinalSamples?.append(contentsOf: samples)
                } else {
                    vozFinalSamples = nil
                }
            }
            if case .dropped = vozInput.yield(samples) {
                failLive("Voz fell behind. The text already recognized can still be copied.")
            }
            return
        }
        #endif
        liveBuffer.append(compressed)
        if liveBuffer.count > Self.segmentBytes * 8 {
            failLive("Transcription fell behind. The text already recognized can still be copied.")
        } else {
            processLiveAudio()
        }
    }

    func endLive() {
        #if canImport(Voz)
        comparison?.endLive()
        #endif
        guard let id = liveID else { return }
        liveEnded = true
        status = "Finishing with \(liveEngine)…"
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Finish Charm transcription") { [weak self] in
            guard let self, self.liveID == id else { return }
            self.failLive("iPhone paused transcription. The text already recognized can still be copied.")
        }
        #if canImport(Voz)
        if let vozInput {
            vozInput.finish()
            return
        }
        #endif
        processLiveAudio()
    }

    private func interruptLive() {
        #if canImport(Voz)
        vozInput?.finish()
        vozInput = nil
        vozFinalSamples = nil
        vozSession?.cancel()
        vozSession = nil
        #endif
        liveID = nil
        liveAuthorized = false
        liveEnded = false
        liveBuffer.removeAll()
        recognizedLive = ""
        liveRequest = nil
        liveSegmentBytes = 0
        liveTimeout?.cancel()
        liveTimeout = nil
        finish()
    }

    private func failLive(_ message: String) {
        diagnostics.record(.transcriptionFailed)
        preserveInterruptedLive()
        status = message
    }

    private func preserveInterruptedLive() {
        if liveID != nil, let transcript {
            history.append(transcript, engine: liveEngine, isPartial: true)
        }
        interruptLive()
    }

    private func processLiveAudio() {
        guard let id = liveID, liveAuthorized else { return }
        // A closed segment must finish before the next recognition task starts.
        if task != nil && liveRequest == nil { return }
        if liveBuffer.isEmpty && task == nil {
            guard liveEnded else { return }
            finishLive(recognizedLive)
            return
        }
        if task == nil { startLiveSegment(id: id) }
        guard let request = liveRequest else { return }

        let count = min(Self.segmentBytes - liveSegmentBytes, liveBuffer.count)
        if count > 0 {
            let rate = Double(liveDecoder.format.rawValue)
            let frames = AVAudioFrameCount(count * liveDecoder.format.samplesPerByte)
            guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate,
                                             channels: 1, interleaved: false),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
                  let channel = buffer.int16ChannelData?[0] else {
                failLive("Couldn’t prepare live audio for transcription.")
                return
            }
            buffer.frameLength = frames
            let samples = liveDecoder.decode(liveBuffer.prefix(count))
            samples.withUnsafeBufferPointer {
                channel.update(from: $0.baseAddress!, count: $0.count)
            }
            liveBuffer.removeFirst(count)
            liveSegmentBytes += count
            request.append(buffer)
        }

        if liveSegmentBytes == Self.segmentBytes || liveEnded {
            liveRequest = nil
            request.endAudio()
            let segmentID = activeClip
            let timeout = DispatchWorkItem { [weak self] in
                guard let self, self.liveID == id, self.activeClip == segmentID else { return }
                self.failLive("Live transcription timed out. The text already recognized can still be copied.")
            }
            liveTimeout = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: timeout)
        }
    }

    private func finishLive(_ text: String) {
        history.append(text, engine: liveEngine)
        interruptLive()
        transcript = text.isEmpty ? nil : text
        status = text.isEmpty ? "No speech recognized · \(liveEngine)" : "Voice transcript · \(liveEngine)"
        diagnostics.record(text.isEmpty ? .transcriptionEmpty : .transcriptionComplete)
        if canDeliver, deliverRecording, !text.isEmpty {
            Task { @MainActor in delivery.accept(text) }
        }
    }

    #if canImport(Voz)
    @Published private(set) var vozStatus: String?
    @Published private(set) var vozProgress: Double?
    @Published private(set) var tryingVoz = false
    @Published private(set) var vozEnabled = UserDefaults.standard.bool(forKey: vozPreference)
    @Published private(set) var testArmed = false
    @Published private(set) var preparingTest = false
    @Published private(set) var comparison: CharmVoice?
    private static let vozPreference = "CharmPreferVoz"
    private var testExpiry: DispatchWorkItem?
    private var vozPreparation: Task<Void, Never>?
    private var voz: Voz?
    private var vozFinalSamples: [Float]?
    private var vozInput: AsyncStream<[Float]>.Continuation?
    private var vozSession: Task<Void, Never>?

    @MainActor func restoreEnginePreference() {
        if vozEnabled, voz == nil {
            prepareVoz(select: true)
        }
    }

    @MainActor func useAppleSpeech() {
        vozEnabled = false
        UserDefaults.standard.set(false, forKey: Self.vozPreference)
    }

    @MainActor func prepareVoz(select: Bool) {
        guard !tryingVoz else { return }
        if voz != nil {
            if select { selectVoz() }
            else { armTest() }
            return
        }
        tryingVoz = true
        preparingTest = !select
        vozPreparation = Task {
            defer {
                vozPreparation = nil
                tryingVoz = false
                preparingTest = false
                vozProgress = nil
            }
            do {
                if !Voz.isDownloaded() {
                    vozProgress = 0
                    vozStatus = "Downloading Voz (about 337 MB)…"
                    try await Voz.download { [weak self] progress in
                        Task { @MainActor in
                            guard let self, let current = self.vozProgress else { return }
                            self.vozProgress = max(current, progress.fraction)
                        }
                    }
                }
                vozProgress = nil
                vozStatus = "Preparing Voz on this iPhone…"
                voz = try await Voz()
                vozStatus = "Voz ready · Desert Ant Labs"
                if select { selectVoz() }
                else { armTest() }
            } catch {
                vozStatus = "Voz couldn’t load. Try again or choose Apple Speech."
            }
        }
    }

    @MainActor private func selectVoz() {
        vozEnabled = true
        UserDefaults.standard.set(true, forKey: Self.vozPreference)
    }

    private func armTest() {
        disarmTest()
        testArmed = true
        let expiry = DispatchWorkItem { [weak self] in self?.disarmTest() }
        testExpiry = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: expiry)
    }

    func disarmTest() {
        testExpiry?.cancel()
        testExpiry = nil
        testArmed = false
    }

    private func beginVoz(_ voz: Voz, id: UUID) {
        let rate = Double(liveDecoder.format.rawValue)
        let (audio, input) = AsyncStream<[Float]>.makeStream(bufferingPolicy: .bufferingOldest(256))
        let live = voz.liveTranscriber()
        vozInput = input
        vozFinalSamples = []
        status = "Listening and transcribing with Voz…"
        vozSession = Task { @MainActor [weak self] in
            async let feed: Void = Self.feedVoz(live, audio: audio, rate: rate)
            for await update in live.updates {
                guard let self, self.liveID == id, !Task.isCancelled else { break }
                if update.isFinal {
                    // A whole-clip pass can correct words already committed in the live preview.
                    // Long sessions stay on the SDK's bounded audio window.
                    let text: String
                    if let samples = self.vozFinalSamples, !samples.isEmpty,
                       let result = try? await voz.transcribe(samples: samples, sampleRate: rate),
                       !result.text.isEmpty {
                        text = result.text
                    } else {
                        text = update.text
                    }
                    guard self.liveID == id, !Task.isCancelled else { break }
                    self.finishLive(text)
                    break
                }
                self.recognizedLive = update.text
                self.transcript = update.text.isEmpty ? nil : update.text
            }
            await feed
        }
    }

    private static func feedVoz(_ live: LiveTranscriber, audio: AsyncStream<[Float]>, rate: Double) async {
        for await samples in audio {
            guard !Task.isCancelled else { break }
            await live.append(samples, sampleRate: rate)
        }
        if !Task.isCancelled { await live.finish() }
    }
    #endif

    private func startLiveSegment(id: UUID) {
        guard let recognizer, recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            failLive("On-device speech recognition is unavailable for the iPhone’s current language.")
            return
        }
        let segmentID = UUID()
        activeClip = segmentID
        liveSegmentBytes = 0
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        liveRequest = request
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.liveID == id, self.activeClip == segmentID else { return }
                let current = result?.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let preview = [self.recognizedLive, current].filter { !$0.isEmpty }.joined(separator: " ")
                if result != nil { self.transcript = preview.isEmpty ? nil : preview }
                let speechError = error as NSError?
                let noSpeech = speechError?.domain == "kAFAssistantErrorDomain" && speechError?.code == 1110
                if result?.isFinal == true || noSpeech {
                    if !noSpeech { self.recognizedLive = preview }
                    self.activeClip = nil
                    self.task = nil
                    self.liveRequest = nil
                    self.liveTimeout?.cancel()
                    self.liveTimeout = nil
                    self.processLiveAudio()
                } else if error != nil {
                    self.failLive("Live transcription stopped. The text already recognized can still be copied.")
                }
            }
        }
    }

    var busy: Bool { liveID != nil || activeClip != nil }
    private var offlineID: UUID?
    private var offlineCompletion: ((Bool) -> Void)?

    func transcribe(_ audio: Data, offlineID: UUID? = nil, recovered: Bool = false, completion: ((Bool) -> Void)? = nil) {
        cancel()
        deliverRecording = !recovered
        #if canImport(Voz)
        if offlineID == nil && (testArmed || preparingTest) {
            disarmTest()
            status = "Comparison needs streaming firmware. This recording wasn’t sent."
            return
        }
        #endif
        let id = UUID()
        self.offlineID = offlineID
        offlineCompletion = completion
        activeClip = id
        status = "Preparing transcription…"
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Transcribe charm recording") { [weak self] in
            guard let self, self.activeClip == id else { return }
            self.fail("iPhone paused transcription. Open Charm Link and record again.")
        }
        #if canImport(Voz)
        if vozEnabled {
            status = "Transcribing with Voz…"
            vozSession = Task { @MainActor [weak self] in
                guard !Task.isCancelled else { return }
                self?.prepareVoz(select: true)
                await self?.vozPreparation?.value
                guard let self, self.activeClip == id, !Task.isCancelled else { return }
                guard let voz = self.voz else {
                    self.fail("Voz couldn’t load. Try again or switch to Apple Speech in Settings.")
                    return
                }
                do {
                    let url = try self.prepareAudioFile(audio, id: id)
                    let result = try await voz.transcribe(url)
                    guard self.activeClip == id, !Task.isCancelled else { return }
                    self.completeClip(result.text, engine: "Voz")
                } catch {
                    guard self.activeClip == id else { return }
                    self.fail("Voz couldn’t transcribe the clip.")
                }
            }
            return
        }
        #endif
        SFSpeechRecognizer.requestAuthorization { [weak self] authorization in
            DispatchQueue.main.async {
                guard let self, self.activeClip == id else { return }
                guard authorization == .authorized else {
                    self.fail("Allow Speech Recognition in Settings to transcribe clips.")
                    return
                }
                self.recognize(audio, id: id)
            }
        }
    }

    private func recognize(_ audio: Data, id: UUID) {
        guard let recognizer, recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            fail("On-device speech recognition is unavailable for the iPhone’s current language.")
            return
        }
        let url: URL
        do {
            url = try prepareAudioFile(audio, id: id)
        } catch {
            fail("Couldn’t prepare audio for transcription.")
            return
        }
        status = "Transcribing with Apple Speech…"
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.activeClip == id else { return }
                if let result, result.isFinal {
                    self.completeClip(result.bestTranscription.formattedString, engine: "Apple Speech")
                } else if error != nil {
                    self.fail("Couldn’t transcribe the clip on this iPhone.")
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self, self.activeClip == id else { return }
            self.fail("On-device transcription timed out.")
        }
    }

    private func prepareAudioFile(_ audio: Data, id: UUID) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("charm-" + id.uuidString + ".wav")
        try waveFile(audio).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        audioFile = url
        return url
    }

    private func completeClip(_ text: String, engine: String) {
        let saved = history.append(text, engine: engine, offlineID: offlineID)
        let recognized = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        transcript = recognized ? text : nil
        status = recognized ? "Voice transcript · \(engine)" : "No speech recognized · \(engine)"
        diagnostics.record(recognized ? .transcriptionComplete : .transcriptionEmpty)
        if recognized, saved, canDeliver, deliverRecording { Task { @MainActor in delivery.accept(text) } }
        finish(saved: saved)
    }

    private func fail(_ message: String) {
        diagnostics.record(.transcriptionFailed)
        status = message
        finish()
    }

    private func finish(saved: Bool = false) {
        let callback = offlineCompletion
        offlineCompletion = nil
        offlineID = nil
        defer { callback?(saved) }
        #if canImport(Voz)
        vozSession?.cancel()
        vozSession = nil
        #endif
        activeClip = nil
        task?.cancel()
        task = nil
        if let audioFile { try? FileManager.default.removeItem(at: audioFile) }
        audioFile = nil
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }

    private func waveFile(_ pcm: Data) -> Data {
        let sampleRate: UInt32 = offlineID == nil ? Self.sampleRate : 16_000
        var wav = Data("RIFF".utf8)
        wav.appendLittleEndian(UInt32(36 + pcm.count))
        wav.append(contentsOf: "WAVEfmt ".utf8)
        wav.appendLittleEndian(UInt32(16))
        wav.appendLittleEndian(UInt16(1)) // PCM
        wav.appendLittleEndian(UInt16(1)) // Mono
        wav.appendLittleEndian(sampleRate)
        wav.appendLittleEndian(sampleRate * 2)
        wav.appendLittleEndian(UInt16(2)) // Bytes per sample
        wav.appendLittleEndian(UInt16(16))
        wav.append(contentsOf: "data".utf8)
        wav.appendLittleEndian(UInt32(pcm.count))
        wav.append(pcm)
        return wav
    }
}

struct VoiceResultView: View {
    @ObservedObject var voice: CharmVoice
    let instruction: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(voice.status ?? instruction)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            if let transcript = voice.transcript, !transcript.isEmpty {
                Text(transcript).textSelection(.enabled)
                HStack {
                    Button {
                        UIPasteboard.general.setItems(
                            [[UTType.utf8PlainText.identifier: transcript]],
                            options: [.localOnly: true]
                        )
                        copied = true
                    } label: {
                        Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "document.on.document")
                    }
                    .accessibilityLabel(copied ? "Transcript copied" : "Copy transcript")

                    ShareLink(item: transcript) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityLabel("Share transcript")
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: voice.transcript) { copied = false }
    }
}

struct CharmTranscriptView: View {
    @ObservedObject var voice: CharmVoice
    let instruction: String

    var body: some View {
        #if canImport(Voz)
        if voice.preparingTest {
            Text("Preparing Voz for the test. Check download progress in Settings.")
                .font(.subheadline)
        }
        if voice.testArmed {
            Text("Test ready. Record within two minutes. Automatic delivery is off for this recording.")
                .font(.subheadline)
            Button("Cancel test", action: voice.disarmTest)
        }
        if let comparison = voice.comparison {
            Text("Test recording · Delivery off")
                .font(.subheadline)
            VStack(alignment: .leading, spacing: 6) {
                Text("Apple Speech").font(.headline)
                VoiceResultView(voice: voice, instruction: instruction)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Voz").font(.headline)
                VoiceResultView(voice: comparison, instruction: instruction)
            }
        } else {
            normalTranscript
        }
        #else
        normalTranscript
        #endif
    }

    private var normalTranscript: some View {
        Group {
            VoiceResultView(voice: voice, instruction: instruction)
            CharmDeliveryStatus(delivery: voice.delivery)
        }
    }
}
