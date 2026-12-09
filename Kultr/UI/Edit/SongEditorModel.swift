import AVFoundation
import Foundation
import Observation

/** What the song editor holds: the file, the cut plan, the tags, the preview player, and saving. */
@MainActor
@Observable
final class SongEditorModel {
    enum Stage: Equatable {
        case loading(String, Double?)
        case ready
        case saving(String, Double?)
        case failed(String)
    }

    enum Handle: Hashable {
        case start, end
        case cutFrom(UUID), cutTo(UUID)
    }

    enum Tab: String, CaseIterable, Identifiable {
        case sound, details
        var id: String { rawValue }
        var label: String { self == .sound ? "Sound" : "Details" }
    }

    let song: Song
    var stage: Stage = .loading("Getting the file…", nil)
    var tab: Tab = .sound
    private(set) var opened: AudioEditing.Opened?
    var plan = EditPlan(durationMs: 0)
    private(set) var peaks: [Float] = []
    private(set) var values = TagValues()
    var edited = TagValues()
    /** The handle the fine controls move. */
    var selected: Handle = .start
    var zoom: CGFloat = 1

    private(set) var playing = false
    var playhead: Int64 = 0
    /** Where the file was found on the server, or why it wasn't. */
    private(set) var remotePath: String?
    private(set) var locateProblem: String?

    @ObservationIgnored private var original: URL?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var stopAt: Int64?
    @ObservationIgnored private var files: RemoteFiles?

    init(song: Song) {
        self.song = song
    }

    var isLocal: Bool { LocalLibrary.isLocal(song) }
    var canCut: Bool { opened?.canCut ?? false }
    var changes: TagChanges { TagChanges.between(values, edited) }
    var hasChanges: Bool { plan.changesAudio || !changes.isEmpty }
    var isBusy: Bool {
        if case .saving = stage { return true }
        return false
    }

    // ------------------------------------------------------------ loading --

    func load() async {
        let editing = AppGraph.shared.editing
        do {
            let file = try await editing.fetchOriginal(song) { [weak self] fraction in
                Task { @MainActor in self?.stage = .loading("Getting the file…", fraction) }
            }
            original = file
            stage = .loading("Reading it…", nil)
            let (opened, peaks) = try await Task.detached(priority: .userInitiated) {
                let opened = try AudioEditing.open(file)
                let peaks = (try? AudioEditing.peaks(file, count: 720)) ?? []
                return (opened, peaks)
            }.value
            self.opened = opened
            self.peaks = peaks
            plan = EditPlan(durationMs: opened.durationMs)
            values = opened.values
            edited = opened.values
            if !opened.canCut { tab = .details }
            player = try? AVAudioPlayer(contentsOf: file)
            player?.prepareToPlay()
            stage = .ready
            if !isLocal { await findOnServer() }
        } catch {
            stage = .failed(error.localizedDescription)
        }
    }

    /** Connects to the server's files and finds the song there, so a problem shows before any editing. */
    func findOnServer() async {
        let editing = AppGraph.shared.editing
        guard editing.connection?.isComplete == true else {
            locateProblem = "Set up how Kultr reaches your server's music files to save there."
            return
        }
        do {
            if files == nil { files = try await editing.openFiles().0 }
            if let files { remotePath = try await editing.locate(song, on: files) }
            locateProblem = nil
        } catch {
            locateProblem = error.localizedDescription
        }
    }

    func close() {
        stopPreview()
        player = nil
        if let original { try? FileManager.default.removeItem(at: original) }
        if let files { Task { await files.close() } }
        files = nil
    }

    // ------------------------------------------------------------ preview --

    func togglePreview() {
        playing ? stopPreview() : startPreview(from: playhead)
    }

    /** Plays the edit from [ms], skipping what is cut, until [until] or the end. */
    func startPreview(from ms: Int64, until: Int64? = nil) {
        guard let player, let start = plan.playable(from: ms) else { return }
        AppGraph.shared.player.pause()
        player.currentTime = Double(start) / 1000
        playhead = start
        stopAt = until
        player.play()
        playing = true
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    /** About three seconds either side of the selected handle, as the edit will sound. */
    func previewAround() {
        let at = position(of: selected)
        let back = plan.kept.isEmpty ? at : max(0, at - 3_000)
        startPreview(from: back, until: min(plan.durationMs, at + 3_000))
    }

    private func tick() {
        guard let player, playing else { return }
        let now = Int64(player.currentTime * 1000)
        if let stopAt, now >= stopAt { return stopPreview() }
        if !player.isPlaying { return stopPreview() }
        if plan.isRemoved(now) {
            guard let next = plan.playable(from: now) else { return stopPreview() }
            player.currentTime = Double(next) / 1000
            playhead = next
        } else {
            playhead = now
        }
    }

    func stopPreview() {
        ticker?.invalidate()
        ticker = nil
        player?.pause()
        playing = false
        stopAt = nil
    }

    func seek(_ ms: Int64) {
        playhead = min(max(0, ms), plan.durationMs)
        if playing { startPreview(from: playhead) }
    }

    // ------------------------------------------------------------ editing --

    func position(of handle: Handle) -> Int64 {
        switch handle {
        case .start: return plan.start
        case .end: return plan.end
        case .cutFrom(let id): return plan.cuts.first { $0.id == id }?.from ?? 0
        case .cutTo(let id): return plan.cuts.first { $0.id == id }?.to ?? 0
        }
    }

    func move(_ handle: Handle, to ms: Int64) {
        switch handle {
        case .start: plan.setStart(ms)
        case .end: plan.setEnd(ms)
        case .cutFrom(let id): plan.moveCut(id, from: ms)
        case .cutTo(let id): plan.moveCut(id, to: ms)
        }
    }

    func nudge(_ handle: Handle, by ms: Int64) {
        move(handle, to: position(of: handle) + ms)
    }

    func addCut() {
        let length = max(EditPlan.minimumCutMs, min(5_000, plan.durationMs / 10))
        let id = plan.addCut(around: playhead, length: length)
        selected = .cutFrom(id)
    }

    func removeCut(_ id: UUID) {
        plan.removeCut(id)
        if case .cutFrom(let selectedId) = selected, selectedId == id { selected = .start }
        if case .cutTo(let selectedId) = selected, selectedId == id { selected = .start }
    }

    var selectedCutId: UUID? {
        switch selected {
        case .cutFrom(let id), .cutTo(let id): return id
        default: return nil
        }
    }

    // ------------------------------------------------------------- saving --

    /** Renders, checks and saves the edit. True when it is done. */
    func save() async -> Bool {
        guard let original, opened != nil else { return false }
        let editing = AppGraph.shared.editing
        stopPreview()
        if plan.changesAudio && !plan.isValid {
            stage = .failed("At least a second of the song has to stay.")
            return false
        }
        if !isLocal {
            guard editing.connection?.isComplete == true else {
                editing.setupOpen = true
                return false
            }
            if remotePath == nil {
                stage = .saving("Finding the file on the server…", nil)
                await findOnServer()
                guard remotePath != nil else {
                    stage = .ready
                    return false
                }
            }
        }
        let kept = plan.changesAudio ? plan.kept : nil
        let changes = self.changes
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("kultr-edited-\(UUID().uuidString).\(original.pathExtension)")
        do {
            stage = .saving(kept == nil ? "Writing the details…" : "Cutting at full quality…", nil)
            try await AudioEditing.render(input: original, output: output, kept: kept, changes: changes)
            // A last look before anything leaves the phone: it opens, and it is as long as planned.
            let check = try await Task.detached { try AudioEditing.open(output) }.value
            if let kept {
                let expected = kept.reduce(Int64(0)) { $0 + ($1.upperBound - $1.lowerBound) }
                let played = await AudioEditing.playbackMs(output) ?? check.durationMs
                if abs(played - expected) > max(400, expected / 50) {
                    throw EditError("The cut came out \(Format.timeMs(played)) long instead of \(Format.timeMs(expected)), so Kultr didn't save it.")
                }
            }
            stage = .saving(isLocal ? "Saving…" : "Uploading to the server…", 0)
            try await editing.save(song, original: original, edited: output, files: files, path: remotePath) { [weak self] fraction in
                Task { @MainActor in
                    if case .saving(let text, _) = self?.stage { self?.stage = .saving(text, fraction) }
                }
            }
            try? FileManager.default.removeItem(at: output)
            Haptics.success()
            AppGraph.shared.messages.success(isLocal ? "Saved “\(edited[.title].isEmpty ? song.title : edited[.title])”." : "Saved. Navidrome is picking up the change.")
            return true
        } catch {
            try? FileManager.default.removeItem(at: output)
            stage = .failed(error.localizedDescription)
            return false
        }
    }

    /** Back to editing after an error. */
    func dismissError() {
        stage = opened == nil ? .failed("The file couldn't be opened.") : .ready
    }
}
