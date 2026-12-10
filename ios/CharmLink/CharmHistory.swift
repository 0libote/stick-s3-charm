import SwiftUI

struct CharmHistoryEntry: Codable, Identifiable {
    let id: UUID
    let date: Date
    let text: String
    let engine: String
    let isPartial: Bool
}

final class CharmHistory: ObservableObject {
    @Published private(set) var entries: [CharmHistoryEntry] = []
    @Published private(set) var readFailed = false
    @Published private(set) var saveFailed = false

    private let directory: URL

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "Transcripts", directoryHint: .isDirectory)) {
        self.directory = directory
        do {
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            let decoder = JSONDecoder()
            var loaded: [CharmHistoryEntry] = []
            for file in files where file.pathExtension == "json" {
                do {
                    loaded.append(try decoder.decode(CharmHistoryEntry.self, from: Data(contentsOf: file)))
                } catch {
                    readFailed = true
                }
            }
            entries = loaded.sorted { $0.date > $1.date }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // The directory is created when the first transcript is saved.
        } catch {
            readFailed = true
        }
    }

    func append(_ text: String, engine: String, isPartial: Bool = false) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let entry = CharmHistoryEntry(id: UUID(), date: .now, text: text, engine: engine, isPartial: isPartial)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appending(path: entry.id.uuidString + ".json")
            try JSONEncoder().encode(entry).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            saveFailed = true
        }
        entries.insert(entry, at: 0)
    }
}

struct CharmHistoryView: View {
    @ObservedObject var history: CharmHistory

    var body: some View {
        NavigationStack {
            List {
                if history.readFailed {
                    Text("Some saved transcripts couldn’t be loaded.")
                }
                if history.saveFailed {
                    Text("Some new transcripts couldn’t be saved and are only available until the app closes.")
                }
                ForEach(history.entries) { entry in
                    NavigationLink {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                metadata(for: entry)
                                Text(entry.text)
                                    .textSelection(.enabled)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                        }
                        .navigationTitle("Transcript")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ShareLink(item: entry.text)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.text).lineLimit(2)
                            metadata(for: entry)
                        }
                    }
                }
            }
            .overlay {
                if history.entries.isEmpty, !history.readFailed, !history.saveFailed {
                    ContentUnavailableView(
                        "No transcripts yet",
                        systemImage: "clock",
                        description: Text("Transcripts from new recordings will appear here.")
                    )
                }
            }
            .navigationTitle("History")
        }
    }

    private func metadata(for entry: CharmHistoryEntry) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.date.formatted(date: .abbreviated, time: .shortened))
            Text(entry.isPartial ? "\(entry.engine) · Partial" : entry.engine)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}
