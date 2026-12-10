import SwiftUI
import UniformTypeIdentifiers

extension CharmAvatar.Tint {
    var displayColor: Color {
        switch self {
        case .ice: Color(red: 0.64, green: 0.86, blue: 1)
        case .mint: Color(red: 0.48, green: 1, blue: 0.71)
        case .amber: Color(red: 1, green: 0.68, blue: 0.45)
        case .lavender: Color(red: 0.82, green: 0.74, blue: 1)
        }
    }
}

struct AvatarArt: View {
    let avatar: CharmAvatar?
    var blinking = false

    var body: some View {
        if let avatar {
            Canvas { context, size in
                let width = size.width / 12
                let height = size.height / 12
                for (index, pixel) in avatar.pixels.joined().utf8.enumerated() where pixel == 35 {
                    let rect = CGRect(x: CGFloat(index % 12) * width, y: CGFloat(index / 12) * height,
                                      width: width, height: height)
                    context.fill(Path(rect), with: .color(avatar.color.displayColor))
                }
            }
            .aspectRatio(1, contentMode: .fit)
        } else {
            Circle().fill(CharmAvatar.Tint.ice.displayColor)
                .overlay {
                    GeometryReader { proxy in
                        let unit = proxy.size.width / 16
                        VStack(spacing: unit) {
                            HStack(spacing: unit * 3) {
                                Capsule().frame(width: unit, height: unit * (blinking ? 0.3 : 1.6))
                                Capsule().frame(width: unit, height: unit * (blinking ? 0.3 : 1.6))
                            }
                            .frame(height: unit * 1.6)
                            Image(systemName: "chevron.down").font(.system(size: unit * 1.2, weight: .bold))
                        }
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
        }
    }
}

private struct AvatarDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let data: Data

    init(_ avatar: CharmAvatar) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        data = try encoder.encode(avatar)
    }

    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = bytes
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct CharmAvatarView: View {
    @ObservedObject var charm: CharmConnection
    @State private var editing = false
    @State private var importing = false
    @State private var exporting = false
    @State private var document: AvatarDocument?
    @State private var error: String?
    @State private var seed: CharmAvatar?
    @State private var confirmingDelete = false
    @State private var animationStart: Date?

    private let columns = [GridItem(.adaptive(minimum: 82), spacing: 12)]

    var body: some View {
        List {
            Section("Preview") {
                TimelineView(.animation(minimumInterval: 0.066, paused: animationStart == nil)) { context in
                    let elapsed = animationStart.map { max(0, context.date.timeIntervalSince($0)) } ?? 0
                    let blinking = animationStart != nil && elapsed.truncatingRemainder(dividingBy: 3.2) >= 3.07
                    AvatarArt(avatar: charm.selectedAvatar, blinking: blinking)
                        .frame(width: 84, height: 84)
                        .offset(y: sin(elapsed / 0.4) * 4)
                        .frame(maxWidth: .infinity, minHeight: 112)
                        .background(.black, in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityHidden(true)
                }
                Button {
                    animationStart = animationStart == nil ? .now : nil
                } label: {
                    Label(animationStart == nil ? "Play animation" : "Stop animation",
                          systemImage: animationStart == nil ? "play.fill" : "stop.fill")
                }
            }
            Section("Choose an avatar") {
                LazyVGrid(columns: columns, spacing: 12) {
                    option(nil)
                    ForEach(Array(charm.avatarLibrary.enumerated()), id: \.offset) { _, avatar in
                        option(avatar)
                    }
                }
                if let status = charm.avatarStatus {
                    Text(status).font(.subheadline).foregroundStyle(.secondary)
                } else if charm.connected && charm.deviceInfo?.avatarChecksum == nil {
                    Text("Update the Stick firmware to use avatars on the device.")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else if !charm.connected {
                    Text("Your choice syncs when the Stick reconnects.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if charm.avatarNeedsRetry {
                    Button("Retry syncing", action: charm.retryAvatar)
                }
            }
            Section("Custom avatars") {
                Button("Draw an avatar", systemImage: "pencil") {
                    seed = nil
                    editing = true
                }
                Button("Import avatar JSON", systemImage: "square.and.arrow.down") { importing = true }
                if let avatar = charm.selectedAvatar {
                    Button("Use as a template", systemImage: "square.on.square") {
                        seed = avatar
                        editing = true
                    }
                    Button("Export selected avatar", systemImage: "square.and.arrow.up") {
                        do {
                            document = try AvatarDocument(avatar)
                            exporting = true
                        } catch {
                            self.error = "Couldn’t prepare the avatar file."
                        }
                    }
                    if charm.customAvatars.contains(avatar) {
                        Button("Delete selected avatar", role: .destructive) { confirmingDelete = true }
                    }
                }
                if let error { Text(error).font(.subheadline).foregroundStyle(.orange) }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Avatars")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { animationStart = nil }
        .sheet(isPresented: $editing) {
            AvatarEditor(seed: seed) { charm.addAvatar($0) }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let data = try file.read(upToCount: 4097) ?? Data()
                charm.addAvatar(try CharmAvatar.read(data))
                error = nil
            } catch {
                self.error = "Couldn’t import this file. Choose a Charm avatar JSON with a 12×12 pixel grid."
            }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .json,
                      defaultFilename: "charm-avatar") { result in
            if case .failure = result { error = "Couldn’t export the avatar file." }
        }
        .confirmationDialog("Delete this avatar?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete avatar", role: .destructive) { charm.deleteSelectedAvatar() }
        }
    }

    private func option(_ avatar: CharmAvatar?) -> some View {
        let selected = charm.selectedAvatar == avatar
        return Button { charm.selectAvatar(avatar) } label: {
            VStack(spacing: 8) {
                AvatarArt(avatar: avatar)
                    .frame(width: 44, height: 44)
                    .frame(width: 56, height: 56)
                    .background(.black, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)
                Text(avatar?.name ?? "Classic")
                    .font(.caption.weight(.medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 90)
            .padding(6)
            .background(selected ? Color.accentColor.opacity(0.14) : .clear,
                        in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct AvatarEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var color: CharmAvatar.Tint
    @State private var pixels: [Bool]
    let save: (CharmAvatar) -> Void

    init(seed: CharmAvatar?, save: @escaping (CharmAvatar) -> Void) {
        _name = State(initialValue: seed.map { String(($0.name + " Copy").prefix(40)) } ?? "")
        _color = State(initialValue: seed?.color ?? .ice)
        _pixels = State(initialValue: seed.map { $0.pixels.joined().utf8.map { $0 == 35 } } ??
                        Array(repeating: false, count: 144))
        self.save = save
    }

    private var avatar: CharmAvatar {
        let rows = stride(from: 0, to: 144, by: 12).map { start in
            pixels[start..<(start + 12)].map { $0 ? "#" : "." }.joined()
        }
        return CharmAvatar(name: name.trimmingCharacters(in: .whitespacesAndNewlines), color: color, pixels: rows)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Avatar name", text: $name).textFieldStyle(.roundedBorder)
                    Picker("Color", selection: $color) {
                        ForEach(CharmAvatar.Tint.allCases) { Text($0.rawValue.capitalized).tag($0) }
                    }
                    VStack(spacing: 2) {
                        ForEach(0..<12) { row in
                            HStack(spacing: 2) {
                                ForEach(0..<12) { column in
                                    let index = row * 12 + column
                                    Button { pixels[index].toggle() } label: {
                                        Rectangle()
                                            .fill(pixels[index] ? color.displayColor : Color.black)
                                            .aspectRatio(1, contentMode: .fit)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Row \(row + 1), column \(column + 1)")
                                    .accessibilityValue(pixels[index] ? "Filled" : "Empty")
                                }
                            }
                        }
                    }
                    Button("Clear grid", role: .destructive) { pixels = Array(repeating: false, count: 144) }
                    Text("Tap squares to fill or erase them. Names can have up to 40 characters.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Draw an avatar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save(avatar)
                        dismiss()
                    }
                    .disabled(!avatar.isValid)
                }
            }
        }
    }
}
