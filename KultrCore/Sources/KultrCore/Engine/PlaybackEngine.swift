import Foundation

enum RepeatMode: String, Codable, Hashable {
    case off, all, one
}

/** What the outside world sees. */
enum EngineStatus: Hashable {
    case idle, buffering, ready, ended
}

enum TrackChangeReason: Hashable {
    /** Something asked for this track: a new queue, a skip, a tap in the queue. */
    case user
    /** The previous track finished (or failed) and playback moved on. */
    case auto
    /** An overlapping transition (crossfade, InjeKt) brought this track in. */
    case transition
}

/** Everything the engine needs from the platform. */
@MainActor
protocol EngineHost: AnyObject {
    /** Monotonic clock, in milliseconds. */
    func now() -> Int64

    func settings() -> Settings

    /** Plan the hand-over from [current] to [next]. May analyse both tracks. */
    func plan(current: Song, next: Song, context: PlanContext) async throws -> TransitionPlan

    /**
     * The queue is running out and Karousel is on: return tracks like [seeds]
     * (what has been playing, the current track first) to keep going with, or
     * nothing. [queued] is the whole queue, so none of it comes back.
     */
    func extendQueue(seeds: [Song], queued: [Song]) async throws -> [Song]

    /** Anything visible changed: queue, index, status, plan. */
    func onStateChanged()

    func onTrackStarted(_ item: QueueItem, reason: TrackChangeReason)

    func onError(_ message: String)

    /** Playback had gone quiet when it should not have, and the engine stepped in. */
    func onRecovery(_ message: String)
}

extension EngineHost {
    func onRecovery(_ message: String) {}
}

private func ms(_ seconds: Double) -> Int64 {
    guard seconds.isFinite else { return 0 }
    return Int64((seconds * 1000).rounded())
}

/**
 * Kultr's two-deck playback engine.
 *
 * Whenever crossfade or InjeKt is active, the next track is loaded on the idle
 * deck and both play at once for the length of the transition, each through
 * its own gain, low-shelf and high-pass, so basslines can be swapped and the
 * outgoing track swept out the way a DJ would. Gapless hand-overs are left to
 * the deck itself, which can join two files seamlessly.
 *
 * Single-threaded: every call, including [tick], happens on the main actor.
 * The platform calls [tick] on a timer — see [tickIntervalMs].
 */
@MainActor
final class PlaybackEngine: DeckListener {
    /**
     * How long before a hand-over the next track's audio is loaded. The
     * hand-over itself is planned as soon as the current track starts.
     */
    static let primeLeadMs: Int64 = 30_000
    /**
     * A plan still not made this close to the end (analysis can be slow,
     * above all while iOS holds back an app in the background) gives way to
     * a plain one, so the next track is loaded in time and never starts in
     * silence after this one stops.
     */
    static let planDeadlineMs: Int64 = 15_000
    /** Lengths that differ by less than this are the same (the server rounds to whole seconds). */
    static let lengthSlackMs: Int64 = 2_000
    static let incomingStartTimeoutMs: Int64 = 5_000
    /**
     * Playing, but nothing heard for this long: the player may have been
     * stopped from outside (iOS does that to apps in the background), so it
     * is told to play again.
     */
    static let nudgeAfterMs: Int64 = 4_000
    /**
     * Still nothing, with the track loaded and ready: load it again where it
     * was. Both happen well within the half minute iOS gives a quiet app in
     * the background before suspending it, when the music could not come back.
     */
    static let reloadAfterMs: Int64 = 12_000
    /** Still nothing after that: once more, before iOS's half minute is up. */
    static let secondReloadAfterMs: Int64 = 21_000
    /**
     * A track that fails after it has been playing (the connection dropped,
     * the phone moved from Wi-Fi to mobile data) is tried again where it was
     * this many times before the engine moves on to the next one.
     */
    static let sameTrackRetries = 2
    /** A Karousel search that found nothing is tried again this much later, while the last track plays. */
    static let karouselRetryMs: Int64 = 15_000
    static let bassCutDb = -26.0
    static let sweepFromHz = 20.0
    static let sweepToHz = 2400.0
    private static let maxErrorStreak = 4

    /** How long to wait before skipping a track that failed. */
    var errorSkipDelayMs: Int64 = 1_500

    private let decks: [Deck]
    private unowned let host: EngineHost
    private var activeSlot = 0
    private var active: Deck { decks[activeSlot] }
    private var idle: Deck { decks[1 - activeSlot] }

    /** Fade level (0..1) per deck, before ReplayGain. */
    private var fades: [Float] = [1, 0]

    /**
     * The speed each deck was last set to. A deck's speed is only ever set
     * before it starts: a blend matches the incoming track's tempo, and it
     * keeps that tempo to the end. AVPlayer rebuffers, and so stutters, on
     * every speed change.
     */
    private var rates: [Float] = [1, 1]

    private(set) var queue: [QueueItem] = []
    private var unshuffled: [QueueItem]?

    /** Index of the current item in [queue], or -1 when the queue is empty. */
    private(set) var index = -1
    private(set) var playWhenReady = false
    private(set) var repeatMode: RepeatMode = .off
    private(set) var shuffle = false

    /** True once the last item finished and nothing followed. */
    private(set) var ended = false

    /** Nothing is loaded (fresh start, or after [stop]). */
    private(set) var stopped = true
    private(set) var lastError: String?

    /** Pause when the current track ends instead of moving on (sleep timer). */
    var pauseAtEndOfTrack = false {
        didSet { if pauseAtEndOfTrack { clearPending() } }
    }

    private var stoppedPositionMs: Int64 = 0
    private var nextUid: Int64 = 1

    /** On [clock], since when playback has been wanted but silent; -1 while it is heard. */
    private var silentSince: Int64 = -1
    /** What has been tried about the current silence: 1 asked to play, 2 reloaded. */
    private var silenceStep = 0

    // ---------------------------------------------------------- transitions --

    private final class Pending {
        let item: QueueItem
        let plan: TransitionPlan
        /** The outgoing track's length the plan was made for. */
        let plannedForMs: Int64
        /** Whether the next track's audio has been loaded for it yet (see [primeLeadMs]). */
        var primed = false
        init(item: QueueItem, plan: TransitionPlan, plannedForMs: Int64) {
            self.item = item
            self.plan = plan
            self.plannedForMs = plannedForMs
        }
    }

    private final class Crossing {
        let plan: TransitionPlan
        let from: Deck
        let to: Deck
        let requestedAt: Int64
        let durationMs: Int64
        let fromLevel: Float
        /** Engine clock when the incoming deck actually started; -1 while waiting. */
        var startedAt: Int64 = -1

        init(plan: TransitionPlan, from: Deck, to: Deck, requestedAt: Int64, durationMs: Int64, fromLevel: Float) {
            self.plan = plan
            self.from = from
            self.to = to
            self.requestedAt = requestedAt
            self.durationMs = durationMs
            self.fromLevel = fromLevel
        }
    }

    private var pending: Pending?
    private var preparedFor: Int64?
    private var planTask: Task<Void, Never>?
    private var crossing: Crossing?
    private var errorStreak = 0
    /** The track last heard, and how far into it: where to pick it up again if it stalls or fails. */
    private var heard: (uid: Int64, positionMs: Int64)?
    /** How often the track in [heard] has been loaded again after failing. */
    private var retried: (uid: Int64, count: Int)?
    /** Karousel's search for more music, in flight; whoever needs more music waits on this one. */
    private var extendTask: Task<Bool, Never>?
    private var extendGeneration = 0
    /** On [clock], when a Karousel search that found nothing may be tried again. */
    private var extendRetryAt: Int64 = 0

    /** The plan for the track playing now, with the uid of the track it leads out of. */
    private(set) var lastPlan: (uid: Int64, plan: TransitionPlan)?

    /** The transition that is audible right now, if any. */
    var activeTransition: TransitionPlan? { crossing?.plan }

    /** The plan that will take the current track out, if one is ready. */
    var currentPlan: TransitionPlan? {
        guard let lastPlan, lastPlan.uid == currentItem?.uid else { return nil }
        return lastPlan.plan
    }

    /**
     * A clock that only runs while playback is wanted. Fades and ramps are
     * timed against it, so pausing halfway through a crossfade pauses the
     * crossfade too.
     */
    private var clock: Int64 = 0
    private var lastTickAt: Int64 = -1

    init(deckA: Deck, deckB: Deck, host: EngineHost) {
        decks = [deckA, deckB]
        self.host = host
        deckA.setListener(self)
        deckB.setListener(self)
    }

    // ------------------------------------------------------------ accessors --

    var currentItem: QueueItem? {
        index >= 0 && index < queue.count ? queue[index] : nil
    }

    var status: EngineStatus {
        if queue.isEmpty || stopped { return .idle }
        if ended { return .ended }
        switch active.status {
        case .ready, .ended, .error: return .ready
        default: return .buffering
        }
    }

    var positionMs: Int64 {
        if stopped { return stoppedPositionMs }
        if ended { return max(0, durationMs) }
        return max(0, active.positionMs)
    }

    var bufferedPositionMs: Int64 {
        stopped ? stoppedPositionMs : max(active.bufferedPositionMs, positionMs)
    }

    /**
     * Length of the current item: the deck's once it has measured the file,
     * else the deck's estimate, else the server's. The player estimates some
     * files' length from their first seconds (FLAC and MP3 especially), and a
     * loud start makes that well short of the real end; the server read the
     * length from the file itself, so while the two disagree by more than a
     * rounding, the server's wins. A length that is too short showed as the
     * wrong end time and made InjeKt mix out before the song had finished.
     */
    var durationMs: Int64 {
        let server = Int64(currentItem?.song.duration ?? 0) * 1000
        guard !stopped, active.item?.uid == currentItem?.uid else { return server }
        let fromDeck = active.durationMs
        if fromDeck <= 0 { return server }
        if !active.durationIsExact && server - fromDeck > Self.lengthSlackMs { return server }
        return fromDeck
    }

    var isTransitioning: Bool { crossing != nil }

    /** Whether any deck is making sound right now. */
    var isAudible: Bool { decks.contains { $0.isPlaying } }

    func newItems(_ songs: [Song], karousel: Bool = false) -> [QueueItem] {
        songs.map { newItem($0, karousel: karousel) }
    }

    func newItem(_ song: Song, karousel: Bool = false) -> QueueItem {
        defer { nextUid += 1 }
        return QueueItem(uid: nextUid, song: song, karousel: karousel)
    }

    // ------------------------------------------------------------- transport --

    /** Replace the queue and load [startIndex] at [startPositionMs]. */
    func setQueue(_ items: [QueueItem], startIndex: Int, startPositionMs: Int64) {
        cancelTransition()
        clearPending()
        cancelExtension()
        lastError = nil
        errorStreak = 0
        if items.isEmpty {
            queue = []
            unshuffled = nil
            index = -1
            unload()
            host.onStateChanged()
            return
        }
        var list = items
        var start = min(max(startIndex, 0), items.count - 1)
        unshuffled = nil
        if shuffle {
            unshuffled = items
            let shuffled = shuffledWithCurrentFirst(items, start)
            list = shuffled.items
            start = shuffled.index
        }
        queue = list
        index = start
        ended = false
        loadCurrent(max(0, startPositionMs))
        if playWhenReady { active.play() }
        host.onTrackStarted(queue[index], reason: .user)
        host.onStateChanged()
    }

    func setPlayWhenReady(_ value: Bool) {
        if playWhenReady == value { return }
        playWhenReady = value
        if value {
            if queue.isEmpty {
                host.onStateChanged()
                return
            }
            if stopped {
                loadCurrent(stoppedPositionMs)
            } else if crossing == nil, needsReload {
                // The track failed, or was never loaded: pressing play loads it again.
                reloadCurrent()
            }
            active.play()
            if let crossing, crossing.from.item != nil { crossing.from.play() }
        } else {
            active.pause()
            crossing?.from.pause()
        }
        host.onStateChanged()
    }

    /** The active deck has nothing playable for the current track: it failed, or holds something else. */
    private var needsReload: Bool {
        guard let item = currentItem, !ended else { return false }
        return active.status == .error || active.status == .idle || active.item?.uid != item.uid
    }

    /** Where the current track was last heard, or 0. */
    private var heardPositionMs: Int64 {
        guard let heard, heard.uid == currentItem?.uid else { return 0 }
        return heard.positionMs
    }

    /** Load the current track again where it was last heard, at the tempo it had. */
    private func reloadCurrent() {
        let position = active.item?.uid == currentItem?.uid && active.status == .ready ? active.positionMs : heardPositionMs
        let rate = rates[activeSlot]
        clearPending()
        lastError = nil
        errorStreak = 0
        loadCurrent(position)
        // Steady tempo: back at the speed it was matched to, set before it starts.
        if rate != 1 { setDeckRate(active, rate) }
    }

    /**
     * Play was pressed (in the app, on the Lock Screen, on headphones) while
     * playback is already wanted but nothing is heard: the track is stuck.
     * Load it again where it was. False if there is nothing to do.
     */
    @discardableResult
    func revive() -> Bool {
        guard playWhenReady, !stopped, !ended, crossing == nil, currentItem != nil, !isAudible else { return false }
        host.onRecovery("Play pressed while nothing was heard (\(active.name): \(active.status)); loading the track again at \(heardPositionMs / 1000) s.")
        silentSince = -1
        silenceStep = 0
        reloadCurrent()
        active.play()
        host.onStateChanged()
        return true
    }

    /** Make sure something is loaded, after [stop] or on a fresh start. */
    func prepare() {
        if queue.isEmpty || !stopped { return }
        loadCurrent(stoppedPositionMs)
        if playWhenReady { active.play() }
        host.onStateChanged()
    }

    func stop() {
        stoppedPositionMs = positionMs
        cancelTransition()
        clearPending()
        unload()
        host.onStateChanged()
    }

    /** Seek to [positionMs] in the item at [targetIndex]. */
    func seekTo(_ targetIndex: Int, positionMs: Int64, manual: Bool = true) {
        if queue.isEmpty { return }
        let target = min(max(targetIndex, 0), queue.count - 1)
        let position = max(0, positionMs)
        if target == index && !ended {
            cancelTransition()
            clearPending()
            if stopped {
                stoppedPositionMs = position
            } else {
                active.seekTo(position)
            }
            host.onStateChanged()
            return
        }
        skipTo(target, position, manual: manual)
    }

    func setRepeat(_ mode: RepeatMode) {
        if repeatMode == mode { return }
        repeatMode = mode
        clearPending()
        host.onStateChanged()
    }

    func setShuffle(_ enabled: Bool) {
        if shuffle == enabled { return }
        shuffle = enabled
        if !queue.isEmpty {
            if enabled {
                unshuffled = queue
                let shuffled = shuffledWithCurrentFirst(queue, index)
                queue = shuffled.items
                index = shuffled.index
            } else if let restored = unshuffled {
                let current = currentItem
                // Anything added while shuffled that the original order does
                // not know about goes to the end rather than disappearing.
                let known = Set(restored.map { $0.uid })
                let alive = Set(queue.map { $0.uid })
                let merged = restored.filter { alive.contains($0.uid) } + queue.filter { !known.contains($0.uid) }
                queue = merged
                if let current, let at = merged.firstIndex(where: { $0.uid == current.uid }) {
                    index = at
                } else {
                    index = 0
                }
            }
        }
        if !enabled { unshuffled = nil }
        clearPending()
        host.onStateChanged()
    }

    // ------------------------------------------------------------ queue edits --

    func addItems(at: Int, _ items: [QueueItem]) {
        if items.isEmpty { return }
        if queue.isEmpty {
            setQueue(items, startIndex: 0, startPositionMs: 0)
            return
        }
        let position = min(max(at, 0), queue.count)
        queue.insert(contentsOf: items, at: position)
        if position <= index { index += items.count }
        if var original = unshuffled {
            // "Play next" while shuffled should also be next once unshuffled.
            let anchor = position == index + 1 ? currentItem?.uid : nil
            let anchorAt = anchor.flatMap { uid in original.firstIndex(where: { $0.uid == uid }) } ?? -1
            if anchorAt >= 0 {
                original.insert(contentsOf: items, at: anchorAt + 1)
            } else {
                original.append(contentsOf: items)
            }
            unshuffled = original
        }
        revalidatePending()
        host.onStateChanged()
    }

    /** Remove [from] until [to] (exclusive). Removing the current item moves on. */
    func removeRange(_ from: Int, _ to: Int) {
        if queue.isEmpty { return }
        let start = min(max(from, 0), queue.count)
        let end = min(max(to, start), queue.count)
        if start == end { return }
        let removed = Set(queue[start..<end].map { $0.uid })
        var list = queue
        list.removeSubrange(start..<end)
        unshuffled = unshuffled?.filter { !removed.contains($0.uid) }
        let currentRemoved = index >= start && index < end
        queue = list
        if list.isEmpty {
            cancelTransition()
            clearPending()
            index = -1
            unload()
            host.onStateChanged()
            return
        }
        if currentRemoved {
            cancelTransition()
            clearPending()
            index = min(start, list.count - 1)
            if start >= list.count {
                // Removed the tail including the current item: nothing follows.
                ended = true
                active.pause()
            } else {
                ended = false
                if !stopped { loadCurrent(0) }
                if playWhenReady && !stopped { active.play() }
                host.onTrackStarted(queue[index], reason: .user)
            }
        } else if index >= end {
            index -= end - start
        }
        revalidatePending()
        host.onStateChanged()
    }

    /**
     * Put Karousel's upcoming picks in a new order, lowest [score] first. The
     * next track stays put (its transition may already be planned), and songs
     * you queued yourself keep their places: only the slots Karousel filled
     * swap among themselves.
     */
    func reorderKarousel(by score: (Song) -> Double) {
        let first = index + 2
        guard index >= 0, first < queue.count else { return }
        let slots = (first..<queue.count).filter { queue[$0].karousel }
        guard slots.count > 1 else { return }
        let ordered = slots.map { queue[$0] }.enumerated()
            .map { (offset: $0.offset, item: $0.element, score: score($0.element.song)) }
            .sorted { a, b in a.score != b.score ? a.score < b.score : a.offset < b.offset }
            .map { $0.item }
        var list = queue
        for (slot, item) in zip(slots, ordered) { list[slot] = item }
        if list.map(\.uid) == queue.map(\.uid) { return }
        queue = list
        revalidatePending()
        host.onStateChanged()
    }

    /** Move [from]..[to] (exclusive) so it starts at [newIndex]. */
    func moveRange(_ from: Int, _ to: Int, newIndex: Int) {
        if queue.isEmpty { return }
        let start = min(max(from, 0), queue.count)
        let end = min(max(to, start), queue.count)
        if start == end { return }
        let current = currentItem
        var list = queue
        let moving = Array(list[start..<end])
        list.removeSubrange(start..<end)
        list.insert(contentsOf: moving, at: min(max(newIndex, 0), list.count))
        queue = list
        if let current, let at = list.firstIndex(where: { $0.uid == current.uid }) { index = at }
        revalidatePending()
        host.onStateChanged()
    }

    // --------------------------------------------------------------- Karousel --

    /**
     * Karousel was switched. Off: the songs it added that have not played yet
     * leave the queue. On: if the queue has already run out, it carries on
     * with music like it; otherwise the next plan tops the queue up.
     */
    func onKarouselChanged(_ on: Bool) {
        if !on {
            cancelExtension()
            let upcoming = Set(queue.dropFirst(index + 1).filter { $0.karousel }.map { $0.uid })
            if upcoming.isEmpty { return }
            queue = queue.filter { !upcoming.contains($0.uid) }
            unshuffled = unshuffled?.filter { !upcoming.contains($0.uid) }
            revalidatePending()
            host.onStateChanged()
            return
        }
        guard let current = currentItem else { return }
        extendRetryAt = 0
        if ended {
            continueAfterEnd(current)
        } else if peekNext() == nil {
            clearPending()
            host.onStateChanged()
        }
    }

    // --------------------------------------------------------------- settings --

    /** Re-read gains and invalidate plans after a settings change. */
    func onSettingsChanged(plansAffected: Bool) {
        applyLevel(active)
        if crossing == nil { applyLevel(idle) }
        if plansAffected { clearPending() }
    }

    func release() {
        planTask?.cancel()
        extendTask?.cancel()
        for deck in decks {
            deck.setListener(nil)
            deck.stop()
        }
    }

    // ------------------------------------------------------------------ tick --

    /** How often the platform should call [tick] right now. 0 means "no need". */
    func tickIntervalMs() -> Int64 {
        if crossing != nil { return 16 }
        if !playWhenReady || stopped || queue.isEmpty { return 0 }
        if let p = pending, p.plan.type != .gapless, p.plan.type != .cut,
           ms(p.plan.startAt) - active.positionMs < 1500 {
            return 16
        }
        return 250
    }

    func tick() {
        let now = host.now()
        if lastTickAt >= 0 && playWhenReady { clock += min(1000, max(0, now - lastTickAt)) }
        lastTickAt = now

        runTransition()
        watchSilence()

        if stopped || queue.isEmpty || !playWhenReady || crossing != nil { return }
        let deck = active
        guard let item = currentItem else { return }
        if deck.item?.uid != item.uid || deck.status != .ready { return }
        keepGoing(item)

        let position = deck.positionMs
        if deck.isPlaying { heard = (item.uid, position) }

        let duration = durationMs
        if duration <= 0 { return }
        if let p = pending, !p.primed, p.plannedForMs > 0, abs(duration - p.plannedForMs) > Self.lengthSlackMs,
           duration - position > Self.planDeadlineMs {
            // The track turned out to be another length than the plan was made
            // for (the file has been measured now): plan the hand-over again.
            clearPending()
            return
        }
        if let p = pending {
            if !p.primed {
                if dueMs(p, duration) - position > Self.primeLeadMs { return }
                prime(p)
            }
            if p.plan.type == .gapless || p.plan.type == .cut { return }
            if position >= min(ms(p.plan.startAt), duration - 50) { executeTransition(p) }
        } else if preparedFor != item.uid && !pauseAtEndOfTrack {
            // Plan as soon as the track plays: the planner then has the whole
            // track to choose a mix-out point from, and the plan shows at once.
            prepareNext()
        } else if !pauseAtEndOfTrack && duration - position <= Self.planDeadlineMs, let next = peekNext() {
            // Still planning this close to the end: don't wait any longer.
            planTask?.cancel()
            planTask = nil
            setPending(next, fallbackPlan(Double(duration) / 1000), plannedForMs: duration)
        }
    }

    /** Where in the current track the hand-over in [p] happens. */
    private func dueMs(_ p: Pending, _ duration: Int64) -> Int64 {
        switch p.plan.type {
        case .gapless, .cut: return duration
        default: return min(ms(p.plan.startAt), duration - 50)
        }
    }

    /**
     * Playback is wanted but nothing has been heard for a while. Loading and
     * buffering are quiet too, so first the player is only told to play
     * (which changes nothing while it waits for data); only a track that is
     * loaded, ready and still silent is loaded again.
     */
    /**
     * A silent track may be loaded again when it is ready and still makes no
     * sound, or when it was playing and then ran dry (a stream that stalled
     * without failing waits for ever otherwise). A track still loading for
     * the first time is left to it.
     */
    private var canReloadSilent: Bool {
        if active.status == .ready { return true }
        return active.status == .buffering && heard?.uid == currentItem?.uid
    }

    private func watchSilence() {
        let wanted = playWhenReady && !stopped && !ended && currentItem != nil
        if !wanted || isAudible {
            silentSince = -1
            silenceStep = 0
            return
        }
        if silentSince < 0 {
            silentSince = clock
            return
        }
        let silent = clock - silentSince
        if silenceStep == 0 && silent >= Self.nudgeAfterMs {
            silenceStep = 1
            host.onRecovery("Silent for \(silent / 1000) s while playing (\(active.name): \(active.status)); asked it to play again.")
            active.play()
            if let crossing, crossing.from.item != nil { crossing.from.play() }
        } else if crossing == nil, canReloadSilent,
                  (silenceStep == 1 && silent >= Self.reloadAfterMs) || (silenceStep == 2 && silent >= Self.secondReloadAfterMs) {
            silenceStep += 1
            let position = active.status == .ready ? active.positionMs : heardPositionMs
            host.onRecovery("Still silent after \(silent / 1000) s (\(active.name): \(active.status)); loading the track again at \(position / 1000) s.")
            reloadCurrent()
            active.play()
            host.onStateChanged()
        }
    }

    private func runTransition() {
        guard let tr = crossing else { return }
        if tr.startedAt < 0 {
            // Wait for the incoming deck to actually make sound before the fade
            // clock starts, so a slow start never fades in silence.
            if !tr.to.isPlaying && clock - tr.requestedAt <= Self.incomingStartTimeoutMs { return }
            tr.startedAt = clock
        }
        let plan = tr.plan
        let t = tr.durationMs > 0 ? Double(clock - tr.startedAt) / Double(tr.durationMs) : 1
        if t >= 1 {
            finishTransition()
            return
        }
        let fromFade = Double(tr.fromLevel) * curveValue(plan.curve, t, rising: false)
        let toFade = curveValue(plan.curve, t, rising: true)
        setFade(tr.from, Float(fromFade))
        setFade(tr.to, Float(toFade))
        if plan.bassSwap {
            // Drop the outgoing bass early, bring the incoming bass in late, so
            // the two kick drums never fight.
            tr.from.setBassDb(Float(Self.bassCutDb * min(1, t / 0.55)))
            tr.to.setBassDb(Float(Self.bassCutDb * (1 - max(0, (t - 0.35) / 0.65))))
        }
        if plan.sweep {
            tr.from.setSweepHz(Float(Self.sweepFromHz * pow(Self.sweepToHz / Self.sweepFromHz, t)))
        }
    }

    private func finishTransition() {
        cancelTransition()
        host.onStateChanged()
    }

    // --------------------------------------------------------------- planning --

    private func nextIndexAfter(_ current: Int) -> Int? {
        if queue.isEmpty { return nil }
        if repeatMode == .one { return current }
        if current + 1 < queue.count { return current + 1 }
        if repeatMode == .all { return 0 }
        return nil
    }

    private func peekNext() -> QueueItem? {
        nextIndexAfter(index).map { queue[$0] }
    }

    private func prepareNext() {
        guard let current = currentItem else { return }
        preparedFor = current.uid
        planTask?.cancel()
        planTask = Task { [weak self] in
            guard let self else { return }
            // The last track: nothing to plan until Karousel adds more (see [keepGoing]), which plans again.
            guard !Task.isCancelled, let next = self.peekNext(), self.currentItem?.uid == current.uid else { return }
            let context = PlanContext(
                durationA: Double(self.durationMs) / 1000,
                currentTime: Double(self.active.positionMs) / 1000,
                outgoingRate: Double(self.rates[self.activeSlot])
            )
            var plan: TransitionPlan
            do {
                plan = try await self.host.plan(current: current.song, next: next.song, context: context)
            } catch {
                if Task.isCancelled { return }
                plan = self.fallbackPlan(context.durationA)
            }
            guard !Task.isCancelled, self.currentItem?.uid == current.uid else { return }
            if self.peekNext()?.uid != next.uid {
                // The queue changed while this was being planned: plan again.
                self.preparedFor = nil
                return
            }
            self.setPending(next, plan, plannedForMs: Int64((context.durationA * 1000).rounded()))
        }
    }

    private func fallbackPlan(_ durationA: Double) -> TransitionPlan {
        let s = host.settings()
        if s.crossfadeEnabled && s.crossfadeSeconds > 0 { return crossfadePlan(durationA, seconds: s.crossfadeSeconds, curve: s.crossfadeCurve) }
        if s.gapless { return gaplessPlan(durationA) }
        return hardCutPlan(durationA)
    }

    private func extendQueueNow(_ seed: QueueItem) async -> Bool {
        let at = queue.firstIndex { $0.uid == seed.uid } ?? index
        // The track playing and the ones before it, and a couple the user chose
        // themselves, so the music stays close to where it started.
        let before = Array(queue.prefix(max(0, at)).reversed().prefix(4))
        let beforeIds = Set(before.map { $0.uid })
        let chosen = queue.filter { !$0.karousel && $0.uid != seed.uid && !beforeIds.contains($0.uid) }.shuffled().prefix(2)
        let seeds = ([seed] + before + chosen).map { $0.song }
        let songs: [Song]
        do {
            songs = try await host.extendQueue(seeds: seeds, queued: queue.map { $0.song })
        } catch {
            songs = []
        }
        if Task.isCancelled || songs.isEmpty || !host.settings().karousel { return false }
        // A different queue by now (the user chose other music): these songs were for the old one.
        guard queue.contains(where: { $0.uid == seed.uid }) else { return false }
        let items = newItems(songs, karousel: true)
        queue += items
        if unshuffled != nil { unshuffled! += items }
        // The track playing had nothing to lead into; now it has.
        if pending == nil { preparedFor = nil }
        host.onStateChanged()
        return true
    }

    /**
     * Karousel: once the last track is playing, look for more music while it
     * plays, and look again every little while until some comes. Left to the
     * end, the search would run in silence, and iOS suspends a quiet app in
     * the background, often before a slow server has answered.
     */
    private func keepGoing(_ current: QueueItem) {
        guard host.settings().karousel, !pauseAtEndOfTrack, extendTask == nil, clock >= extendRetryAt,
              nextIndexAfter(index) == nil
        else { return }
        extend(from: current)
    }

    /** The search in flight, or a new one from [seed]. True once it has added songs. */
    @discardableResult
    private func extend(from seed: QueueItem) -> Task<Bool, Never> {
        if let extendTask { return extendTask }
        extendGeneration += 1
        let generation = extendGeneration
        let task = Task { [weak self] () -> Bool in
            guard let self else { return false }
            let added = await self.extendQueueNow(seed)
            if self.extendGeneration == generation {
                self.extendTask = nil
                if !added { self.extendRetryAt = self.clock + Self.karouselRetryMs }
            }
            return added
        }
        extendTask = task
        return task
    }

    private func cancelExtension() {
        extendTask?.cancel()
        extendTask = nil
        extendGeneration += 1
        extendRetryAt = 0
    }

    private func setPending(_ item: QueueItem, _ plan: TransitionPlan, plannedForMs: Int64) {
        let p = Pending(item: item, plan: plan, plannedForMs: plannedForMs)
        pending = p
        if let current = currentItem { lastPlan = (current.uid, plan) }
        // Load the next track now only if the hand-over is close; otherwise
        // tick() does it nearer the time, so no stream is held open for minutes.
        let duration = durationMs
        if duration <= 0 || dueMs(p, duration) - active.positionMs <= Self.primeLeadMs { prime(p) }
        host.onStateChanged()
    }

    private func prime(_ p: Pending) {
        p.primed = true
        switch p.plan.type {
        case .gapless: active.setNext(p.item)
        case .cut: primeIdle(p.item, 0)
        default: primeIdle(p.item, ms(p.plan.inStartOffset))
        }
    }

    private func primeIdle(_ item: QueueItem, _ startMs: Int64) {
        if crossing != nil { return }
        let deck = idle
        resetDeck(deck)
        setFade(deck, 0)
        deck.load(item, startMs: startMs)
    }

    /** Forget the planned hand-over; it is rebuilt when needed. */
    private func clearPending() {
        planTask?.cancel()
        planTask = nil
        let hadPending = pending != nil
        pending = nil
        preparedFor = nil
        if !stopped { active.setNext(nil) }
        if crossing == nil && idle.item != nil { idle.stop() }
        if hadPending { lastPlan = nil }
    }

    /** After a queue edit: keep the plan only if it still leads to the right track. */
    private func revalidatePending() {
        if let p = pending, peekNext()?.uid != p.item.uid {
            clearPending()
        } else if pending == nil && preparedFor != nil {
            preparedFor = nil
        }
    }

    // ------------------------------------------------------------ hand-overs --

    private func executeTransition(_ p: Pending) {
        let from = active
        let to = idle
        let plan = p.plan
        guard let nextIndex = nextIndexAfter(index) else { return }
        pending = nil
        preparedFor = nil

        if to.item?.uid != p.item.uid {
            resetDeck(to)
            to.load(p.item, startMs: ms(plan.inStartOffset))
        }
        if abs(plan.incomingRate - 1) > 0.001 { setDeckRate(to, Float(plan.incomingRate)) }
        if plan.bassSwap { to.setBassDb(Float(Self.bassCutDb)) }
        setFade(to, 0)
        to.play()

        activeSlot = slotOf(to)
        index = nextIndex
        ended = false
        crossing = Crossing(
            plan: plan,
            from: from,
            to: to,
            requestedAt: clock,
            durationMs: max(50, ms(plan.duration)),
            fromLevel: fades[slotOf(from)]
        )
        host.onTrackStarted(p.item, reason: .transition)
        host.onStateChanged()
    }

    /** Jump to another item, with a short crossfade if that is switched on. */
    /**
     * "Mix now": on to the next track with a crossfade as long as the one set
     * for transitions, from wherever this track is. Not beat-matched: the
     * InjeKt plan belongs to the end of the track, not to this moment.
     */
    func mixNow() {
        guard !queue.isEmpty else { return }
        let next = index + 1 < queue.count ? index + 1 : (repeatMode == .all ? 0 : nil)
        guard let next else { return }
        skipTo(next, 0, manual: true, fadeSeconds: max(2, host.settings().crossfadeSeconds))
    }

    private func skipTo(_ target: Int, _ positionMs: Int64, manual: Bool, fadeSeconds: Double? = nil) {
        cancelTransition()
        clearPending()
        lastError = nil
        let item = queue[target]
        let s = host.settings()
        let canFade = playWhenReady && !stopped && active.isPlaying && !item.song.isRadio && active.item?.song.isRadio != true
        let fadeMs: Int64
        if let fadeSeconds, canFade {
            fadeMs = ms(fadeSeconds)
        } else if manual && s.crossfadeOnSkip && s.crossfadeEnabled && canFade {
            fadeMs = ms(min(s.crossfadeSeconds, 2.0))
        } else {
            fadeMs = 0
        }
        index = target
        ended = false
        if fadeMs > 50 {
            let from = active
            let to = idle
            resetDeck(to)
            setFade(to, 0)
            to.load(item, startMs: positionMs)
            to.play()
            activeSlot = slotOf(to)
            var plan = crossfadePlan(Double(fadeMs) / 1000 / 0.4, seconds: Double(fadeMs) / 1000, curve: .equalPower)
            plan.label = "Skip"
            plan.reason = "A short fade instead of a hard cut."
            crossing = Crossing(
                plan: plan,
                from: from,
                to: to,
                requestedAt: clock,
                durationMs: fadeMs,
                fromLevel: fades[slotOf(from)]
            )
        } else {
            loadCurrent(positionMs)
            if playWhenReady { active.play() }
        }
        host.onTrackStarted(item, reason: manual ? .user : .auto)
        host.onStateChanged()
    }

    /** The current deck finished and there was no overlapping transition. */
    private func onActiveEnded() {
        let p = pending
        if pauseAtEndOfTrack {
            pauseAtEndOfTrack = false
            let next = nextIndexAfter(index)
            clearPending()
            playWhenReady = false
            if let next {
                index = next
                loadCurrent(0)
                host.onTrackStarted(queue[index], reason: .auto)
            } else {
                ended = true
            }
            host.onStateChanged()
            return
        }
        if let p, p.plan.type == .cut, idle.item?.uid == p.item.uid, let nextIndex = nextIndexAfter(index) {
            let from = active
            let to = idle
            pending = nil
            preparedFor = nil
            activeSlot = slotOf(to)
            index = nextIndex
            setFade(to, 1)
            from.stop()
            fades[slotOf(from)] = 0
            if playWhenReady { to.play() }
            host.onTrackStarted(p.item, reason: .auto)
            host.onStateChanged()
            return
        }
        advanceAfterEnd()
    }

    private func advanceAfterEnd() {
        clearPending()
        if let next = nextIndexAfter(index) {
            skipTo(next, 0, manual: false)
            return
        }
        if let current = currentItem, host.settings().karousel {
            continueAfterEnd(current)
            return
        }
        markEnded()
    }

    /**
     * The queue ran out with [current]: play on with what Karousel finds, or
     * end there. Usually it has been looking since the track began; that
     * search is waited for, not started over.
     */
    private func continueAfterEnd(_ current: QueueItem) {
        let search = extend(from: current)
        Task { [weak self] in
            guard let self else { return }
            // What was in flight found nothing: one more try before the music stops.
            if !(await search.value), self.currentItem?.uid == current.uid, self.nextIndexAfter(self.index) == nil,
               self.host.settings().karousel {
                _ = await self.extend(from: current).value
            }
            guard self.currentItem?.uid == current.uid, !self.stopped else { return }
            if let next = self.nextIndexAfter(self.index) {
                self.skipTo(next, 0, manual: false)
            } else {
                self.markEnded()
            }
        }
    }

    private func markEnded() {
        ended = true
        host.onStateChanged()
    }

    // ---------------------------------------------------------- deck events --

    func onStatusChanged(_ deck: Deck) {
        if deck === active {
            if deck.status == .ready { errorStreak = 0 }
            if deck.status == .ended && crossing == nil && !stopped && !ended && deck.item?.uid == currentItem?.uid {
                onActiveEnded()
                return
            }
        } else if deck.status == .ended {
            // The outgoing deck of a transition ran out before its fade did.
            if let crossing, crossing.from === deck { deck.pause() }
        }
        host.onStateChanged()
    }

    func onError(_ deck: Deck, message: String) {
        if deck !== active {
            // A primed or outgoing deck failed; the hand-over falls back to a
            // normal load when the time comes.
            if crossing?.from === deck {
                finishTransition()
            } else {
                clearPending()
            }
            return
        }
        // A track that was playing and then failed: most often the connection
        // dropped for a moment. Pick it up where it was before giving up on it.
        if let current = currentItem, heard?.uid == current.uid, playWhenReady, crossing == nil {
            let count = retried?.uid == current.uid ? retried!.count : 0
            if count < Self.sameTrackRetries {
                retried = (current.uid, count + 1)
                let delay = errorSkipDelayMs * Int64(count * 3 + 1)
                host.onRecovery("“\(current.song.title)” failed \(heardPositionMs / 1000) s in (\(message)); trying it again.")
                Task { [weak self] in
                    if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000) }
                    guard let self, self.currentItem?.uid == current.uid, self.playWhenReady, !self.stopped, self.needsReload else { return }
                    self.reloadCurrent()
                    self.active.play()
                    self.host.onStateChanged()
                }
                host.onStateChanged()
                return
            }
        }
        lastError = message
        host.onError(message)
        errorStreak += 1
        let next = nextIndexAfter(index)
        if let next, next != index, errorStreak < Self.maxErrorStreak {
            let failed = currentItem?.uid
            let delay = errorSkipDelayMs
            Task { [weak self] in
                if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000) }
                guard let self, self.currentItem?.uid == failed else { return }
                self.skipTo(next, 0, manual: false)
            }
        } else {
            playWhenReady = false
            active.pause()
        }
        host.onStateChanged()
    }

    func onAutoAdvanced(_ deck: Deck, item: QueueItem) {
        if deck !== active { return }
        let nextIndex = nextIndexAfter(index)
        pending = nil
        preparedFor = nil
        if let nextIndex, queue[nextIndex].uid == item.uid {
            index = nextIndex
        } else if let found = queue.firstIndex(where: { $0.uid == item.uid }) {
            index = found
        }
        // A gapless follower starts at its own tempo, not one an earlier blend left the deck at.
        if rates[slotOf(deck)] != 1 { setDeckRate(deck, 1) }
        host.onTrackStarted(item, reason: .auto)
        host.onStateChanged()
    }

    // --------------------------------------------------------------- helpers --

    private func slotOf(_ deck: Deck) -> Int {
        deck === decks[0] ? 0 : 1
    }

    private func setDeckRate(_ deck: Deck, _ rate: Float) {
        rates[slotOf(deck)] = rate
        deck.setRate(rate)
    }

    private func setFade(_ deck: Deck, _ fade: Float) {
        fades[slotOf(deck)] = fade
        applyLevel(deck)
    }

    private func applyLevel(_ deck: Deck) {
        let base: Float = deck.item.map { replayGainFor($0.song, host.settings()) } ?? 1
        deck.setLevel(base * fades[slotOf(deck)])
    }

    private func resetDeck(_ deck: Deck) {
        setDeckRate(deck, 1)
        deck.setBassDb(0)
        deck.setSweepHz(Float(Self.sweepFromHz))
    }

    private func loadCurrent(_ positionMs: Int64) {
        guard let item = currentItem else { return }
        idle.stop()
        fades[1 - activeSlot] = 0
        resetDeck(active)
        active.load(item, startMs: positionMs)
        stopped = false
        ended = false
        setFade(active, 1)
    }

    private func unload() {
        for deck in decks { deck.stop() }
        stopped = true
        ended = false
    }

    /** End an overlapping transition, done or not: the outgoing deck stops, the incoming one plays on at full level. */
    private func cancelTransition() {
        guard let tr = crossing else { return }
        crossing = nil
        tr.from.stop()
        resetDeck(tr.from)
        fades[slotOf(tr.from)] = 0
        setFade(tr.to, 1)
        tr.to.setBassDb(0)
        tr.to.setSweepHz(Float(Self.sweepFromHz))
    }

    private func shuffledWithCurrentFirst(_ items: [QueueItem], _ current: Int) -> (items: [QueueItem], index: Int) {
        guard current >= 0 && current < items.count else { return (items.shuffled(), 0) }
        let head = items[current]
        var rest = items
        rest.remove(at: current)
        return ([head] + rest.shuffled(), 0)
    }
}
