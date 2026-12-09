import SwiftUI

/**
 * Changes the album's details in every one of its songs at once: album,
 * album artist, year, genre and cover. Only the fields that were changed
 * are written; each song keeps its own title, artist and number.
 */
@MainActor
@Observable
final class AlbumEditorModel {
    enum Stage: Equatable {
        case ready
        case saving(String, Double)
        case done
        case failed(String)
    }

    enum Outcome: Equatable {
        case saved
        case failed(String)
    }

    let album: Album
    let songs: [Song]
    var stage: Stage = .ready
    private(set) var initial: TagValues
    var edited: TagValues
    private(set) var coverLoading = false
    private(set) var outcomes: [String: Outcome] = [:]
    private(set) var problem: String?

    init(edit: AlbumEdit) {
        album = edit.album
        songs = edit.songs
        var values = TagValues()
        let first = edit.songs.first
        values[.album] = edit.album.name
        values[.albumArtist] = edit.album.artist ?? first?.artist ?? ""
        values[.year] = (edit.album.year ?? first?.year).map { String($0) } ?? ""
        values[.genre] = edit.album.genre ?? first?.genre ?? ""
        initial = values
        edited = values
    }

    var isLocal: Bool { songs.first.map(LocalLibrary.isLocal) ?? false }
    var changes: TagChanges { TagChanges.between(initial, edited) }
    var isBusy: Bool {
        if case .saving = stage { return true }
        return false
    }
    var failures: Int { outcomes.values.filter { if case .failed = $0 { return true } else { return false } }.count }

    /** The cover as the server shows it, so the form starts with what is there. */
    func load() async {
        let graph = AppGraph.shared
        if !isLocal, graph.editing.connection?.isComplete != true {
            problem = "Set up how Kultr reaches your server's music files to save there."
        }
        guard let url = graph.auth.client?.coverArtUrl(album.coverArt ?? songs.first?.coverArt) else { return }
        coverLoading = true
        defer { coverLoading = false }
        guard let result = try? await graph.auth.session.data(from: url) else { return }
        let status = (result.1 as? HTTPURLResponse)?.statusCode ?? 200
        guard status < 300, UIImage(data: result.0) != nil else { return }
        let art = CoverArt(data: result.0)
        if edited.cover == initial.cover { edited.cover = art }
        initial.cover = art
    }

    func recheck() {
        if isLocal || AppGraph.shared.editing.connection?.isComplete == true { problem = nil }
    }

    /** Writes the changes into every song, one after another, then rescans once. */
    func save() async -> Bool {
        let editing = AppGraph.shared.editing
        let changes = self.changes
        guard !changes.isEmpty else { return false }
        var files: RemoteFiles?
        if !isLocal {
            guard editing.connection?.isComplete == true else {
                editing.setupOpen = true
                return false
            }
            stage = .saving("Connecting to your server's files…", 0)
            do {
                files = try await editing.openFiles().0
            } catch {
                stage = .failed(error.localizedDescription)
                return false
            }
        }
        // Trying again only redoes the songs that didn't make it.
        let todo = songs.filter { outcomes[$0.id] != .saved }
        outcomes = outcomes.filter { $0.value == .saved }
        var saved: [Song] = []
        let count = Double(todo.count)
        for (index, song) in todo.enumerated() {
            let base = Double(index) / count
            stage = .saving("Song \(index + 1) of \(todo.count): \(song.title)", base)
            var original: URL?
            var output: URL?
            do {
                var path: String?
                if let files { path = try await editing.locate(song, on: files) }
                let file = try await editing.fetchOriginal(song) { [weak self] fraction in
                    Task { @MainActor in
                        if case .saving(let text, _) = self?.stage { self?.stage = .saving(text, base + fraction * 0.7 / count) }
                    }
                }
                original = file
                let target = FileManager.default.temporaryDirectory.appendingPathComponent("kultr-edited-\(UUID().uuidString).\(file.pathExtension)")
                output = target
                try await AudioEditing.render(input: file, output: target, kept: nil, changes: changes)
                _ = try await Task.detached { try AudioEditing.open(target) }.value
                try await editing.save(song, original: file, edited: target, files: files, path: path, announce: false) { _ in }
                saved.append(song)
                outcomes[song.id] = .saved
            } catch {
                outcomes[song.id] = .failed(error.localizedDescription)
            }
            for file in [original, output].compactMap({ $0 }) { try? FileManager.default.removeItem(at: file) }
        }
        if let files { await files.close() }
        if !saved.isEmpty { editing.afterSave(saved, local: isLocal) }
        if failures == 0 {
            Haptics.success()
            let total = outcomes.count
            AppGraph.shared.messages.success(isLocal ? "Saved \(total) songs." : "Saved \(total) songs. Navidrome is picking up the changes.")
            return true
        }
        stage = .done
        return false
    }
}

struct AlbumEditorScreen: View {
    @Environment(\.kultr) private var theme
    let onClose: () -> Void
    @State private var model: AlbumEditorModel
    @State private var confirmDiscard = false

    init(edit: AlbumEdit, onClose: @escaping () -> Void) {
        self.onClose = onClose
        _model = State(initialValue: AlbumEditorModel(edit: edit))
    }

    var body: some View {
        @Bindable var model = model
        let c = theme.colors
        let editing = AppGraph.shared.editing
        NavigationStack {
            Form {
                if let problem = model.problem {
                    Section {
                        Button { editing.setupOpen = true } label: {
                            Label(problem, systemImage: "exclamationmark.icloud.fill")
                                .font(.footnote)
                                .foregroundStyle(c.ink)
                        }
                    }
                }
                Section {
                    CoverEditor(cover: $model.edited.cover, placeholder: model.coverLoading ? "Loading the cover…" : "No cover")
                } footer: {
                    Text("A new cover goes into every song's file. A cover.jpg in the album's folder isn't changed.")
                }
                Section {
                    field(.album)
                    field(.albumArtist)
                    field(.year, keyboard: .numbersAndPunctuation)
                    field(.genre)
                } footer: {
                    Text(songsNote)
                }
                Section("Songs") {
                    ForEach(model.songs) { song in
                        HStack(spacing: 10) {
                            Text(song.track.map { String($0) } ?? "–").font(.footnote.monospacedDigit()).foregroundStyle(c.ink3).frame(width: 24)
                            Text(song.title).lineLimit(1)
                            Spacer(minLength: 8)
                            status(song)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(c.background.ignoresSafeArea())
            .disabled(model.isBusy)
            .navigationTitle(model.album.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.stage == .done ? "Close" : "Cancel") {
                        if model.stage != .done && !model.changes.isEmpty { confirmDiscard = true } else { onClose() }
                    }
                    .disabled(model.isBusy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.stage == .done ? "Try again" : "Save") {
                        Task { if await model.save() { onClose() } }
                    }
                    .fontWeight(.semibold)
                    .disabled(model.isBusy || model.changes.isEmpty)
                }
            }
            .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard changes", role: .destructive, action: onClose)
                Button("Keep editing", role: .cancel) {}
            }
            .safeAreaInset(edge: .bottom) {
                if case .saving(let text, let fraction) = model.stage {
                    VStack(alignment: .leading, spacing: 8) {
                        ProgressView(value: fraction)
                        Text(text).font(.footnote).foregroundStyle(c.ink2).lineLimit(1)
                    }
                    .padding(16)
                    .background(.regularMaterial)
                } else if case .failed(let message) = model.stage {
                    HStack {
                        Text(message).font(.footnote)
                        Spacer()
                        Button("OK") { model.stage = .ready }
                    }
                    .padding(16)
                    .background(.regularMaterial)
                } else if model.stage == .done {
                    Text("\(model.failures) of \(model.songs.count) songs couldn't be saved; the others are done. Tap the warning sign next to a song to see why.")
                        .font(.footnote)
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.regularMaterial)
                }
            }
        }
        .tint(c.accent)
        .interactiveDismissDisabled(model.isBusy || !model.changes.isEmpty)
        .task { await model.load() }
        .sheet(isPresented: Binding(get: { editing.setupOpen }, set: { editing.setupOpen = $0 }), onDismiss: { model.recheck() }) {
            NavigationStack {
                EditingSettings()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { editing.setupOpen = false }
                        }
                    }
            }
            .environment(\.kultr, theme)
        }
    }

    private var songsNote: String {
        let total = model.album.songCount ?? model.songs.count
        let skipped = total > model.songs.count ? " \(total - model.songs.count) of its songs are in a format Kultr can't write (Ogg or Opus) and stay as they are." : ""
        return "Only the fields you change are written, into all \(model.songs.count) songs.\(skipped)"
    }

    private func field(_ field: TagField, keyboard: UIKeyboardType = .default) -> some View {
        LabeledContent(field.label) {
            TextField(field.label, text: Binding(get: { model.edited[field] }, set: { model.edited[field] = $0 }))
                .multilineTextAlignment(.trailing)
                .keyboardType(keyboard)
        }
    }

    @ViewBuilder
    private func status(_ song: Song) -> some View {
        switch model.outcomes[song.id] {
        case .saved:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(theme.colors.accent)
        case .failed(let reason):
            Menu {
                Text(reason)
            } label: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(theme.colors.warning)
            }
            .accessibilityLabel("Couldn't be saved: \(reason)")
        case nil:
            EmptyView()
        }
    }
}
