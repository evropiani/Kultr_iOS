import BackgroundTasks
import Foundation
import Observation
import UIKit

/** Runs library syncs and remembers how the last one went, for the Sync page. */
@MainActor
@Observable
final class SyncManager {
    static let refreshTaskId = "app.kultr.ios.sync"

    private(set) var running = false
    private(set) var progress: SyncProgress?
    private(set) var summary: SyncSummary?
    private(set) var error: String?
    /** True while plays are being sent and play counts read back. */
    private(set) var listening = false
    /** Bumped when listening data changed on the way in or out, so views re-read it. */
    private(set) var listeningVersion = 0

    @ObservationIgnored private unowned let graph: AppGraph
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var lastListening: Int64 = 0

    init(graph: AppGraph) {
        self.graph = graph
    }

    /** Start a sync unless one is already running. */
    func start(_ mode: SyncMode, quiet: Bool = false) {
        if running {
            if !quiet { graph.messages.show("A sync is already running.") }
            return
        }
        task = Task { [weak self] in
            _ = await self?.runNow(mode, quiet: quiet)
        }
    }

    func cancel() {
        task?.cancel()
    }

    /** Right after signing in to a server whose library is not on this phone yet, build it. */
    func startFirstSyncIfNeeded() {
        Task {
            let state = await graph.library.syncState()
            if state.lastCheck == nil { start(.full) }
        }
    }

    /**
     * Run a sync and wait for it: from the server, or, for the music on the
     * phone, a scan of its folders. Returns nil on success, or an error message.
     */
    @discardableResult
    func runNow(_ mode: SyncMode, quiet: Bool = false) async -> String? {
        guard let db = graph.library.db else { return "Not signed in." }
        let local = graph.isLocal
        let client = graph.auth.client
        if !local && client == nil { return "Not signed in." }
        if running { return nil }
        running = true
        error = nil
        defer { running = false }
        let includePlaylists = graph.settings.current.syncPlaylistContents
        let report: @Sendable (SyncProgress) -> Void = { [weak self] progress in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.progress = progress }
            }
        }
        let work: Task<SyncSummary, Error>
        if local {
            let library = graph.local
            work = Task { try await library.scan(into: db, mode: mode, onProgress: report) }
        } else if let client {
            work = Task.detached(priority: .utility) { () -> SyncSummary in
                try await LibrarySync(client: client, store: DatabaseLibraryStore(db)).run(
                    mode: mode,
                    includePlaylistContents: includePlaylists,
                    onProgress: report
                )
            }
        } else {
            return "Not signed in."
        }
        do {
            let summary = try await withTaskCancellationHandler {
                try await work.value
            } onCancel: {
                work.cancel()
            }
            self.summary = summary
            if !quiet, !local, !summary.errors.isEmpty {
                graph.messages.show(LibrarySync.someMissing, .warning, long: true)
            } else if !quiet {
                if summary.upToDate {
                    graph.messages.success("Everything is up to date.")
                } else if summary.mode == .full && local {
                    graph.messages.success("Found \(summary.counts.songs) tracks in \(summary.counts.albums) albums.")
                } else if summary.mode == .full {
                    graph.messages.success("Library synced: \(summary.counts.songs) tracks in \(summary.counts.albums) albums.")
                } else {
                    graph.messages.success("Updated: \(summary.albumsAdded) new, \(summary.albumsUpdated) changed, \(summary.albumsRemoved) removed.")
                }
                if local, let problem = summary.errors.first { graph.messages.error(problem) }
            }
            // Plays made offline go up, and anything played elsewhere since comes down.
            if !local { await refreshListeningNow() }
            return nil
        } catch is CancellationError {
            if !quiet { graph.messages.show("Sync cancelled.") }
            return nil
        } catch {
            let message = describeError(error)
            self.error = message
            if !quiet { graph.messages.error("Sync failed: \(message)") }
            return message
        }
    }

    /**
     * Send plays still waiting for the server, then read back play counts and
     * last-played times for albums played since (here or on another device).
     * Cheap; skipped if it ran in the last minute unless [force]d.
     */
    func refreshListening(force: Bool = false) {
        let now = Format.nowMs()
        if listening || (!force && now - lastListening < 60_000) { return }
        lastListening = now
        Task { await refreshListeningNow() }
    }

    /** [refreshListening], waiting for it. Returns false if the server could not be reached. */
    @discardableResult
    func refreshListeningNow() async -> Bool {
        guard let client = graph.auth.client, let db = graph.library.db else { return false }
        if listening { return true }
        listening = true
        defer { listening = false }
        let sent = await graph.scrobbles.flush()
        // A library that was never synced has nothing to compare against yet.
        let state = await graph.library.syncState()
        var pulled = 0
        if state.lastCheck != nil {
            do {
                pulled = try await Task.detached(priority: .utility) {
                    try await ListeningSync(client: client, store: DatabaseLibraryStore(db)).pull().albumsChanged
                }.value
            } catch {
                return false
            }
        }
        if sent > 0 || pulled > 0 { listeningVersion += 1 }
        return true
    }

    /**
     * On startup: if the library has been synced before and the server looks
     * different, pull in the changes. A never-synced library waits for the
     * person to press the button, since the first sync is the expensive one.
     * Listening data is exchanged every time the app comes to the front
     * (see [refreshListening]), which is usually when you come back from
     * another device.
     */
    func onAppStart() {
        scheduleBackgroundCheck()
        guard graph.settings.current.autoSyncOnStart else { return }
        // Not when iOS starts Kultr in the background (a widget's play button):
        // there, all it has to do is play. The check runs once Kultr is opened.
        startCheckPending = true
        if UIApplication.shared.applicationState == .active {
            runStartCheck()
            return
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.runStartCheck() }
        }
    }

    @ObservationIgnored private var startCheckPending = false

    private func runStartCheck() {
        guard startCheckPending else { return }
        startCheckPending = false
        Task { _ = await quickCheckAndSync() }
    }

    /** The cheap "anything new?" probe, followed by a delta sync when it says so. */
    func quickCheckAndSync() async -> Bool {
        if graph.isLocal {
            // New or changed files in the folders since last time.
            guard await graph.library.syncState().lastCheck != nil else { return false }
            await runNow(.check, quiet: true)
            return true
        }
        guard let client = graph.auth.client, let db = graph.library.db else { return false }
        let state = await graph.library.syncState()
        if state.lastCheck == nil { return false }
        let check = try? await Task.detached(priority: .utility) {
            try await LibrarySync(client: client, store: DatabaseLibraryStore(db)).quickCheck()
        }.value
        if check?.changed == true {
            await runNow(.check, quiet: true)
        } else {
            await refreshListeningNow()
        }
        return true
    }

    // ---------------------------------------------------------- background --

    static func registerBackgroundTask() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshTaskId, using: nil) { task in
            guard let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor in
                AppGraph.shared.sync.handleBackgroundRefresh(refresh)
            }
        }
    }

    private func handleBackgroundRefresh(_ task: BGAppRefreshTask) {
        scheduleBackgroundCheck()
        PlaybackLog.note("iOS woke Kultr to look for changes on the server")
        // Told complete exactly once: when the check is done, or the moment
        // time is up. A task still open when its time runs out gets Kultr
        // ended by iOS, and with it any music playing.
        let completion = TaskCompletion(task)
        let work = Task { [weak self] in
            _ = await self?.quickCheckAndSync()
            completion.finish(success: true)
        }
        task.expirationHandler = {
            PlaybackLog.note("The server check ran out of background time; stopping it")
            work.cancel()
            completion.finish(success: false)
            Task { @MainActor [weak self] in self?.cancel() }
        }
    }

    /** Ask iOS to wake Kultr every so often to look for changes on the server. */
    func scheduleBackgroundCheck() {
        let minutes = graph.settings.current.autoSyncMinutes
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshTaskId)
        guard minutes > 0 else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshTaskId)
        request.earliestBeginDate = Date(timeIntervalSinceNow: Double(max(15, minutes)) * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}

/** Completes a background task once, whichever way it ends first. */
private final class TaskCompletion: @unchecked Sendable {
    private let task: BGTask
    private let lock = NSLock()
    private var done = false

    init(_ task: BGTask) {
        self.task = task
    }

    func finish(success: Bool) {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        if first { task.setTaskCompleted(success: success) }
    }
}
