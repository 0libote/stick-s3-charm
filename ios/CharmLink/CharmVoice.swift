import Speech
import SwiftUI
import UIKit

final class VoiceTransfer {
    let generation: UInt32
    let length: Int
    var audio = Data()
    var displayedPercentage = 0

    init(generation: UInt32, length: Int) {
        self.generation = generation
        self.length = length
        audio.reserveCapacity(length)
    }
}

extension Data {
    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var littleEndian = value.littleEndian
        Swift.withUnsafeBytes(of: &littleEndian) { append(contentsOf: $0) }
    }
}

final class CharmVoice: ObservableObject {
    @Published var status: String?
    @Published private(set) var transcript: String?

    private let recognizer = SFSpeechRecognizer()
    private var task: SFSpeechRecognitionTask?
    private var activeClip: UUID?
    private var audioFile: URL?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    func cancel() {
        finish()
        transcript = nil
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
        let sampleRate: UInt32 = 18_000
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

    var body: some View {
        if let status = voice.status {
            VStack(alignment: .leading, spacing: 8) {
                Text(status).font(.subheadline).foregroundStyle(.secondary)
                if let transcript = voice.transcript, !transcript.isEmpty {
                    Text(transcript).textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
