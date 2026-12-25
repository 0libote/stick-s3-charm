import SwiftUI

struct CharmHistoryEntry: Codable, Identifiable {
    let id: UUID
    let date: Date
    let text: String
    let engine: String
    let isPartial: Bool
    // Entries saved before favourites were introduced omit this field.
    var isFavorite: Bool? = nil
    var tags: [String]? = nil

    var title: String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let first = trimmed.split(whereSeparator: { ".!?\n".contains($0) }).first ?? trimmed[...]
        let words = first.split(whereSeparator: \.isWhitespace)
        let summary = words.prefix(8).joined(separator: " ")
        return String(summary.prefix(56)) + (words.count > 8 || summary.count > 56 ? "…" : "")
    }

    var labels: [String] {
        if let tags { return tags }
        let words = Set(text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
        return [("Reminder", ["remind", "remember", "tomorrow"]), ("Idea", ["idea", "ideas"]),
                ("Shopping", ["buy", "shopping", "groceries"]), ("Work", ["meeting", "project", "deadline"])]
            .compactMap { words.isDisjoint(with: $0.1) ? nil : $0.0 }
    }
}

final class CharmHistory: ObservableObject {
    @Published private(set) var entries: [CharmHistoryEntry] = []
    @Published private(set) var readFailed = false
    @Published private(set) var saveFailed = false

    @Published var editError: String?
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

    @discardableResult
    func append(_ text: String, engine: String, isPartial: Bool = false, offlineID: UUID? = nil, recovered: Bool = false) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if let offlineID, let index = entries.firstIndex(where: { $0.id == offlineID }) {
            let prior = entries[index]
            guard recovered, prior.isPartial, !isPartial else { return false }
            let replacement = CharmHistoryEntry(id: offlineID, date: prior.date, text: text, engine: engine,
                                                isPartial: false, isFavorite: prior.isFavorite, tags: prior.tags)
            do { try save(replacement) } catch { return false }
            entries[index] = replacement
            return true
        }
        let entry = CharmHistoryEntry(id: offlineID ?? UUID(), date: .now, text: text, engine: engine, isPartial: isPartial)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try save(entry)
        } catch {
            if offlineID != nil && !isPartial { return false }
            saveFailed = true
        }
        entries.insert(entry, at: 0)
        return true
    }

    enum Filter: String, CaseIterable {
        case all = "All transcripts"
        case favorites = "Favourites"
        case partial = "Partial"
    }

    func matching(_ query: String, filter: Filter) -> [CharmHistoryEntry] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if filter == .all && term.isEmpty { return entries }
        return entries.filter { entry in
            if filter == .favorites && entry.isFavorite != true { return false }
            if filter == .partial && !entry.isPartial { return false }
            return term.isEmpty || entry.text.localizedStandardContains(term) || entry.engine.localizedStandardContains(term)
                || entry.labels.contains { $0.localizedStandardContains(term) }
        }
    }

    private func file(for id: UUID) -> URL {
        directory.appending(path: id.uuidString + ".json")
    }

    private func save(_ entry: CharmHistoryEntry) throws {
        try JSONEncoder().encode(entry).write(to: file(for: entry.id),
                                              options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func setTags(_ tags: String, for id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        var entry = entries[index]
        var seen = Set<String>()
        entry.tags = tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        do {
            try save(entry)
            entries[index] = entry
        } catch { editError = "Couldn’t save tags." }
    }

    func toggleFavorite(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        var entry = entries[index]
        entry.isFavorite = entry.isFavorite != true
        do {
            try save(entry)
            entries[index] = entry
        } catch {
            editError = "Couldn’t save the change to favourites."
        }
    }

    func delete(_ id: UUID) {
        guard entries.contains(where: { $0.id == id }) else { return }
        do {
            try FileManager.default.removeItem(at: file(for: id))
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // An entry can exist only in memory after a failed save.
        } catch {
            editError = "Couldn’t delete the transcript."
            return
        }
        entries.removeAll { $0.id == id }
        if entries.isEmpty { saveFailed = false }
    }

    func clear() {
        do {
            try FileManager.default.removeItem(at: directory)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // Nothing persisted yet.
        } catch {
            editError = "Couldn’t clear all transcripts. Reopen the app to check history."
            return
        }
        entries.removeAll()
        readFailed = false
        saveFailed = false
    }
}

#if os(iOS)
import EventKit

private struct TranscriptActions: View {
    @ObservedObject var history: CharmHistory
    let entry: CharmHistoryEntry
    @State private var tags = ""
    @State private var reminderStatus: String?
    @State private var saving = false

    var body: some View {
        Text(entry.title).font(.title2.bold())
        HStack {
            TextField("Comma-separated tags", text: $tags)
                .textFieldStyle(.roundedBorder)
            Button("Save") { history.setTags(tags, for: entry.id) }
                .disabled(tags == entry.labels.joined(separator: ", "))
        }
        .onAppear { tags = entry.labels.joined(separator: ", ") }
        HStack {
            ShareLink(item: entry.text, subject: Text(entry.title)) {
                Label("Share to Notes", systemImage: "note.text")
            }
            Spacer()
            Button("Add reminder", systemImage: "checklist") {
                saving = true
                Task { await addReminder() }
            }.disabled(saving || reminderStatus == "Reminder saved.")
        }.buttonStyle(.bordered)
        if let reminderStatus { Text(reminderStatus).font(.footnote) }
    }

    @MainActor private func addReminder() async {
        defer { saving = false }
        let store = EKEventStore()
        do {
            guard try await store.requestFullAccessToReminders(),
                  let calendar = store.defaultCalendarForNewReminders() else {
                reminderStatus = "Allow Reminders access and choose a default list in Settings."
                return
            }
            let reminder = EKReminder(eventStore: store)
            reminder.calendar = calendar
            reminder.title = entry.title
            reminder.notes = entry.text
            try store.save(reminder, commit: true)
            reminderStatus = "Reminder saved."
        } catch { reminderStatus = "Couldn’t add the reminder. Try again." }
    }
}

struct CharmHistoryView: View {
    @ObservedObject var history: CharmHistory

    @State private var query = ""
    @State private var filter = CharmHistory.Filter.all
    @State private var confirmingClear = false

    var body: some View {
        let results = history.matching(query, filter: filter)
        NavigationStack {
            List {
                if history.readFailed {
                    Text("Some saved transcripts couldn’t be loaded.")
                }
                if history.saveFailed {
                    Text("Some new transcripts couldn’t be saved and are only available until the app closes.")
                }
                ForEach(results) { entry in
                    NavigationLink {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                metadata(for: entry)
                                TranscriptActions(history: history, entry: entry)
                                Divider()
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
                            Text(entry.title).font(.headline).lineLimit(2)
                            if entry.title != entry.text {
                                Text(entry.text).lineLimit(2).foregroundStyle(.secondary)
                            }
                            if !entry.labels.isEmpty {
                                Text(entry.labels.joined(separator: " · ")).font(.subheadline).foregroundStyle(.tint)
                            }
                            metadata(for: entry)
                        }
                    }
                    .swipeActions(edge: .leading) {
                        Button {
                            history.toggleFavorite(entry.id)
                        } label: {
                            if entry.isFavorite == true {
                                Label("Unfavourite", systemImage: "star.slash")
                            } else {
                                Label("Favourite", systemImage: "star")
                            }
                        }
                        .tint(.orange)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            history.delete(entry.id)
                        } label: {
                            Label("Delete", systemImage: "trash")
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
                } else if results.isEmpty, !history.readFailed, !history.saveFailed {
                    ContentUnavailableView("No matching transcripts", systemImage: "magnifyingglass",
                                           description: Text("Try another search or change the filter."))
                }
            }
            .navigationTitle(filter == .all ? "History" : filter.rawValue)
            .searchable(text: $query, prompt: "Search text, tags or engines")
            .toolbar {
                Menu {
                    Picker("Show", selection: $filter) {
                        ForEach(CharmHistory.Filter.allCases, id: \.self) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                    Divider()
                    Button("Clear all history", systemImage: "trash", role: .destructive) {
                        confirmingClear = true
                    }
                    .disabled(history.entries.isEmpty && !history.readFailed)
                } label: {
                    Label("History options", systemImage: "ellipsis.circle")
                }
            }
            .confirmationDialog("Clear all history?", isPresented: $confirmingClear, titleVisibility: .visible) {
                Button("Delete all transcripts", role: .destructive) {
                    history.clear()
                    query = ""
                    filter = .all
                }
            } message: {
                Text("This deletes all history on this iPhone, including favourites and hidden results. The current preview and queued or sent messages are unaffected.")
            }
            .alert("History", isPresented: Binding(get: { history.editError != nil }, set: {
                if !$0 { history.editError = nil }
            })) {
                Button("OK") { history.editError = nil }
            } message: {
                Text(history.editError ?? "")
            }
        }
    }

    private func metadata(for entry: CharmHistoryEntry) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                if entry.isFavorite == true {
                    Image(systemName: "star.fill").foregroundStyle(.orange).accessibilityLabel("Favourite")
                }
                Text(entry.date.formatted(date: .abbreviated, time: .shortened))
            }
            Text(entry.isPartial ? "\(entry.engine) · Partial" : entry.engine)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}
#endif
