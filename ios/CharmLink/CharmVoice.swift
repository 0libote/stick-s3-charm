import AVFoundation
import Speech
import SwiftUI
import UIKit
import UniformTypeIdentifiers

final class VoiceTransfer {
    let generation: UInt32
    var length: Int
    let live: Bool
    var complete: Bool
    var offset = 0
    var pendingBytes = 0
    var audio = Data()
    var displayedPercentage = 0

    init(generation: UInt32, length: Int, live: Bool, complete: Bool) {
        self.generation = generation
        self.length = length
        self.live = live
        self.complete = complete
        if !live { audio.reserveCapacity(length) }
    }
}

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
    private let diagnostics: CharmDiagnostics
    @MainActor lazy var delivery = CharmDelivery(diagnostics: diagnostics)

    init(diagnostics: CharmDiagnostics) {
        self.diagnostics = diagnostics
    }

    private static let liveSampleRate: UInt32 = 8_000
    private static let liveFormat = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                                  sampleRate: Double(liveSampleRate),
                                                  channels: 1, interleaved: false)
    private static let segmentBytes = Int(liveSampleRate) * 4
    private var liveID: UUID?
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
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    func cancel() {
        interruptLive()
        transcript = nil
    }

    func beginLive() {
        cancel()
        let id = UUID()
        liveID = id
        status = "Listening and transcribing on iPhone…"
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
        guard liveID != nil else { return }
        liveBuffer.append(compressed)
        if liveBuffer.count > Self.segmentBytes * 8 {
            failLive("Transcription fell behind. The text already recognized can still be copied.")
        } else {
            processLiveAudio()
        }
    }

    func endLive() {
        guard let id = liveID else { return }
        liveEnded = true
        status = "Finishing transcription…"
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Finish Charm transcription") { [weak self] in
            guard let self, self.liveID == id else { return }
            self.failLive("iPhone paused transcription. The text already recognized can still be copied.")
        }
        processLiveAudio()
    }

    func interruptLive() {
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
        transcript = recognizedLive.isEmpty ? nil : recognizedLive
        interruptLive()
        status = message
    }

    private func processLiveAudio() {
        guard let id = liveID, liveAuthorized else { return }
        // A closed segment must finish before the next recognition task starts.
        if task != nil && liveRequest == nil { return }
        if liveBuffer.isEmpty && task == nil {
            guard liveEnded else { return }
            let text = recognizedLive
            interruptLive()
            transcript = text.isEmpty ? nil : text
            status = text.isEmpty ? "No speech recognized." : "Voice transcript"
            diagnostics.record(text.isEmpty ? .transcriptionEmpty : .transcriptionComplete)
            if !text.isEmpty { Task { @MainActor in delivery.accept(text) } }
            return
        }
        if task == nil { startLiveSegment(id: id) }
        guard let request = liveRequest else { return }

        let count = min(Self.segmentBytes - liveSegmentBytes, liveBuffer.count)
        if count > 0 {
            guard let format = Self.liveFormat,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
                  let samples = buffer.int16ChannelData?[0] else {
                failLive("Couldn’t prepare live audio for transcription.")
                return
            }
            buffer.frameLength = AVAudioFrameCount(count)
            for (index, byte) in liveBuffer.prefix(count).enumerated() {
                let code = Int(~byte)
                let magnitude = (((code & 15) << 3) + 132) << ((code >> 4) & 7)
                samples[index] = Int16(code & 128 == 0 ? magnitude - 132 : 132 - magnitude)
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

    func transcribe(_ audio: Data) {
        cancel()
        let id = UUID()
        activeClip = id
        status = "Preparing transcription…"
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Transcribe charm recording") { [weak self] in
            guard let self, self.activeClip == id else { return }
            self.fail("iPhone paused transcription. Open Charm Link and record again.")
        }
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
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("charm-" + id.uuidString + ".wav")
        do {
            try waveFile(audio).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            fail("Couldn’t prepare audio for transcription.")
            return
        }
        audioFile = url
        status = "Transcribing on iPhone…"
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.activeClip == id else { return }
                if let result, result.isFinal {
                    self.transcript = result.bestTranscription.formattedString
                    self.status = self.transcript?.isEmpty == false ? "Voice transcript" : "No speech recognized."
                    if let text = self.transcript, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.diagnostics.record(.transcriptionComplete)
                        self.delivery.accept(text)
                    } else {
                        self.diagnostics.record(.transcriptionEmpty)
                    }
                    self.finish()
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

    private func fail(_ message: String) {
        diagnostics.record(.transcriptionFailed)
        status = message
        finish()
    }

    private func finish() {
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
        let sampleRate = Self.sampleRate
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
