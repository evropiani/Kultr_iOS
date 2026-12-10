import XCTest
@testable import KultrCore

/** A deck that plays silence against a fake clock. */
@MainActor
final class FakeDeck: Deck {
    let name: String
    private let clock: () -> Int64
    var item: QueueItem?
    var status: DeckStatus = .idle
    var durationMs: Int64 = -1
    var durationIsExact = false
    private var base: Int64 = 0
    private var since: Int64?
    private var wantPlay = false
    private(set) var rate: Float = 1
    private(set) var level: Float = 0
    private(set) var bass: Float = 0
    private(set) var sweep: Float = 20
    private(set) var next: QueueItem?
    var failNextLoad = false
    /** Stays loading until this is cleared, like a stream that is slow to arrive. */
    var holdLoading = false
    /** Asking it to play again does not bring it back; only loading the track again does. */
    var deaf = false
    private(set) var silenced = false
    /** Ran out of audio mid-track and waits for more that never comes; only loading again helps. */
    private(set) var stalled = false
    private(set) var loads = 0
    private weak var listener: DeckListener?

    init(_ name: String, clock: @escaping () -> Int64) {
        self.name = name
        self.clock = clock
    }

    var positionMs: Int64 {
        base + (since.map { Int64(Double(clock() - $0) * Double(rate)) } ?? 0)
    }

    var bufferedPositionMs: Int64 { positionMs }
    var isPlaying: Bool { status == .ready && wantPlay && !silenced }

    func load(_ item: QueueItem, startMs: Int64) {
        loads += 1
        silenced = false
        stalled = false
        deaf = false
        self.item = item
        base = startMs
        since = nil
        wantPlay = false
        next = nil
        durationMs = Int64(item.song.duration ?? 0) * 1000
        status = .buffering
    }

    func play() {
        wantPlay = true
        if !deaf { silenced = false }
        if status == .ready && since == nil && !silenced { since = clock() }
    }

    /** The player stops behind the engine's back, the way iOS can stop an app's audio. */
    func silence() {
        freeze()
        since = nil
        silenced = true
    }

    /** The stream ran dry without failing: the player waits, silently, for ever. */
    func stall() {
        freeze()
        since = nil
        stalled = true
        status = .buffering
        listener?.onStatusChanged(self)
    }

    /** The track fails while it plays, like a connection that drops. */
    func fail() {
        freeze()
        since = nil
        status = .error
        listener?.onError(self, message: "boom")
    }

    func pause() {
        freeze()
        wantPlay = false
        since = nil
    }

    private func freeze() {
        base = positionMs
        since = since != nil ? clock() : nil
    }

    func seekTo(_ positionMs: Int64) {
        base = positionMs
        if since != nil { since = clock() }
        if status == .ended { status = .ready }
    }

    func stop() {
        item = nil
        next = nil
        since = nil
        wantPlay = false
        base = 0
        status = .idle
    }

    func setNext(_ item: QueueItem?) { next = item }
    func setLevel(_ level: Float) { self.level = level }

    func setRate(_ rate: Float) {
        freeze()
        self.rate = rate
    }

    func setBassDb(_ db: Float) { bass = db }
    func setSweepHz(_ hz: Float) { sweep = hz }
    func setListener(_ listener: DeckListener?) { self.listener = listener }

    /** Advance the simulation: finish loading, reach the end, move on gaplessly. */
    func update() {
        if status == .buffering {
            if holdLoading || stalled { return }
            if failNextLoad {
                failNextLoad = false
                status = .error
                listener?.onError(self, message: "boom")
                return
            }
            status = .ready
            if wantPlay { since = clock() }
            listener?.onStatusChanged(self)
        }
        if status == .ready, since != nil, durationMs > 0, positionMs >= durationMs {
            if let following = next {
                let overflow = positionMs - durationMs
                item = following
                next = nil
                durationMs = Int64(following.song.duration ?? 0) * 1000
                base = overflow
                since = clock()
                listener?.onAutoAdvanced(self, item: following)
            } else {
                base = durationMs
                since = nil
                status = .ended
                listener?.onStatusChanged(self)
            }
        }
    }
}

@MainActor
final class PlaybackEngineTests: XCTestCase, EngineHost {
    private var clockMs: Int64 = 0
    private var a: FakeDeck!
    private var b: FakeDeck!
    private var settingsValue = Settings()
    private var started: [(String, TrackChangeReason)] = []
    private var errors: [String] = []
    private var recoveries: [String] = []
    private var extensionSongs: [Song] = []
    private var asked: [(seeds: [String], queued: [String])] = []
    /** Karousel's search doesn't answer until [heldExtension] is resumed, like a slow server. */
    private var holdExtension = false
    private var heldExtension: CheckedContinuation<Void, Never>?
    private var planOverride: ((Song, Song, PlanContext) -> TransitionPlan)?
    /** Planning never finishes (analysis that takes for ever), until the engine gives up on it. */
    private var planHangs = false
    private var engine: PlaybackEngine!

    override func setUp() async throws {
        clockMs = 0
        settingsValue = Settings().with {
            $0.injektEnabled = false
            $0.crossfadeSeconds = 6
        }
        a = FakeDeck("A") { [unowned self] in self.clockMs }
        b = FakeDeck("B") { [unowned self] in self.clockMs }
        started = []
        errors = []
        recoveries = []
        extensionSongs = []
        asked = []
        holdExtension = false
        heldExtension = nil
        planOverride = nil
        planHangs = false
        engine = PlaybackEngine(deckA: a, deckB: b, host: self)
        engine.errorSkipDelayMs = 0
    }

    override func tearDown() async throws {
        engine.release()
        engine = nil
    }

    // EngineHost
    func now() -> Int64 { clockMs }
    func settings() -> Settings { settingsValue }

    func plan(current: Song, next: Song, context: PlanContext) async throws -> TransitionPlan {
        if planHangs { try await Task.sleep(nanoseconds: 3_600_000_000_000) }
        if let planOverride { return planOverride(current, next, context) }
        return planTransition(current: current, next: next, context: context, settings: settingsValue, analysisA: nil, analysisB: nil)
    }

    func extendQueue(seeds: [Song], queued: [Song]) async throws -> [Song] {
        asked.append((seeds.map { $0.id }, queued.map { $0.id }))
        if holdExtension { await withCheckedContinuation { heldExtension = $0 } }
        defer { extensionSongs = [] }
        return extensionSongs
    }

    func onStateChanged() {}

    func onTrackStarted(_ item: QueueItem, reason: TrackChangeReason) {
        started.append((item.song.id, reason))
    }

    func onError(_ message: String) {
        errors.append(message)
    }

    func onRecovery(_ message: String) {
        recoveries.append(message)
    }

    private func songs(_ ids: [String], seconds: Int = 60) -> [Song] {
        ids.map { Song(id: $0, title: $0, duration: seconds) }
    }

    private func advance(_ ms: Int64, step: Int64 = 10) async {
        var left = ms
        while left > 0 {
            let dt = min(step, left)
            clockMs += dt
            a.update()
            b.update()
            engine.tick()
            for _ in 0..<3 { await Task.yield() }
            left -= dt
        }
    }

    private func start(_ ids: [String], seconds: Int = 60) async {
        engine.setQueue(engine.newItems(songs(ids, seconds: seconds)), startIndex: 0, startPositionMs: 0)
        engine.setPlayWhenReady(true)
        await advance(20)
    }

    private var activeDeck: FakeDeck {
        a.isPlaying && a.item?.uid == engine.currentItem?.uid ? a : b
    }

    func testPlaysTheFirstTrack() async {
        await start(["1", "2"])
        XCTAssertEqual(engine.status, .ready)
        XCTAssertTrue(a.isPlaying)
        await advance(5_000)
        XCTAssertLessThan(abs(engine.positionMs - 5_000), 50)
        XCTAssertEqual(started.first?.0, "1")
        XCTAssertEqual(started.first?.1, .user)
    }

    func testCrossfadesIntoTheNextTrack() async {
        await start(["1", "2"])
        await advance(30_000)
        XCTAssertEqual(b.item?.song.id, "2")
        XCTAssertFalse(b.isPlaying)
        XCTAssertEqual(engine.currentPlan?.type, .crossfade)

        await advance(24_500)
        XCTAssertEqual(engine.index, 1)
        XCTAssertTrue(engine.isTransitioning)
        XCTAssertTrue(a.isPlaying && b.isPlaying)
        XCTAssertEqual(started.last?.0, "2")
        XCTAssertEqual(started.last?.1, .transition)

        await advance(2_500)
        XCTAssertTrue((0.3...0.95).contains(Double(a.level)), "outgoing \(a.level)")
        XCTAssertTrue((0.3...0.95).contains(Double(b.level)), "incoming \(b.level)")
        XCTAssertLessThan(abs(a.level * a.level + b.level * b.level - 1), 0.05)

        await advance(4_000)
        XCTAssertFalse(engine.isTransitioning)
        XCTAssertNil(a.item)
        XCTAssertEqual(b.level, 1)
        XCTAssertLessThan(abs(engine.positionMs - 7_000), 100, "position \(engine.positionMs)")
    }

    func testPlansWhenATrackStartsButLoadsTheNextOnlyNearTheMix() async {
        await start(["1", "2"], seconds: 300)
        await advance(1_000)
        // The plan is ready (and showing) within a second of the track starting...
        XCTAssertEqual(engine.currentPlan?.type, .crossfade)
        // ...but no stream is opened for a mix four and a half minutes away.
        XCTAssertNil(b.item)

        await advance(262_000, step: 100) // 263s: the fade starts at 294s, 31s away
        XCTAssertNil(b.item)
        await advance(2_000) // 265s: within 30s of it
        XCTAssertEqual(b.item?.song.id, "2")
        XCTAssertFalse(b.isPlaying)

        await advance(30_000, step: 50)
        XCTAssertEqual(engine.index, 1)
        XCTAssertTrue(engine.isTransitioning)
    }

    func testAPlanStillBeingMadeNearTheEndGivesWayToAPlainOne() async {
        planHangs = true
        await start(["1", "2"])
        await advance(40_000)
        XCTAssertNil(engine.currentPlan)
        XCTAssertNil(b.item)
        // Fifteen seconds before the end the engine stops waiting: a plain crossfade, the next track loaded at once.
        await advance(6_000)
        XCTAssertNotNil(engine.currentPlan)
        XCTAssertEqual(b.item?.song.id, "2")
        // So the next track blends in instead of starting from nothing after this one stops.
        await advance(16_000)
        XCTAssertEqual(engine.currentItem?.song.id, "2")
        XCTAssertEqual(started.last?.0, "2")
        XCTAssertEqual(started.last?.1, .transition)
        XCTAssertTrue(b.isPlaying)
    }

    func testAQueueEditWhilePlanningPlansAgain() async {
        var planned: [String] = []
        planOverride = { [unowned self] current, next, context in
            planned.append(next.id)
            // Something is queued to play next while the first plan is being made.
            if planned.count == 1 { self.engine.addItems(at: self.engine.index + 1, self.engine.newItems(self.songs(["late"]))) }
            return planTransition(current: current, next: next, context: context, settings: self.settingsValue, analysisA: nil, analysisB: nil)
        }
        await start(["1", "2"])
        await advance(1_000)
        XCTAssertEqual(planned, ["2", "late"])
        await advance(54_000, step: 50)
        XCTAssertEqual(started.last?.0, "late")
        XCTAssertEqual(started.last?.1, .transition)
    }

    func testGaplessLetsTheDeckJoinTheTracks() async {
        settingsValue.crossfadeEnabled = false
        settingsValue.gapless = true
        await start(["1", "2", "3"])
        await advance(30_000)
        XCTAssertEqual(a.next?.song.id, "2")
        XCTAssertNil(b.item)
        await advance(30_100)
        XCTAssertEqual(engine.index, 1)
        XCTAssertEqual(started.last?.1, .auto)
        XCTAssertTrue(a.isPlaying)
    }

    func testHardCutStartsThePrimedDeckWhenTheTrackEnds() async {
        settingsValue.crossfadeEnabled = false
        settingsValue.gapless = false
        await start(["1", "2"])
        await advance(30_000)
        XCTAssertEqual(b.item?.song.id, "2")
        await advance(30_100)
        XCTAssertEqual(engine.index, 1)
        XCTAssertTrue(b.isPlaying)
        XCTAssertNil(a.item)
    }

    func testManualSkipFades() async {
        await start(["1", "2", "3"])
        await advance(10_000)
        engine.seekTo(2, positionMs: 0)
        XCTAssertEqual(engine.index, 2)
        XCTAssertTrue(engine.isTransitioning)
        await advance(2_200)
        XCTAssertFalse(engine.isTransitioning)
        XCTAssertEqual(activeDeck.item?.song.id, "3")
        XCTAssertEqual([a!, b!].filter { $0.item != nil }.count, 1)
    }

    func testMixNowFadesOverTheWholeCrossfade() async {
        await start(["1", "2", "3"])
        await advance(10_000)
        engine.mixNow()
        XCTAssertEqual(engine.index, 1)
        await advance(3_000)
        // A skip would be done by now; mix now is still fading.
        XCTAssertTrue(engine.isTransitioning)
        await advance(3_500)
        XCTAssertFalse(engine.isTransitioning)
        XCTAssertEqual(activeDeck.item?.song.id, "2")
    }

    func testSeekingWithinATrackClearsThePlan() async {
        await start(["1", "2"])
        await advance(30_000)
        XCTAssertNotNil(engine.currentPlan)
        engine.seekTo(0, positionMs: 5_000)
        XCTAssertNil(b.item)
        XCTAssertNil(engine.currentPlan)
        await advance(500)
        XCTAssertTrue((5_000...6_000).contains(engine.positionMs))
    }

    func testAShortGuessAtTheLengthGivesWayToTheServers() async {
        // The player guessed 3:02 from the first seconds; the server read 3:24 from the file.
        engine.setQueue(engine.newItems(songs(["1", "2"], seconds: 204)), startIndex: 0, startPositionMs: 0)
        a.durationMs = 182_000
        engine.setPlayWhenReady(true)
        await advance(1_000)
        XCTAssertEqual(engine.durationMs, 204_000)
        // The crossfade is planned from the real end, not twenty seconds early.
        XCTAssertEqual(engine.currentPlan?.startAt ?? 0, 198, accuracy: 0.01)
    }

    func testAMeasuredLengthWins() async {
        engine.setQueue(engine.newItems(songs(["1", "2"], seconds: 204)), startIndex: 0, startPositionMs: 0)
        a.durationMs = 182_000
        a.durationIsExact = true
        engine.setPlayWhenReady(true)
        await advance(1_000)
        XCTAssertEqual(engine.durationMs, 182_000)
        // A rounding difference with the server is no reason to doubt the player.
        a.durationIsExact = false
        a.durationMs = 203_400
        XCTAssertEqual(engine.durationMs, 203_400)
    }

    func testAPlanIsMadeAgainWhenTheTrackTurnsOutLonger() async {
        await start(["1", "2"], seconds: 60)
        await advance(1_000)
        XCTAssertEqual(engine.currentPlan?.startAt ?? 0, 54, accuracy: 0.01)
        // The whole file has arrived and measures 80 seconds.
        a.durationMs = 80_000
        a.durationIsExact = true
        await advance(1_000)
        XCTAssertEqual(engine.currentPlan?.startAt ?? 0, 74, accuracy: 0.01)
        await advance(60_000, step: 50)
        XCTAssertEqual(engine.index, 0, "mixed out at the old end")
        await advance(14_000, step: 50)
        XCTAssertEqual(engine.index, 1)
    }

    func testEndOfQueueEnds() async {
        settingsValue.karousel = false
        await start(["1"], seconds: 20)
        await advance(21_000)
        XCTAssertEqual(engine.status, .ended)
        XCTAssertEqual(engine.index, 0)
    }

    func testKarouselKeepsTheMusicGoing() async {
        settingsValue.karousel = true
        extensionSongs = songs(["x", "y"])
        await start(["1"])
        await advance(30_000)
        XCTAssertEqual(engine.queue.count, 3)
        XCTAssertEqual(engine.queue.map { $0.karousel }, [false, true, true])
        // Asked with the track playing first, and told the whole queue.
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(asked.first?.seeds, ["1"])
        XCTAssertEqual(asked.first?.queued, ["1"])
        await advance(31_000)
        XCTAssertEqual(engine.index, 1)
        XCTAssertEqual(engine.currentItem?.song.id, "x")
    }

    func testKarouselSeedsWithWhatLedHere() async {
        settingsValue.karousel = true
        extensionSongs = songs(["x"])
        engine.setQueue(engine.newItems(songs(["1", "2", "3", "4", "5", "6"])), startIndex: 5, startPositionMs: 0)
        engine.setPlayWhenReady(true)
        await advance(30_000)
        XCTAssertEqual(asked.count, 1)
        // The track playing, then the ones before it nearest first; a couple more the user chose may follow.
        XCTAssertEqual(Array(asked[0].seeds.prefix(5)), ["6", "5", "4", "3", "2"])
        XCTAssertEqual(asked[0].queued, ["1", "2", "3", "4", "5", "6"])
    }

    func testKarouselKeepsLookingWhileTheLastTrackPlays() async {
        settingsValue.karousel = true
        await start(["1"], seconds: 120)
        await advance(5_000)
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(engine.queue.count, 1, "nothing came back the first time")
        extensionSongs = songs(["x"])
        await advance(15_000)
        XCTAssertEqual(asked.count, 2)
        XCTAssertEqual(engine.queue.map { $0.song.id }, ["1", "x"])
        // Planned and mixed in like any other track: no silence at the end.
        await advance(30_000)
        XCTAssertEqual(engine.currentPlan?.type, .crossfade)
        await advance(75_000)
        XCTAssertEqual(engine.currentItem?.song.id, "x")
        XCTAssertTrue(started.contains { $0.0 == "x" && $0.1 == .transition })
    }

    func testTheEndWaitsForKarouselsSearchInsteadOfStartingOver() async {
        settingsValue.karousel = true
        holdExtension = true
        await start(["1"], seconds: 20)
        await advance(21_000)
        XCTAssertEqual(asked.count, 1, "still the search from when the track began")
        XCTAssertNotEqual(engine.status, .ended)
        extensionSongs = songs(["x"])
        holdExtension = false
        heldExtension?.resume()
        heldExtension = nil
        await advance(200)
        XCTAssertEqual(engine.currentItem?.song.id, "x")
        XCTAssertTrue(activeDeck.isPlaying)
        // One search from "1", never started over; "x", the last track now, looks for its own.
        XCTAssertEqual(asked.filter { $0.seeds.first == "1" }.count, 1)
    }

    func testANewQueueDoesNotGetTheOldOnesKarouselSongs() async {
        settingsValue.karousel = true
        holdExtension = true
        await start(["1"], seconds: 120)
        await advance(1_000)
        engine.setQueue(engine.newItems(songs(["a", "b", "c"])), startIndex: 0, startPositionMs: 0)
        extensionSongs = songs(["x"])
        heldExtension?.resume()
        heldExtension = nil
        await advance(1_000)
        XCTAssertEqual(engine.queue.map { $0.song.id }, ["a", "b", "c"])
    }

    func testReorderingKarouselKeepsTheNextTrackAndYourOwnSongs() async {
        await start(["1"])
        engine.addItems(at: 1, engine.newItems(songs(["next", "k1", "k2"]), karousel: true))
        engine.addItems(at: 4, engine.newItems(songs(["mine"])))
        engine.addItems(at: 5, engine.newItems(songs(["k3"]), karousel: true))
        let score = ["k1": 0.9, "k2": 0.5, "k3": 0.1]
        engine.reorderKarousel { score[$0.id] ?? 0.5 }
        XCTAssertEqual(engine.queue.map { $0.song.id }, ["1", "next", "k3", "k2", "mine", "k1"])
        XCTAssertEqual(engine.queue.map { $0.karousel }, [false, true, true, true, false, true])
        XCTAssertEqual(engine.currentItem?.song.id, "1")
    }

    func testSwitchingKarouselOffTakesItsSongsOut() async {
        settingsValue.karousel = true
        extensionSongs = songs(["x", "y"])
        await start(["1"])
        await advance(30_000)
        XCTAssertEqual(engine.queue.count, 3)
        engine.addItems(at: engine.queue.count, engine.newItems(songs(["mine"])))
        settingsValue.karousel = false
        engine.onKarouselChanged(false)
        // Karousel's songs leave; the user's own stay.
        XCTAssertEqual(engine.queue.map { $0.song.id }, ["1", "mine"])
        await advance(31_000)
        XCTAssertEqual(engine.currentItem?.song.id, "mine")
    }

    func testSwitchingKarouselOnAfterTheEndPlaysOn() async {
        settingsValue.karousel = false
        await start(["1"], seconds: 20)
        await advance(21_000)
        XCTAssertEqual(engine.status, .ended)
        settingsValue.karousel = true
        extensionSongs = songs(["x"])
        engine.onKarouselChanged(true)
        await advance(100)
        XCTAssertEqual(engine.currentItem?.song.id, "x")
        XCTAssertEqual(engine.status, .ready)
    }

    func testQueueEditsKeepTheCurrentTrack() async {
        await start(["1", "2", "3"])
        engine.seekTo(1, positionMs: 0)
        await advance(3_000)
        engine.addItems(at: 0, engine.newItems(songs(["0"])))
        XCTAssertEqual(engine.index, 2)
        XCTAssertEqual(engine.currentItem?.song.id, "2")
        engine.moveRange(2, 3, newIndex: 0)
        XCTAssertEqual(engine.index, 0)
        XCTAssertEqual(engine.queue.map { $0.song.id }, ["2", "0", "1", "3"])
    }

    func testShuffleKeepsTheCurrentTrackFirstAndUnshuffleRestores() async {
        await start(["1", "2", "3", "4", "5", "6"])
        engine.seekTo(2, positionMs: 0)
        await advance(3_000)
        engine.setShuffle(true)
        XCTAssertEqual(engine.index, 0)
        XCTAssertEqual(engine.currentItem?.song.id, "3")
        XCTAssertEqual(Set(engine.queue.map { $0.song.id }), ["1", "2", "3", "4", "5", "6"])
        engine.setShuffle(false)
        XCTAssertEqual(engine.queue.map { $0.song.id }, ["1", "2", "3", "4", "5", "6"])
        XCTAssertEqual(engine.index, 2)
    }

    func testPauseAtEndOfTrackStopsOnTheNextOne() async {
        await start(["1", "2"])
        engine.pauseAtEndOfTrack = true
        await advance(61_000)
        XCTAssertFalse(engine.playWhenReady)
        XCTAssertEqual(engine.index, 1)
        XCTAssertFalse(a.isPlaying || b.isPlaying)
    }

    func testInjektPlansSetTheIncomingTempoAndSwapTheBass() async {
        settingsValue.injektEnabled = true
        planOverride = { _, _, _ in
            TransitionPlan(
                type: .blend, duration: 8, startAt: 48, inStartOffset: 4,
                incomingRate: 0.98, outgoingRate: 1,
                bassSwap: true, sweep: false, curve: .equalPower, label: "InjeKt", reason: ""
            )
        }
        await start(["1", "2"])
        await advance(30_000)
        XCTAssertEqual(b.item?.song.id, "2")
        XCTAssertLessThan(abs(b.positionMs - 4_000), 10)
        await advance(18_100)
        XCTAssertTrue(engine.isTransitioning)
        XCTAssertEqual(a.rate, 1, accuracy: 0.001)
        XCTAssertEqual(b.rate, 0.98, accuracy: 0.001)
        await advance(4_000)
        XCTAssertLessThan(a.bass, -10)
        XCTAssertTrue(b.bass < 0 && b.bass > -26, "incoming bass \(b.bass)")
        await advance(4_200)
        XCTAssertFalse(engine.isTransitioning)
        XCTAssertEqual(b.bass, 0)
        // It keeps the tempo it was matched at.
        await advance(4_100)
        XCTAssertEqual(b.rate, 0.98, accuracy: 0.001)
    }

    func testSteadyTempoKeepsTheIncomingTempoAndTellsTheNextPlan() async {
        settingsValue.injektEnabled = true
        var contexts: [PlanContext] = []
        planOverride = { _, _, context in
            contexts.append(context)
            return TransitionPlan(
                type: .blend, duration: 8, startAt: 48, inStartOffset: 0,
                incomingRate: 0.98, outgoingRate: context.outgoingRate,
                bassSwap: false, sweep: false, curve: .equalPower, label: "InjeKt", reason: ""
            )
        }
        await start(["1", "2", "3"])
        await advance(30_000)
        XCTAssertEqual(contexts.first?.outgoingRate ?? 0, 1, accuracy: 0.0001)
        await advance(30_000)
        XCTAssertFalse(engine.isTransitioning)
        XCTAssertEqual(engine.currentItem?.song.id, "2")
        // Neither deck changed speed while it played: the outgoing one never moved,
        // and the incoming one started at its tempo and kept it.
        XCTAssertEqual(a.rate, 1, accuracy: 0.0001)
        XCTAssertEqual(b.rate, 0.98, accuracy: 0.0001)
        await advance(10_000)
        XCTAssertEqual(b.rate, 0.98, accuracy: 0.0001)
        XCTAssertEqual(contexts.last?.outgoingRate ?? 0, 0.98, accuracy: 0.0001)
    }

    func testAPlayerStoppedFromOutsideIsToldToPlayAgain() async {
        await start(["1", "2"], seconds: 300)
        await advance(10_000)
        a.silence()
        await advance(3_000)
        XCTAssertFalse(a.isPlaying)
        XCTAssertTrue(recoveries.isEmpty)
        await advance(1_500)
        XCTAssertTrue(a.isPlaying)
        XCTAssertEqual(recoveries.count, 1)
        XCTAssertEqual(a.loads, 1, "asking it to play was enough")
        // It went on from where it stopped (10 s), and has played the half second since it was asked.
        XCTAssertLessThan(abs(engine.positionMs - 10_500), 100, "position \(engine.positionMs)")
        await advance(20_000)
        XCTAssertEqual(recoveries.count, 1)
    }

    func testATrackThatStaysSilentIsLoadedAgainWhereItWas() async {
        await start(["1", "2"], seconds: 300)
        await advance(20_000)
        a.deaf = true
        a.silence()
        await advance(11_000)
        XCTAssertFalse(a.isPlaying)
        XCTAssertEqual(a.loads, 1)
        await advance(2_000)
        XCTAssertEqual(a.loads, 2)
        XCTAssertTrue(a.isPlaying)
        XCTAssertEqual(engine.currentItem?.song.id, "1")
        XCTAssertLessThan(abs(engine.positionMs - 21_000), 1_000, "position \(engine.positionMs)")
        XCTAssertEqual(recoveries.count, 2)
        // Playing again: the next silence starts over, and nothing else happens meanwhile.
        await advance(20_000)
        XCTAssertEqual(recoveries.count, 2)
        XCTAssertEqual(a.loads, 2)
    }

    func testASlowLoadIsNeverStartedOver() async {
        a.holdLoading = true
        await start(["1", "2"], seconds: 300)
        await advance(30_000)
        XCTAssertEqual(a.loads, 1)
        XCTAssertEqual(recoveries.count, 1, "only asked to play, which is harmless while it loads")
        a.holdLoading = false
        await advance(100)
        XCTAssertTrue(a.isPlaying)
    }

    func testSilenceAfterPausingOrAtTheEndIsLeftAlone() async {
        await start(["1"], seconds: 20)
        await advance(5_000)
        engine.setPlayWhenReady(false)
        await advance(30_000)
        engine.setPlayWhenReady(true)
        await advance(40_000)
        XCTAssertEqual(engine.status, .ended)
        XCTAssertTrue(recoveries.isEmpty, "\(recoveries)")
    }

    func testATrackThatRunsDryMidSongIsLoadedAgainWhereItWas() async {
        await start(["1", "2"], seconds: 300)
        await advance(20_000)
        a.stall()
        await advance(11_000)
        XCTAssertFalse(a.isPlaying)
        XCTAssertEqual(a.loads, 1, "asked to play first, which does not help")
        await advance(2_000)
        XCTAssertEqual(a.loads, 2)
        XCTAssertTrue(a.isPlaying)
        XCTAssertEqual(engine.currentItem?.song.id, "1")
        XCTAssertLessThan(abs(engine.positionMs - 21_000), 1_500, "position \(engine.positionMs)")
    }

    func testAReloadThatStaysSilentIsTriedOnceMore() async {
        await start(["1", "2"], seconds: 300)
        await advance(20_000)
        a.stall()
        // The first reload gets nothing either (the connection is still away).
        a.holdLoading = true
        await advance(12_500)
        XCTAssertEqual(a.loads, 2)
        await advance(7_000)
        XCTAssertEqual(a.loads, 2)
        await advance(2_500)
        XCTAssertEqual(a.loads, 3)
        a.holdLoading = false
        await advance(100)
        XCTAssertTrue(a.isPlaying)
        XCTAssertLessThan(abs(engine.positionMs - 20_000), 500, "position \(engine.positionMs)")
        // And no more than that: a third reload would only start the wait over.
        a.stall()
        a.holdLoading = true
        await advance(60_000)
        XCTAssertEqual(a.loads, 5)
    }

    func testATrackThatFailsMidSongIsPickedUpWhereItWas() async {
        await start(["1", "2"], seconds: 300)
        await advance(20_000)
        a.fail()
        await advance(200)
        XCTAssertEqual(engine.currentItem?.song.id, "1", "not skipped")
        XCTAssertTrue(a.isPlaying)
        XCTAssertEqual(a.loads, 2)
        XCTAssertLessThan(abs(engine.positionMs - 20_000), 500, "position \(engine.positionMs)")
        XCTAssertTrue(errors.isEmpty, "nothing to tell the listener: \(errors)")
    }

    func testATrackThatKeepsFailingGivesWayToTheNext() async {
        await start(["1", "2"], seconds: 300)
        await advance(20_000)
        for _ in 0..<PlaybackEngine.sameTrackRetries {
            a.fail()
            await advance(200)
            XCTAssertEqual(engine.currentItem?.song.id, "1")
        }
        a.fail()
        await advance(200)
        XCTAssertEqual(engine.currentItem?.song.id, "2")
        XCTAssertTrue(activeDeck.isPlaying)
        XCTAssertEqual(errors, ["boom"])
    }

    func testPlayBringsBackATrackThatFailed() async {
        // The only track fails: nothing to skip to, so playback stops there.
        a.failNextLoad = true
        engine.setQueue(engine.newItems(songs(["1"], seconds: 300)), startIndex: 0, startPositionMs: 0)
        engine.setPlayWhenReady(true)
        await advance(500)
        XCTAssertFalse(engine.playWhenReady)
        XCTAssertFalse(a.isPlaying)
        // Play (the Lock Screen, headphones, the app) loads it again.
        engine.setPlayWhenReady(true)
        await advance(100)
        XCTAssertEqual(a.loads, 2)
        XCTAssertTrue(a.isPlaying)
    }

    func testPlayWhileStuckLoadsTheTrackAgain() async {
        await start(["1", "2"], seconds: 300)
        await advance(20_000)
        XCTAssertFalse(engine.revive(), "nothing to do while it plays")
        a.stall()
        await advance(1_000)
        XCTAssertTrue(engine.revive())
        await advance(100)
        XCTAssertEqual(a.loads, 2)
        XCTAssertTrue(a.isPlaying)
        XCTAssertLessThan(abs(engine.positionMs - 20_000), 500, "position \(engine.positionMs)")
        engine.setPlayWhenReady(false)
        XCTAssertFalse(engine.revive(), "paused on purpose stays paused")
    }

    func testAFailedTrackIsSkipped() async {
        a.failNextLoad = true
        engine.setQueue(engine.newItems(songs(["bad", "good"])), startIndex: 0, startPositionMs: 0)
        engine.setPlayWhenReady(true)
        await advance(2_000)
        XCTAssertEqual(errors, ["boom"])
        XCTAssertEqual(engine.currentItem?.song.id, "good")
        XCTAssertTrue(activeDeck.isPlaying)
    }

    func testStopAndPrepareResumeWhereWeWere() async {
        await start(["1", "2"])
        await advance(12_000)
        engine.stop()
        XCTAssertEqual(engine.status, .idle)
        XCTAssertLessThan(abs(engine.positionMs - 12_000), 50)
        engine.prepare()
        await advance(20)
        XCTAssertLessThan(abs(engine.positionMs - 12_000), 100)
    }
}
