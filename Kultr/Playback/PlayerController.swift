import AVFoundation
import Foundation
import MediaPlayer
import Observation
import UIKit

struct QueueEntry: Hashable, Identifiable {
    let index: Int
    let song: Song
    let key: String
    /** Added by Karousel to keep the music going, not by the user. */
    var karousel = false

    var id: String { key }
}

/** The shuffle button's three states: Karousel keeps shuffle as it was. */
enum ShuffleMode {
    case off, shuffle, karousel
}

struct PlayerUiState: Equatable {
    var queue: [QueueEntry] = []
    var index = -1
    var current: Song?
    var isPlaying = false
    var playWhenReady = false
    var buffering = false
    var ended = false
    var shuffle = false
    /** Karousel is on: when the queue runs out, music like it keeps playing. */
    var karousel = false
    var repeatMode: RepeatMode = .off
    var durationMs: Int64 = 0

    /** Playing, or about to: what the play button shows as a pause. */
    var isActive: Bool { playWhenReady && !ended }

    var upNext: [QueueEntry] { index < 0 ? queue : Array(queue.dropFirst(index + 1)) }
}

/** A sleep timer: stop at a moment, or at the end of the current track. */
struct SleepTimer: Equatable {
    let endsAt: Date?
    let endOfTrack: Bool
}

struct TransitionInfo: Equatable {
    /** The plan that will take the current track out, once it has been made. */
    var upcoming: TransitionPlan?
    /** The transition that is audible right now. */
    var active: TransitionPlan?
    /** Id of the song the upcoming plan leads out of. */
    var fromSongId: String?
}

private struct SavedSession: Codable {
    let profileId: String
    let songs: [Song]
    let index: Int
    let positionMs: Int64
    /** Which of [songs] Karousel added; missing in sessions saved before 1.3.0. */
    var karousel: [Int]? = nil
}

/** The queue and position, kept across launches when "Resume where you left off" is on. */
private enum SessionStore {
    static var file: URL { LibraryRepository.directory.appendingPathComponent("session.json") }

    static func save(_ session: SavedSession) {
        guard let data = try? JSONEncoder().encode(session) else { return }
        try? data.write(to: file, options: .atomic)
    }

    static func load() -> SavedSession? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(SavedSession.self, from: data)
    }

    static func clear() {
        try? FileManager.default.removeItem(at: file)
    }
}

/** Counts how long a track has really been listened to, for scrobbling. */
@MainActor
private final class ListeningTracker {
    private unowned let graph: AppGraph
    private var song: Song?
    private var listenedMs: Int64 = 0
    private var lastPositionMs: Int64?
    private var scrobbled = false

    init(graph: AppGraph) {
        self.graph = graph
    }

    func start(_ song: Song) {
        self.song = song
        listenedMs = 0
        lastPositionMs = nil
        scrobbled = false
        graph.scrobbles.nowPlaying(song)
    }

    func advance(_ deltaMs: Int64, durationMs: Int64, positionMs: Int64) {
        guard let current = song, !scrobbled, !current.isForeign else { return }
        // Listening is how far the track moved, not how often this ran: a
        // late or throttled tick (in the background, with the phone locked)
        // still counts in full. A jump the clock cannot account for is a seek.
        let previous = lastPositionMs
        lastPositionMs = positionMs
        guard let previous else { return }
        let moved = positionMs - previous
        guard moved > 0, moved <= max(0, deltaMs) * 5 / 4 + 1_500 else { return }
        listenedMs += moved
        let length = durationMs > 0 ? durationMs : Int64(current.duration ?? 0) * 1000
        let threshold = min(240_000, max(20_000, length / 2))
        if listenedMs >= threshold {
            scrobbled = true
            graph.scrobbles.played(current, seconds: Int(listenedMs / 1000), completed: positionMs >= length - 5_000, source: "")
        }
    }
}

/**
 * Hosts Kultr's engine and is the interface's side of playback: published
 * state for the screens, the commands they need, the lock screen and
 * Control Center, audio-session handling, the sleep timer and resume.
 */
@MainActor
@Observable
final class PlayerController: EngineHost {
    /** What the screens show: this iPhone's player, or that of the device it is the remote control for. */
    private(set) var state = PlayerUiState()
    /** What this iPhone itself is doing, also while [state] shows another device. */
    @ObservationIgnored private(set) var ownState = PlayerUiState()
    /** Kultr's own volume, 0 to 100, on top of the iPhone's. Full again whenever Kultr starts. */
    private(set) var volume = 100.0
    /** Where the queue came from, when another device handed it over. */
    @ObservationIgnored var source = ""
    /** The other device's player, while this iPhone is its remote control. */
    @ObservationIgnored private weak var remote: RemotePlayer?
    private(set) var transition = TransitionInfo()
    private(set) var sleepTimer: SleepTimer?
    /** In a sleep timer's last 15 minutes: Karousel's picks go calmest first. */
    @ObservationIgnored private var windingDown = false
    /** The station playing: Karousel keeps to its rules instead of looking for similar music. */
    private(set) var station: Station?
    /** The same for the screens: none while they show another device. */
    var stationShown: Station? { graph.devices.controlling == nil ? station : nil }
    @ObservationIgnored private var stationPool: [(Song, TrackAnalysis?)] = []

    @ObservationIgnored private unowned let graph: AppGraph
    @ObservationIgnored private let eq = EqState()
    @ObservationIgnored private var decks: [AVDeck] = []
    @ObservationIgnored private var engine: PlaybackEngine!
    @ObservationIgnored private var tracker: ListeningTracker!
    @ObservationIgnored private var karousel: KarouselMusic!
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastTickAt: Int64 = 0
    @ObservationIgnored private var tickInterval: Int64 = 0
    /** What the Lock Screen was last told, to tell it again only when that changed. */
    @ObservationIgnored private var nowPlayingSent: (signature: String, elapsed: Double, rate: Double, at: Int64)?
    /** Cover links for the widget, by artwork id and size; built once each. */
    @ObservationIgnored private var widgetCovers: (profile: String?, urls: [String: URL]) = (nil, [:])
    @ObservationIgnored private var lastSavedAt: Int64 = 0
    @ObservationIgnored private var resumeAfterInterruption = false
    @ObservationIgnored private var silenceTask: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var silenceStartedAt: Int64 = 0
    /** The background time for this quiet spell ran out; asking again at once only gets the same answer. */
    @ObservationIgnored private var silenceExpired = false
    @ObservationIgnored private var loggedState = ""
    @ObservationIgnored private var lastReportAt: Int64 = 0
    @ObservationIgnored private let threadTimes = ThreadTimes()
    @ObservationIgnored private var lastCpuAt: Int64 = 0
    @ObservationIgnored private var lastCpu = 0
    @ObservationIgnored private var artworkKey: String?
    @ObservationIgnored private var artwork: MPMediaItemArtwork?
    @ObservationIgnored private let clockStart = ProcessInfo.processInfo.systemUptime

    init(graph: AppGraph) {
        self.graph = graph
    }

    /** Called once the rest of the graph exists. */
    func start() {
        let sources = DeckSources(graph: graph)
        decks = [AVDeck(name: "A", sources: sources, eq: eq), AVDeck(name: "B", sources: sources, eq: eq)]
        engine = PlaybackEngine(deckA: decks[0], deckB: decks[1], host: self)
        tracker = ListeningTracker(graph: graph)
        karousel = KarouselMusic(graph: graph)
        applyEq(graph.settings.current)
        StreamCache.shared.setLimit(megabytes: graph.settings.current.streamCacheMb)

        graph.settings.observe { [weak self] old, new in
            guard let self else { return }
            self.applyEq(new)
            self.engine.onSettingsChanged(plansAffected: Self.planSignature(old) != Self.planSignature(new))
            if old.karousel != new.karousel {
                // Switching Karousel off ends a station too.
                if !new.karousel { self.station = nil }
                self.engine.onKarouselChanged(new.karousel)
                // The widget's shuffle button shows Karousel too.
                self.publish()
            }
            if old.streamCacheMb != new.streamCacheMb { StreamCache.shared.setLimit(megabytes: new.streamCacheMb) }
        }
        // A different server has a different library; its queue makes no sense here.
        graph.auth.observeActive { [weak self] _ in
            guard let self else { return }
            self.engine.setQueue([], startIndex: 0, startPositionMs: 0)
            SessionStore.clear()
        }
        configureAudioSession()
        configureRemoteCommands()
        LiveActivityBridge.endLeftovers()
        restore()
    }

    private static func planSignature(_ s: Settings) -> [String] {
        [
            "\(s.crossfadeEnabled)", "\(s.crossfadeSeconds)", s.crossfadeCurve.rawValue, "\(s.gapless)", "\(s.injektEnabled)",
            "\(s.injektBeatMatch)", "\(s.injektBassSwap)", "\(s.injektHarmonic)", "\(s.injektMaxTempoShift)",
            "\(s.injektBars)", "\(s.injektSkipIntro)",
        ]
    }

    private func applyEq(_ s: Settings) {
        eq.update(enabled: s.eqEnabled, gains: s.eqBandGains, preamp: s.eqPreamp)
    }

    // --------------------------------------------------------- restore --

    private static let restoringKey = "player.restoring"

    private func restore() {
        // Without a client (the saved password could not be read) the decks
        // could not load it, and would only report an error.
        guard graph.settings.current.resumeOnStart, graph.auth.client != nil || graph.isLocal else { return }
        // If Kultr died while putting the last queue back, doing it again would
        // only kill it again, on every launch. Start empty instead, once.
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: Self.restoringKey) {
            defaults.removeObject(forKey: Self.restoringKey)
            SessionStore.clear()
            return
        }
        defaults.set(true, forKey: Self.restoringKey)
        defaults.synchronize()
        // Cleared once the restored state has been handed on (to the widget) on
        // the next turn: a timer could be frozen with the app when iOS only woke
        // Kultr in the background for a widget button.
        restoring = loadSavedSession()
        if !restoring { defaults.removeObject(forKey: Self.restoringKey) }
    }

    @ObservationIgnored private var restoring = false

    /** Put the last saved queue back, at the position it stopped. False if there is none for this server. */
    private func loadSavedSession() -> Bool {
        guard let saved = SessionStore.load(), saved.profileId == graph.auth.active?.id, !saved.songs.isEmpty else { return false }
        let added = Set(saved.karousel ?? [])
        let items = saved.songs.enumerated().map { engine.newItem($0.element, karousel: added.contains($0.offset)) }
        engine.setQueue(items, startIndex: saved.index, startPositionMs: saved.positionMs)
        return true
    }

    private func saveSession() {
        guard let profile = graph.auth.active else { return }
        let queue = engine.queue
        if queue.isEmpty {
            SessionStore.clear()
            return
        }
        // Keep the saved queue a sensible size around the current track.
        let from = max(0, engine.index - 100)
        // Somebody else's songs are gone with the visit they came on.
        let kept = Array(queue.dropFirst(from).prefix(500)).filter { $0.song.kultrVisit == nil }
        if kept.isEmpty { return }
        let current = engine.currentItem
        let at = kept.firstIndex { $0.uid == current?.uid }
        SessionStore.save(
            SavedSession(
                profileId: profile.id,
                songs: kept.map { $0.song },
                index: at ?? 0,
                positionMs: at == nil ? 0 : engine.positionMs,
                karousel: kept.indices.filter { kept[$0].karousel }
            )
        )
    }

    // ---------------------------------------------------------- state --

    private func publish() {
        let queue = engine.queue.enumerated().map {
            QueueEntry(index: $0.offset, song: $0.element.song, key: "\($0.offset):\($0.element.uid)", karousel: $0.element.karousel)
        }
        let current = engine.currentItem?.song
        let status = engine.status
        var next = PlayerUiState(
            queue: queue,
            index: engine.queue.isEmpty ? -1 : engine.index,
            current: current,
            isPlaying: engine.playWhenReady && status == .ready,
            playWhenReady: engine.playWhenReady,
            buffering: status == .buffering,
            ended: status == .ended,
            shuffle: engine.shuffle,
            karousel: graph.settings.current.karousel,
            repeatMode: engine.repeatMode,
            durationMs: engine.durationMs
        )
        if next.durationMs <= 0 { next.durationMs = Int64(current?.duration ?? 0) * 1000 }
        ownState = next
        defer { graph.devices.playerChanged() }
        // The screens belong to the other device for now.
        if remote != nil {
            scheduleWidgetUpdate()
            return
        }
        if next != state { state = next }
        let info = TransitionInfo(upcoming: engine.currentPlan, active: engine.activeTransition, fromSongId: current?.id)
        if info != transition { transition = info }
        updateNowPlaying()
        scheduleWidgetUpdate()
    }

    @ObservationIgnored private var widgetUpdatePending = false

    /**
     * The widget hears about it on the next turn of the main loop: never in
     * the middle of building the app (restoring the queue at launch happens
     * inside AppGraph's init), and once for a burst of changes.
     */
    private func scheduleWidgetUpdate() {
        guard !widgetUpdatePending else { return }
        widgetUpdatePending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.widgetUpdatePending = false
            // Always this iPhone's own music, also as the remote control for another device.
            let own = self.ownState
            let url = self.widgetCover(own.current?.artworkId, 400)
            var queueArt: [String: URL] = [:]
            for entry in own.upNext.prefix(WidgetBridge.upNextLimit) {
                if let cover = self.widgetCover(entry.song.artworkId, 96) { queueArt[entry.song.id] = cover }
            }
            WidgetBridge.shared.update(own, positionMs: self.engine.positionMs, artworkURL: url, queueArtworkURLs: queueArt)
            if self.restoring {
                self.restoring = false
                UserDefaults.standard.removeObject(forKey: Self.restoringKey)
            }
        }
    }

    /** A cover link for the widget, built once per cover and size for the server signed in to. */
    private func widgetCover(_ artworkId: String?, _ size: Int) -> URL? {
        guard let artworkId else { return nil }
        let profile = graph.auth.active?.id
        if widgetCovers.profile != profile || widgetCovers.urls.count > 200 { widgetCovers = (profile, [:]) }
        let key = "\(artworkId):\(size)"
        if let known = widgetCovers.urls[key] { return known }
        let url = coverURL(artworkId, size, client: graph.auth.client)
        if let url { widgetCovers.urls[key] = url }
        return url
    }

    /** Current position; read it on a timer, it is not part of [state]. */
    func positionMs() -> Int64 {
        remote?.positionMs() ?? ownPositionMs
    }

    var ownPositionMs: Int64 { engine?.positionMs ?? 0 }

    // --------------------------------------------------- other devices --

    /**
     * From now on the screens show `player` and the buttons go to it; this
     * iPhone's own music pauses and waits, queue and place included. Nil
     * brings it back.
     */
    func control(_ player: RemotePlayer?) {
        if player != nil && remote == nil { setPlaying(false) }
        remote = player
        if player == nil {
            state = ownState
            publish()
        } else {
            transition = TransitionInfo()
            // The Lock Screen's buttons would only reach this iPhone's own music.
            nowPlayingSent = nil
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
        }
    }

    /** What the other device plays. */
    func show(_ theirs: PlayerUiState) {
        guard remote != nil, theirs != state else { return }
        state = theirs
    }

    /** A queue from another device as it is: order, place and all. */
    func takeOver(_ songs: [Song], karousel: [Bool], index: Int, positionMs: Int64, play: Bool, source: String, repeats: RepeatMode) {
        guard !songs.isEmpty else { return }
        station = nil
        self.source = source
        if !play { setPlaying(false) }
        if engine.shuffle { engine.setShuffle(false) }
        engine.setRepeat(repeats)
        let items = zip(songs, karousel).map { engine.newItem($0.0, karousel: $0.1) }
        engine.setQueue(items, startIndex: min(max(0, index), items.count - 1), startPositionMs: positionMs)
        guard play else { return }
        engine.prepare()
        setPlaying(true)
    }

    /** Takes the songs of `visit` out of the queue: it is over, and so is what plays of it. */
    func dropVisit(_ visit: String) {
        guard engine.queue.contains(where: { $0.song.kultrVisit?.visit == visit }) else { return }
        if engine.currentItem?.song.kultrVisit?.visit == visit { setPlaying(false) }
        // The later ones first, so nothing else begins in between.
        var end = engine.queue.count
        while end > 0 {
            var start = end
            while start > 0, engine.queue[start - 1].song.kultrVisit?.visit == visit { start -= 1 }
            if start < end { engine.removeRange(start, end) }
            end = start - 1
        }
    }

    /** Waits until music that was just started is heard. False when it isn't after a while. */
    func settled() async -> Bool {
        for _ in 0..<200 {
            if !engine.playWhenReady || engine.queue.isEmpty { return false }
            if engine.status == .ready { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }

    func setVolume(_ percent: Double) {
        volume = min(100, max(0, percent))
        // Ears hear steps, not amplitudes: half way down the slider sounds like half.
        let share = volume / 100
        decks.forEach { $0.setMaster(Float(share * share)) }
        graph.devices.playerChanged()
    }

    // ---------------------------------------------------------- ticking --

    /**
     * Keeps the tick running at the interval the engine wants. A timer already
     * waiting at that interval is left alone: restarting it on every state
     * change meant that a flood of changes kept it from ever firing, and with
     * it the silence watch and the playback log's heartbeat.
     */
    private func scheduleTick() {
        var interval = engine.tickIntervalMs()
        if interval == 0 && sleepTimer?.endsAt != nil && engine.playWhenReady { interval = 1_000 }
        if interval == 0 && engine.playWhenReady { interval = 1_000 }
        if interval > 0, let timer, timer.isValid, tickInterval == interval { return }
        timer?.invalidate()
        timer = nil
        tickInterval = interval
        guard interval > 0 else { return }
        let next = Timer(timeInterval: Double(interval) / 1000, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.onTick()
                self?.scheduleTick()
            }
        }
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    private func onTick() {
        let now = self.now()
        let delta = lastTickAt == 0 ? 0 : now - lastTickAt
        lastTickAt = now
        engine.tick()
        guardSilence()
        if engine.playWhenReady && engine.status == .ready {
            tracker.advance(delta, durationMs: engine.durationMs, positionMs: engine.positionMs)
        }
        checkWindDown()
        if let ends = sleepTimer?.endsAt, Date() >= ends {
            PlaybackLog.note("Sleep timer finished: pausing")
            sleepTimer = nil
            windingDown = false
            setPlaying(false)
            graph.messages.show("Sleep timer finished. Good night.")
        }
        if engine.playWhenReady && now - lastSavedAt > 10_000 {
            lastSavedAt = now
            saveSession()
            updateNowPlaying()
            let background = UIApplication.shared.applicationState != .active
            PlaybackLog.shared.heartbeat(playing: true, background: background)
            if background && now - lastCpuAt >= 30_000 {
                // iOS closes a background app that keeps about 80% of a core busy for a
                // minute: say where the time goes well before it gets there.
                lastCpuAt = now
                let cpu = threadTimes.sample()
                lastCpu = cpu.percent
                if cpu.percent >= 40 {
                    PlaybackLog.note("Busy in the background: \(cpu.percent)% of a core over \(cpu.seconds) s (\(cpu.busiest))")
                }
            }
            if background && now - lastReportAt >= 300_000 {
                lastReportAt = now
                PlaybackLog.note(
                    "Playing in the background, \(clock(engine.positionMs)) into “\(state.current?.title ?? "?")” · "
                        + "processor \(lastCpu)% · \(PlaybackLog.memory())"
                )
            }
        }
    }

    private func clock(_ ms: Int64) -> String {
        let seconds = max(0, ms / 1000)
        return "\(seconds / 60):" + String(format: "%02d", seconds % 60)
    }

    // ------------------------------------------------------ EngineHost --

    func now() -> Int64 {
        Int64((ProcessInfo.processInfo.systemUptime - clockStart) * 1000) + 1
    }

    func settings() -> Settings {
        var s = graph.settings.current
        // A station is an endless mix, whatever Karousel is set to.
        if station != nil { s.karousel = true }
        return s
    }

    func plan(current: Song, next: Song, context: PlanContext) async throws -> TransitionPlan {
        let s = graph.settings.current
        if !s.injektEnabled {
            return planTransition(current: current, next: next, context: context, settings: s, analysisA: nil, analysisB: nil)
        }
        // Both tracks at once, and only for as long as the track playing allows:
        // the plan has to be ready while there is time to load the next track,
        // even when iOS holds back the analysis of an app in the background.
        let left = context.durationA - context.currentTime
        let budget = min(25, max(1, left - Double(PlaybackEngine.primeLeadMs) / 1000))
        async let first = withTimeout(budget) { await self.graph.analysis.getOrAnalyse(current) }
        async let second = withTimeout(budget) { await self.graph.analysis.getOrAnalyse(next) }
        let a = await first
        let b = await second
        // Analysis can take a while; plan against where playback is now.
        var fresh = context
        fresh.currentTime = Double(engine.positionMs) / 1000
        return planTransition(current: current, next: next, context: fresh, settings: s, analysisA: a ?? nil, analysisB: b ?? nil)
    }

    func extendQueue(seeds: [Song], queued: [Song]) async throws -> [Song] {
        let picks = station != nil
            ? await stationNext(after: seeds.first, queued: queued.map(\.id), count: 8)
            : await karousel.next(seeds: seeds, queued: queued)
        guard windingDown, picks.count > 1 else { return picks }
        let known = await graph.analysis.cachedMany(picks.map(\.id))
        return calmestFirst(picks) { known[$0.id] }
    }

    /** Once a timed sleep timer is down to its last 15 minutes, put the calmest of Karousel's picks first. */
    private func checkWindDown() {
        guard let ends = sleepTimer?.endsAt, graph.settings.current.sleepWindDown else {
            windingDown = false
            return
        }
        guard !windingDown, ends.timeIntervalSinceNow <= 15 * 60 else { return }
        windingDown = true
        PlaybackLog.note("Sleep timer: winding down")
        Task { @MainActor [weak self] in
            guard let self else { return }
            let known = await self.graph.analysis.cachedMany(self.engine.queue.filter(\.karousel).map(\.song.id))
            guard self.windingDown else { return }
            self.engine.reorderKarousel { calmness(known[$0.id]) }
        }
    }

    func onStateChanged() {
        guardSilence()
        logState()
        publish()
        if let timer = sleepTimer, timer.endOfTrack, !engine.pauseAtEndOfTrack { sleepTimer = nil }
        if !engine.playWhenReady { saveSession() }
        scheduleTick()
    }

    func onTrackStarted(_ item: QueueItem, reason: TrackChangeReason) {
        tracker.start(item.song)
        // This track and the next are analysed for the plan made now; look
        // one further, so skipping ahead lands on a transition that is ready too.
        // In the background iOS holds the work back, and memory is tighter: just the next one there.
        let reach = UIApplication.shared.applicationState == .active ? 2 : 1
        let ahead = (1...reach).compactMap { step in
            engine.index + step < engine.queue.count ? engine.queue[engine.index + step].song : nil
        }
        // Analysis decodes whole tracks; while a blend has both decks playing,
        // leave the phone to them and start once it is over.
        let wait = reason == .transition ? (engine.activeTransition?.duration ?? 0) + 2 : 0
        if wait > 0 {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                guard let self else { return }
                for song in ahead { self.graph.analysis.analyseAhead(song) }
            }
        } else {
            for song in ahead { graph.analysis.analyseAhead(song) }
        }
        saveSession()
        let how: String
        switch reason {
        case .user: how = "chosen"
        case .auto: how = "next"
        case .transition: how = engine.activeTransition.map { "mixed in, \($0.label)" } ?? "mixed in"
        }
        PlaybackLog.note("Now playing “\(item.song.title)” by \(item.song.artist ?? "?") (\(how))")
    }

    func onError(_ message: String) {
        PlaybackLog.note("Error: \(message)")
        graph.messages.error(message)
    }

    func onRecovery(_ message: String) {
        PlaybackLog.note("Recovering: \(message)")
        // iOS may have let go of the audio session while it was quiet.
        activateSession()
    }

    /** One line whenever playback starts, pauses, loads or ends. */
    private func logState() {
        let summary: String
        if engine.queue.isEmpty {
            summary = "Nothing queued"
        } else if !engine.playWhenReady {
            summary = engine.status == .ended ? "Finished the queue" : "Paused"
        } else {
            switch engine.status {
            case .ready: summary = "Playing"
            case .buffering: summary = "Loading"
            case .ended: summary = "Finished the queue"
            case .idle: summary = "Stopped"
            }
        }
        guard summary != loggedState else { return }
        let wasPlaying = loggedState == "Playing" || loggedState == "Loading"
        let isPlaying = summary == "Playing" || summary == "Loading"
        loggedState = summary
        PlaybackLog.note(summary)
        if wasPlaying != isPlaying {
            PlaybackLog.shared.heartbeat(playing: isPlaying, background: UIApplication.shared.applicationState != .active)
        }
    }

    // --------------------------------------------------------- commands --

    private func setPlaying(_ playing: Bool) {
        if playing {
            activateSession()
            engine.setPlayWhenReady(true)
        } else {
            resumeAfterInterruption = false
            engine.setPlayWhenReady(false)
        }
    }

    func play(_ songs: [Song], startIndex: Int = 0, shuffle: Bool = false) {
        if let remote {
            if !songs.isEmpty { remote.start(songs, index: min(max(0, startIndex), songs.count - 1), source: "") }
            return
        }
        startQueue(songs, startIndex: startIndex, shuffle: shuffle, karousel: false)
    }

    /** Other music: whatever station was playing ends. */
    private func startQueue(_ songs: [Song], startIndex: Int = 0, shuffle: Bool = false, karousel: Bool) {
        guard !songs.isEmpty else { return }
        station = nil
        source = ""
        if engine.shuffle != shuffle { engine.setShuffle(shuffle) }
        engine.setQueue(engine.newItems(songs, karousel: karousel), startIndex: min(max(0, startIndex), songs.count - 1), startPositionMs: 0)
        engine.prepare()
        setPlaying(true)
    }

    func playNext(_ songs: [Song]) {
        add(songs, at: engine.index + 1, next: true, songs.count == 1 ? "“\(songs[0].title)” plays next" : "\(songs.count) tracks play next")
    }

    func enqueue(_ songs: [Song]) {
        add(songs, at: engine.queue.count, next: false, songs.count == 1 ? "Added “\(songs[0].title)” to the queue" : "Added \(songs.count) tracks to the queue")
    }

    /** Into the queue at [index]; into an empty queue, playing. */
    private func add(_ songs: [Song], at index: Int, next: Bool, _ message: String) {
        guard !songs.isEmpty else { return }
        if let remote {
            remote.add(songs, next: next)
        } else if engine.queue.isEmpty {
            play(songs)
        } else {
            engine.addItems(at: index, engine.newItems(songs))
        }
        graph.messages.show(message)
    }

    func toggle() {
        if let remote {
            remote.toggle()
        } else if engine.queue.isEmpty {
            resume()
        } else if engine.status == .ended {
            engine.seekTo(0, positionMs: 0, manual: false)
            setPlaying(true)
        } else if engine.playWhenReady && silenceExpired && !engine.isAudible {
            // Supposed to be playing, but silent so long that iOS put Kultr to
            // sleep: the button means play, not pause.
            activateSession()
            engine.revive()
        } else if engine.playWhenReady {
            setPlaying(false)
        } else {
            engine.prepare()
            setPlaying(true)
        }
    }

    /**
     * Play. With nothing loaded (after the app was closed, from headphones or
     * Control Center), pick up the last queue where it stopped.
     */
    func resume() {
        if let remote {
            remote.resume()
            return
        }
        if engine.queue.isEmpty && !loadSavedSession() { return }
        engine.prepare()
        if engine.playWhenReady {
            // Already supposed to be playing: if nothing is heard, the track is stuck.
            activateSession()
            engine.revive()
            return
        }
        setPlaying(true)
    }

    func pause() {
        if let remote { remote.pause() } else { setPlaying(false) }
    }

    func next() {
        if let remote {
            remote.next()
            return
        }
        guard !engine.queue.isEmpty else { return }
        if engine.index + 1 < engine.queue.count {
            engine.seekTo(engine.index + 1, positionMs: 0)
        } else if engine.repeatMode == .all {
            engine.seekTo(0, positionMs: 0)
        }
    }

    /** Fade into the next track now, over the whole crossfade, instead of skipping. False when there is no next track. */
    @discardableResult
    func mixNow() -> Bool {
        if let remote {
            guard state.index + 1 < state.queue.count || state.repeatMode == .all else { return false }
            remote.mix()
            return true
        }
        let hasNext = engine.index + 1 < engine.queue.count || (engine.repeatMode == .all && !engine.queue.isEmpty)
        guard hasNext else { return false }
        engine.mixNow()
        return true
    }

    func previous() {
        if let remote {
            remote.previous()
            return
        }
        guard !engine.queue.isEmpty else { return }
        let hasPrevious = engine.index > 0 || engine.repeatMode == .all
        if engine.positionMs <= 3_000 && hasPrevious {
            engine.seekTo(engine.index > 0 ? engine.index - 1 : engine.queue.count - 1, positionMs: 0)
        } else {
            engine.seekTo(engine.index, positionMs: 0)
        }
    }

    func seekTo(_ positionMs: Int64) {
        if let remote { remote.seek(positionMs) } else { engine.seekTo(engine.index, positionMs: positionMs) }
    }

    func jumpTo(_ index: Int) {
        if let remote {
            remote.jump(index)
            return
        }
        engine.seekTo(index, positionMs: 0)
        setPlaying(true)
    }

    func move(_ from: Int, _ to: Int) {
        if let remote { remote.move(from, to) } else { engine.moveRange(from, from + 1, newIndex: to) }
    }

    func remove(_ index: Int) {
        if let remote { remote.remove(index) } else { engine.removeRange(index, index + 1) }
    }

    /** Drop everything after the current track. */
    func clearUpcoming() {
        if let remote {
            remote.clearUpcoming()
            return
        }
        let start = engine.index + 1
        if start < engine.queue.count { engine.removeRange(start, engine.queue.count) }
    }

    var shuffleMode: ShuffleMode {
        if state.karousel { return .karousel }
        return state.shuffle ? .shuffle : .off
    }

    /**
     * The shuffle button: off → shuffle → Karousel → off. Karousel keeps shuffle
     * as it was and turns repeat off, since a repeating queue never runs out.
     */
    @discardableResult
    func cycleShuffle() -> ShuffleMode {
        if let remote { return remote.cycleShuffle() }
        let next: ShuffleMode
        switch shuffleMode {
        case .off: next = .shuffle
        case .shuffle: next = .karousel
        case .karousel: next = .off
        }
        switch next {
        case .shuffle:
            engine.setShuffle(true)
        case .karousel:
            if engine.repeatMode != .off { engine.setRepeat(.off) }
            graph.settings.update { $0.karousel = true }
        case .off:
            graph.settings.update { $0.karousel = false }
            engine.setShuffle(false)
        }
        return next
    }

    func cycleRepeat() {
        if let remote {
            remote.cycleRepeat()
            return
        }
        switch engine.repeatMode {
        case .off: engine.setRepeat(.all)
        case .all: engine.setRepeat(.one)
        case .one: engine.setRepeat(.off)
        }
    }

    /** This iPhone's own music, whatever the screens show. */
    func stop() {
        station = nil
        setPlaying(false)
        engine.removeRange(0, engine.queue.count)
    }

    // --------------------------------------------------------- stations --

    /** Start [station]: a track that fits, then a mix that keeps to its rules. False when nothing fits yet. */
    @discardableResult
    func playStation(_ station: Station) async -> Bool {
        let pool = await graph.stations.pool(station)
        guard let first = pool.filter({ $0.1 != nil }).randomElement() ?? pool.randomElement() else {
            graph.messages.show(Self.emptyStation(station))
            return false
        }
        stationPool = pool
        if let remote {
            // A station lives here; the other device gets a good stretch of it.
            let mix = await stationNext(after: first.0, queued: [first.0.id], count: 40, known: first.1)
            remote.start([first.0] + mix, index: 0, source: station.name)
            graph.messages.show("Station: \(station.name)")
            return true
        }
        let picks = await stationNext(after: first.0, queued: [first.0.id], count: 4, known: first.1)
        startQueue([first.0] + picks, karousel: true)
        self.station = station
        scheduleWidgetUpdate()
        if engine.repeatMode != .off { engine.setRepeat(.off) }
        graph.messages.show("Station: \(station.name)")
        return true
    }

    /**
     * Turn to [station] while one is playing: what the old one lined up goes,
     * the new one's picks come next, and Kultr mixes into them right away.
     */
    func switchStation(_ station: Station) async {
        guard remote == nil, self.station != nil, let current = engine.currentItem else {
            await playStation(station)
            return
        }
        let pool = await graph.stations.pool(station)
        guard !pool.isEmpty else {
            graph.messages.show(Self.emptyStation(station))
            return
        }
        self.station = station
        stationPool = pool
        let picks = await stationNext(after: current.song, queued: [current.song.id], count: 6)
        guard !picks.isEmpty, self.station == station else { return }
        // Karousel's upcoming songs belong to the old station; what you queued yourself stays.
        var at = engine.queue.count - 1
        while at > engine.index {
            if engine.queue[at].karousel { engine.removeRange(at, at + 1) }
            at -= 1
        }
        engine.addItems(at: engine.index + 1, engine.newItems(picks, karousel: true))
        mixNow()
        scheduleWidgetUpdate()
        graph.messages.show("Station: \(station.name)")
    }

    /** End the station; the music plays on to the end of the queue as usual. */
    func endStation() {
        guard station != nil else { return }
        station = nil
        scheduleWidgetUpdate()
        if !graph.settings.current.karousel { engine.onKarouselChanged(false) }
    }

    /** The station's next [count] songs, mixing well out of [seed]; [known] is its analysis when that has been read already. */
    private func stationNext(after seed: Song?, queued: [String], count: Int, known: TrackAnalysis?? = nil) async -> [Song] {
        let seedAnalysis: TrackAnalysis?
        if let known {
            seedAnalysis = known
        } else if let seed {
            seedAnalysis = await graph.analysis.cached(seed.id)
        } else {
            seedAnalysis = nil
        }
        let recent = Set(await graph.library.songIdsPlayedSince(Format.nowMs() - 3 * 60 * 60 * 1000))
        var random = SystemRandomNumberGenerator()
        return stationPicks(pool: stationPool, seed: seedAnalysis, exclude: recent, queued: Set(queued), count: count, random: &random)
    }

    private static func emptyStation(_ station: Station) -> String {
        station.needsAnalysis
            ? "Nothing fits “\(station.name)” yet. It needs InjeKt's analysis: open Sync and tap Analyse missing."
            : "Nothing in your library fits “\(station.name)”."
    }

    // ------------------------------------------------------ sleep timer --

    func setSleepTimer(minutes: Int) {
        guard remote == nil else { return }
        engine.pauseAtEndOfTrack = false
        sleepTimer = SleepTimer(endsAt: Date().addingTimeInterval(Double(minutes) * 60), endOfTrack: false)
        windingDown = false
        checkWindDown()
        scheduleTick()
    }

    func sleepAtEndOfTrack() {
        guard remote == nil else { return }
        sleepTimer = SleepTimer(endsAt: nil, endOfTrack: true)
        engine.pauseAtEndOfTrack = true
    }

    func clearSleepTimer() {
        sleepTimer = nil
        windingDown = false
        engine.pauseAtEndOfTrack = false
    }

    // ------------------------------------------------- background time --

    /**
     * iOS keeps an app running in the background only while it makes sound.
     * Between two songs, or while a stream buffers, nothing plays for a
     * moment, and iOS may suspend Kultr right then, so the music never comes
     * back. While playback is wanted but silent, background time bridges the gap.
     */
    private func guardSilence() {
        let status = engine.status
        let wanted = engine.playWhenReady && status != .idle && status != .ended
        if wanted && !engine.isAudible {
            guard silenceTask == .invalid, !silenceExpired else { return }
            silenceStartedAt = now()
            silenceTask = UIApplication.shared.beginBackgroundTask(withName: "kultr.between-tracks") { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    PlaybackLog.note("Quiet too long in the background; iOS may now suspend Kultr · \(self.decks.map { $0.diagnosis }.joined(separator: " · "))")
                    self.silenceExpired = true
                    self.endSilenceGuard()
                }
            }
        } else {
            if silenceTask != .invalid || silenceExpired, engine.isAudible, now() - silenceStartedAt > 3_000 {
                PlaybackLog.note("Sound again after \((now() - silenceStartedAt) / 1000) s of quiet")
            }
            silenceExpired = false
            endSilenceGuard()
        }
    }

    private func endSilenceGuard() {
        guard silenceTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(silenceTask)
        silenceTask = .invalid
    }

    // ---------------------------------------------------- audio session --

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, policy: .longFormAudio)
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] note in
            let info = note.userInfo
            MainActor.assumeIsolated { self?.handleInterruption(info) }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { [weak self] note in
            let info = note.userInfo
            MainActor.assumeIsolated { self?.handleRouteChange(info) }
        }
        center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleMediaReset() }
        }
    }

    /**
     * iOS restarted its audio system. The session's settings are gone and the
     * players are dead: set the session up again, make new players, and put
     * the track back where it was, playing if it was playing.
     */
    private func handleMediaReset() {
        guard engine != nil else { return }
        let wasPlaying = engine.playWhenReady
        PlaybackLog.note("Starting the players over after iOS restarted its audio system\(wasPlaying ? "; playing on" : "")")
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
        if !engine.queue.isEmpty { engine.stop() }
        decks.forEach { $0.replacePlayer() }
        guard !engine.queue.isEmpty else { return }
        engine.prepare()
        if wasPlaying {
            activateSession()
            if !engine.playWhenReady { engine.setPlayWhenReady(true) }
        }
    }

    private func activateSession() {
        graph.awake.stop()
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    private func handleInterruption(_ info: [AnyHashable: Any]?) {
        guard let raw = info?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw)
        else { return }
        // Told late that the session was interrupted while Kultr was suspended:
        // nothing is interrupting now, so it must not pause what is playing.
        if type == .began, let reason = info?[AVAudioSessionInterruptionReasonKey] as? UInt,
           AVAudioSession.InterruptionReason(rawValue: reason) == .appWasSuspended {
            PlaybackLog.note("iOS had suspended Kultr (its audio was quiet in the background)")
            return
        }
        switch type {
        case .began:
            let reason = (info?[AVAudioSessionInterruptionReasonKey] as? UInt).map { "reason \($0)" } ?? "a call, an alarm or another app"
            PlaybackLog.note("Interrupted (\(reason))\(engine.playWhenReady ? "; pausing until it ends" : "")")
            if engine.playWhenReady {
                engine.setPlayWhenReady(false)
                resumeAfterInterruption = true
            }
        case .ended:
            let options = (info?[AVAudioSessionInterruptionOptionKey] as? UInt).map { AVAudioSession.InterruptionOptions(rawValue: $0) } ?? []
            PlaybackLog.note("Interruption over\(options.contains(.shouldResume) ? "" : "; iOS says not to resume by itself")")
            if resumeAfterInterruption && options.contains(.shouldResume) {
                resumeAfterInterruption = false
                activateSession()
                engine.setPlayWhenReady(true)
            }
        @unknown default:
            break
        }
    }

    /** Headphones unplugged (or a Bluetooth speaker gone): pause, like every music app. */
    private func handleRouteChange(_ info: [AnyHashable: Any]?) {
        guard let raw = info?[AVAudioSessionRouteChangeReasonKey] as? UInt else { return }
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map { $0.portName }.joined(separator: ", ")
        PlaybackLog.note("Audio now goes to \(outputs.isEmpty ? "nothing" : outputs) (route change \(raw))")
        guard AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
        if engine.playWhenReady {
            PlaybackLog.note("Headphones or speaker gone: pausing")
            setPlaying(false)
        }
    }

    // --------------------------------------------------- lock screen etc --

    /**
     * For buttons outside Kultr (the widget, headphones, Control Center):
     * with Kultr on screen they do what its own buttons do. Otherwise they
     * mean this iPhone's music, since iOS may not let Kultr reach the other
     * device from the background.
     */
    func fromOutside() -> PlayerController? {
        if remote != nil && UIApplication.shared.applicationState != .active { graph.devices.letGo() }
        return self
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            PlaybackLog.note("Play from the Lock Screen, Control Center or headphones")
            MainActor.assumeIsolated { self?.fromOutside()?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            PlaybackLog.note("Pause from the Lock Screen, Control Center or headphones")
            MainActor.assumeIsolated { self?.fromOutside()?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            PlaybackLog.note("Play/pause from the Lock Screen, Control Center or headphones")
            MainActor.assumeIsolated { self?.fromOutside()?.toggle() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.fromOutside()?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.fromOutside()?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let ms = Int64(event.positionTime * 1000)
            MainActor.assumeIsolated { self?.fromOutside()?.seekTo(ms) }
            return .success
        }
        // Like, shuffle and repeat, wherever iOS offers them: CarPlay, Apple
        // Watch, Siri. iOS has no room for an app's own buttons beside the
        // Lock Screen's controls.
        center.likeCommand.localizedTitle = "Like"
        center.likeCommand.localizedShortTitle = "Like"
        center.likeCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.toggleLikeFromRemote() }
            return .success
        }
        center.changeShuffleModeCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
            let on = event.shuffleType != .off
            MainActor.assumeIsolated { self?.fromOutside()?.setShuffleFromRemote(on) }
            return .success
        }
        center.changeRepeatModeCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            let mode: RepeatMode
            switch event.repeatType {
            case .one: mode = .one
            case .all: mode = .all
            default: mode = .off
            }
            MainActor.assumeIsolated { self?.fromOutside()?.setRepeatFromRemote(mode) }
            return .success
        }
    }

    /** Like from CarPlay, Apple Watch or Siri: the song playing, or take the like back. */
    private func toggleLikeFromRemote() {
        guard let song = state.current, !song.isForeign else { return }
        graph.actions.setFavourite(song, !graph.ui.isStarred(song))
        updateNowPlaying()
    }

    private func setShuffleFromRemote(_ on: Bool) {
        if !on && graph.settings.current.karousel { graph.settings.update { $0.karousel = false } }
        engine.setShuffle(on)
        updateNowPlaying()
    }

    private func setRepeatFromRemote(_ mode: RepeatMode) {
        engine.setRepeat(mode)
        updateNowPlaying()
    }

    /** What iOS shows for like, shuffle and repeat, kept in step with the player. */
    private func updateRemoteModes(_ song: Song) {
        let center = MPRemoteCommandCenter.shared()
        center.likeCommand.isEnabled = !song.isForeign
        center.likeCommand.isActive = graph.ui.isStarred(song)
        center.changeShuffleModeCommand.currentShuffleType = engine.shuffle ? .items : .off
        switch engine.repeatMode {
        case .off: center.changeRepeatModeCommand.currentRepeatType = .off
        case .all: center.changeRepeatModeCommand.currentRepeatType = .all
        case .one: center.changeRepeatModeCommand.currentRepeatType = .one
        }
    }

    /**
     * The cover handed to the Lock Screen and Control Center. iOS can show it
     * full screen behind the Lock Screen (tap the cover there to switch), so it
     * is sent large enough to stay sharp at that size.
     */
    private static let lockScreenCoverPixels = 1600

    private func updateNowPlaying() {
        guard remote == nil else { return }
        let center = MPNowPlayingInfoCenter.default()
        guard let song = state.current else {
            if nowPlayingSent != nil || center.nowPlayingInfo != nil {
                nowPlayingSent = nil
                center.nowPlayingInfo = nil
                center.playbackState = .stopped
            }
            return
        }
        let key = song.artworkId
        if key != artworkKey {
            artworkKey = key
            artwork = nil
            if let url = coverURL(key, Self.lockScreenCoverPixels, client: graph.auth.client) {
                Task { [weak self] in
                    guard let image = await ImageLoader.shared.largeImage(url, pixelSize: Self.lockScreenCoverPixels),
                          let self, self.artworkKey == key
                    else { return }
                    self.artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                    self.updateNowPlaying()
                }
            }
        }
        // Only when something changed: the song, its details, playing or not,
        // the like, shuffle and repeat, or a position that is not where the
        // last one would have run to by now (a seek). Each update goes to iOS's
        // media service, and Kultr is asked for one on every player change.
        let rate = state.isPlaying ? 1.0 : 0.0
        let elapsed = Double(engine.positionMs) / 1000
        let signature = [
            song.id, song.title, song.artist ?? "", song.album ?? "", "\(state.durationMs)", "\(rate)", "\(artwork != nil)",
            "\(graph.ui.isStarred(song))", "\(engine.shuffle)", "\(engine.repeatMode)",
        ].joined(separator: "|")
        let at = now()
        if let sent = nowPlayingSent, sent.signature == signature {
            let expected = sent.elapsed + Double(at - sent.at) / 1000 * sent.rate
            if abs(expected - elapsed) < 1.5 { return }
        }
        nowPlayingSent = (signature, elapsed, rate, at)
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: rate,
            MPNowPlayingInfoPropertyIsLiveStream: song.isRadio,
        ]
        if let artist = song.artist { info[MPMediaItemPropertyArtist] = artist }
        if let album = song.album, !song.isRadio { info[MPMediaItemPropertyAlbumTitle] = album }
        if state.durationMs > 0 { info[MPMediaItemPropertyPlaybackDuration] = Double(state.durationMs) / 1000 }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        updateRemoteModes(song)
        center.nowPlayingInfo = info
        center.playbackState = state.isPlaying ? .playing : .paused
        NowPlayingLink.claim()
    }
}
