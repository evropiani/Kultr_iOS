import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/**
 * Editing one song: trim its start and end, cut sections out, change its
 * details and cover, then save it over the original (which stays on the
 * iPhone for a week).
 */
struct SongEditorScreen: View {
    @Environment(\.kultr) private var theme
    let song: Song
    let onClose: () -> Void
    @State private var model: SongEditorModel
    @State private var confirmDiscard = false

    init(song: Song, onClose: @escaping () -> Void) {
        self.song = song
        self.onClose = onClose
        _model = State(initialValue: SongEditorModel(song: song))
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(song.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            if model.hasChanges && !model.isBusy { confirmDiscard = true } else { finish() }
                        }
                        .disabled(model.isBusy)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            Task { if await model.save() { finish() } }
                        }
                        .fontWeight(.semibold)
                        .disabled(model.stage != .ready || !model.hasChanges)
                    }
                }
                .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                    Button("Discard changes", role: .destructive) { finish() }
                    Button("Keep editing", role: .cancel) {}
                }
                .background(theme.colors.background.ignoresSafeArea())
        }
        .tint(theme.colors.accent)
        .interactiveDismissDisabled(model.hasChanges || model.isBusy)
        .task { await model.load() }
        .onDisappear { model.close() }
    }

    private func finish() {
        model.close()
        onClose()
    }

    @ViewBuilder
    private var content: some View {
        switch model.stage {
        case .loading(let text, let fraction):
            EditorProgress(text: text, fraction: fraction)
        case .failed(let message) where model.opened == nil:
            VStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 34)).foregroundStyle(theme.colors.warning)
                Text(message).multilineTextAlignment(.center).foregroundStyle(theme.colors.ink2)
                Button("Close", action: finish).buttonStyle(.bordered)
            }
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        default:
            editor
        }
    }

    private var editor: some View {
        @Bindable var model = model
        return VStack(spacing: 0) {
            Picker("Part", selection: $model.tab) {
                ForEach(SongEditorModel.Tab.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            if let problem = model.locateProblem {
                ProblemBanner(text: problem) {
                    if AppGraph.shared.editing.connection?.isComplete != true {
                        AppGraph.shared.editing.setupOpen = true
                    } else {
                        Task { await model.findOnServer() }
                    }
                }
            }
            switch model.tab {
            case .sound: SoundTab(model: model)
            case .details: DetailsTab(model: model)
            }
        }
        .overlay {
            switch model.stage {
            case .saving(let text, let fraction):
                ZStack {
                    Color.black.opacity(0.25).ignoresSafeArea()
                    EditorProgress(text: text, fraction: fraction)
                        .frame(width: 260, height: 170)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
            case .failed(let message):
                ZStack {
                    Color.black.opacity(0.25).ignoresSafeArea()
                    VStack(spacing: 14) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 28)).foregroundStyle(theme.colors.warning)
                        Text(message).font(.subheadline).multilineTextAlignment(.center)
                        Button("OK") { model.dismissError() }.buttonStyle(.borderedProminent)
                    }
                    .padding(22)
                    .frame(maxWidth: 320)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
            default:
                EmptyView()
            }
        }
        .sheet(isPresented: Binding(get: { AppGraph.shared.editing.setupOpen }, set: { AppGraph.shared.editing.setupOpen = $0 }), onDismiss: {
            Task { await model.findOnServer() }
        }) {
            NavigationStack {
                EditingSettings()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { AppGraph.shared.editing.setupOpen = false }
                        }
                    }
            }
            .environment(\.kultr, theme)
        }
    }
}

/** A spinner or a progress bar with a line of text. */
private struct EditorProgress: View {
    @Environment(\.kultr) private var theme
    let text: String
    let fraction: Double?

    var body: some View {
        VStack(spacing: 14) {
            if let fraction {
                ProgressView(value: fraction).frame(maxWidth: 200)
            } else {
                ProgressView().controlSize(.large)
            }
            Text(text).font(.subheadline).foregroundStyle(theme.colors.ink2)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ProblemBanner: View {
    @Environment(\.kultr) private var theme
    let text: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.icloud.fill").foregroundStyle(theme.colors.warning)
                Text(text).font(.footnote).foregroundStyle(theme.colors.ink).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(theme.colors.ink3)
            }
            .padding(12)
            .background(theme.colors.warning.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }
}

// ----------------------------------------------------------------- sound --

private struct SoundTab: View {
    @Environment(\.kultr) private var theme
    let model: SongEditorModel

    var body: some View {
        let c = theme.colors
        let plan = model.plan
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !model.canCut {
                    Text("This file's sound can't be cut, only its details changed.")
                        .font(.subheadline).foregroundStyle(c.ink2)
                } else {
                    WaveformEditor(model: model)
                    HStack {
                        TimeLabel(title: "Start", value: editClock(plan.start), selected: model.selected == .start) { model.selected = .start }
                        Spacer()
                        TimeLabel(title: "New length", value: editClock(plan.resultMs), selected: false) {}
                        Spacer()
                        TimeLabel(title: "End", value: editClock(plan.end), selected: model.selected == .end) { model.selected = .end }
                    }
                    transport
                    FineControls(model: model)
                    actions
                    if !plan.cuts.isEmpty { cutList }
                    Text("Cuts keep the original quality: MP3s are cut at the nearest frame (a few hundredths of a second), FLAC, WAV and Apple Lossless to the sample.")
                        .font(.footnote).foregroundStyle(c.ink3)
                }
            }
            .padding(16)
        }
    }

    private var transport: some View {
        let c = theme.colors
        return HStack(spacing: 12) {
            Button {
                Haptics.tap()
                model.togglePreview()
            } label: {
                Image(systemName: model.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(c.onAccent)
                    .frame(width: 56, height: 56)
                    .background(Circle().fill(c.accent))
            }
            .buttonStyle(PressScaleStyle())
            .accessibilityLabel(model.playing ? "Pause" : "Play the edit")
            VStack(alignment: .leading, spacing: 2) {
                Text(editClock(model.playhead)).font(.title3.monospacedDigit().weight(.semibold)).foregroundStyle(c.ink)
                Text("in the edit: \(editClock(model.plan.resultPosition(of: model.playhead)))").font(.caption.monospacedDigit()).foregroundStyle(c.ink3)
            }
            Spacer()
            Button { model.previewAround() } label: {
                Label("Hear it", systemImage: "ear")
            }
            .buttonStyle(.bordered)
            .accessibilityHint("Plays three seconds either side of the selected handle, as the edit will sound")
            Menu {
                Picker("Zoom", selection: Binding(get: { model.zoom }, set: { model.zoom = $0 })) {
                    ForEach([1, 2, 4, 8, 16] as [CGFloat], id: \.self) { Text("\(Int($0))×").tag($0) }
                }
            } label: {
                Label("\(Int(model.zoom))×", systemImage: "plus.magnifyingglass")
            }
            .buttonStyle(.bordered)
        }
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button { model.move(.start, to: model.playhead); model.selected = .start } label: {
                Label("Start here", systemImage: "arrow.right.to.line")
            }
            Button { model.move(.end, to: model.playhead); model.selected = .end } label: {
                Label("End here", systemImage: "arrow.left.to.line")
            }
            Button { model.addCut() } label: {
                Label("Cut", systemImage: "scissors")
            }
        }
        .buttonStyle(.bordered)
        .labelStyle(.titleAndIcon)
        .font(.subheadline.weight(.medium))
        .frame(maxWidth: .infinity)
    }

    private var cutList: some View {
        let c = theme.colors
        let cuts = model.plan.cuts.sorted { $0.from < $1.from }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Cut out").font(KFont.titleSmall).foregroundStyle(c.ink2)
                Spacer()
                Button("Undo all", role: .destructive) { model.plan.reset(); model.selected = .start }
                    .font(.subheadline)
            }
            ForEach(Array(cuts.enumerated()), id: \.element.id) { index, cut in
                let selected = model.selectedCutId == cut.id
                HStack {
                    Image(systemName: "scissors").foregroundStyle(c.danger)
                    Text("\(editClock(cut.from)) – \(editClock(cut.to))").font(.body.monospacedDigit())
                    Text(String(format: "%.1f s", Double(cut.length) / 1000)).font(.footnote.monospacedDigit()).foregroundStyle(c.ink3)
                    Spacer()
                    Button(role: .destructive) { model.removeCut(cut.id) } label: {
                        Image(systemName: "trash").frame(width: 36, height: 36)
                    }
                    .accessibilityLabel("Remove cut \(index + 1)")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(selected ? c.danger.opacity(0.14) : c.sand))
                .contentShape(Rectangle())
                .onTapGesture { model.selected = .cutFrom(cut.id) }
            }
        }
    }
}

private struct TimeLabel: View {
    @Environment(\.kultr) private var theme
    let title: String
    let value: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text(title).font(.caption.weight(.medium)).foregroundStyle(selected ? theme.colors.accent : theme.colors.ink3)
                Text(value).font(.body.monospacedDigit().weight(.semibold)).foregroundStyle(theme.colors.ink)
            }
        }
        .buttonStyle(.plain)
    }
}

/** Moves the selected handle in small steps, for exact cuts. */
private struct FineControls: View {
    @Environment(\.kultr) private var theme
    let model: SongEditorModel

    var body: some View {
        let c = theme.colors
        VStack(alignment: .leading, spacing: 8) {
            if let id = model.selectedCutId {
                Picker("Edge", selection: Binding(
                    get: { model.selected },
                    set: { model.selected = $0 }
                )) {
                    Text("Cut starts").tag(SongEditorModel.Handle.cutFrom(id))
                    Text("Cut ends").tag(SongEditorModel.Handle.cutTo(id))
                }
                .pickerStyle(.segmented)
            }
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.caption.weight(.medium)).foregroundStyle(c.ink3)
                    Text(editClock(model.position(of: model.selected))).font(.title3.monospacedDigit().weight(.semibold)).foregroundStyle(c.accent)
                }
                .frame(minWidth: 96, alignment: .leading)
                Spacer()
                step("−1 s", -1_000)
                step("−0.1", -100)
                step("+0.1", 100)
                step("+1 s", 1_000)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(c.sand))
    }

    private var title: String {
        switch model.selected {
        case .start: return "Start"
        case .end: return "End"
        case .cutFrom: return "Cut starts"
        case .cutTo: return "Cut ends"
        }
    }

    private func step(_ label: String, _ ms: Int64) -> some View {
        Button {
            Haptics.select()
            model.nudge(model.selected, by: ms)
        } label: {
            Text(label).font(.footnote.monospacedDigit().weight(.semibold)).frame(minWidth: 40, minHeight: 34)
        }
        .buttonStyle(.bordered)
    }
}

// --------------------------------------------------------------- details --

private struct DetailsTab: View {
    @Environment(\.kultr) private var theme
    let model: SongEditorModel

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                CoverEditor(cover: $model.edited.cover)
            }
            Section {
                field(.title)
                field(.artist)
                field(.album)
                field(.albumArtist)
            }
            Section {
                field(.track, keyboard: .numberPad)
                field(.disc, keyboard: .numberPad)
                field(.year, keyboard: .numbersAndPunctuation)
                field(.genre)
            }
            Section("Lyrics") {
                TextEditor(text: Binding(get: { model.edited[.lyrics] }, set: { model.edited[.lyrics] = $0 }))
                    .frame(minHeight: 160)
                    .font(.body)
            }
            Section {
                EmptyView()
            } footer: {
                Text("Only what you change is written; everything else in the file stays as it was.")
            }
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
    }

    private func field(_ field: TagField, keyboard: UIKeyboardType = .default) -> some View {
        let numeric = field == .year || field == .track || field == .disc
        return LabeledContent(field.label) {
            TextField(field.label, text: Binding(get: { model.edited[field] }, set: { model.edited[field] = $0 }))
                .multilineTextAlignment(.trailing)
                .keyboardType(keyboard)
                .textInputAutocapitalization(numeric ? TextInputAutocapitalization.never : TextInputAutocapitalization.words)
        }
    }
}

/** The cover inside the file: a photo or file to use instead, or none. */
struct CoverEditor: View {
    @Environment(\.kultr) private var theme
    @Binding var cover: CoverArt?
    var placeholder: String = "No cover in the file"
    @State private var photo: PhotosPickerItem?
    @State private var importing = false
    @State private var problem: String?

    init(cover: Binding<CoverArt?>, placeholder: String = "No cover in the file") {
        _cover = cover
        self.placeholder = placeholder
    }

    var body: some View {
        HStack(spacing: 14) {
            Group {
                if let cover, let image = UIImage(data: cover.data) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    ZStack {
                        theme.colors.sand
                        Image(systemName: "photo").font(.system(size: 26)).foregroundStyle(theme.colors.ink3)
                    }
                }
            }
            .frame(width: 96, height: 96)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 8) {
                PhotosPicker(selection: $photo, matching: .images) {
                    Label("Choose a photo", systemImage: "photo.on.rectangle")
                }
                Button { importing = true } label: { Label("Choose a file", systemImage: "folder") }
                if cover != nil {
                    Button(role: .destructive) { cover = nil } label: { Label("Remove", systemImage: "trash") }
                } else {
                    Text(placeholder).font(.footnote).foregroundStyle(theme.colors.ink3)
                }
                if let problem { Text(problem).font(.footnote).foregroundStyle(theme.colors.danger) }
            }
            .buttonStyle(.borderless)
            .font(.subheadline)
        }
        .padding(.vertical, 4)
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) { use(data) }
                photo = nil
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url) { use(data) }
        }
    }

    private func use(_ data: Data) {
        guard let prepared = CoverEditor.prepare(data) else {
            problem = "That picture couldn't be read."
            return
        }
        problem = nil
        cover = prepared
    }

    /** JPEG or PNG under about 1.5 MB as it is; anything else made a 1200-pixel JPEG. */
    static func prepare(_ data: Data) -> CoverArt? {
        let art = CoverArt(data: data)
        let isJPEG = data.starts(with: [0xFF, 0xD8])
        if (isJPEG || art.isPNG) && data.count <= 1_500_000 { return art }
        guard let image = UIImage(data: data) else { return nil }
        let longest = max(image.size.width, image.size.height)
        let scale = min(1, 1200 / max(1, longest))
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        guard let jpeg = resized.jpegData(compressionQuality: 0.88) else { return nil }
        return CoverArt(data: jpeg, mimeType: "image/jpeg")
    }
}
