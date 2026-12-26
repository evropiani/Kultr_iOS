import AVFoundation
import Foundation

/** Where a queue item's audio comes from. */
enum DeckSource {
    /** Internet radio: the station URL, played as-is. */
    case radio(URL)
    /** An offline copy or a complete stream-cache file. */
    case file(URL, mimeType: String?)
    /** Streamed through the caching loader, with the plain URL to fall back on. */
    case stream(StreamingResource, direct: URL)
    /** Streamed straight by AVPlayer, no cache. */
    case direct(URL)
    /** Somebody else's song: from its address, or straight from their device. Which one is known only once it was tried. */
    case visitor(VisitorSong)
}

/** What feeds an item that AVPlayer doesn't load by itself. */
protocol AudioResource: AnyObject {
    func invalidate()
}

/**
 * Picks the source for a track: the offline copy when there is one, the
 * stream cache, else the (cached) Subsonic stream; the station URL for radio.
 */
@MainActor
final class DeckSources {
    private unowned let graph: AppGraph

    init(graph: AppGraph) {
        self.graph = graph
    }

    func source(for item: QueueItem, direct: Bool = false) -> DeckSource? {
        let song = item.song
        if let station = song.kultrStreamUrl {
            return URL(string: station).map { .radio($0) }
        }
        if song.kultrVisit != nil {
            return graph.devices.visitorSong(song).map { .visitor($0) }
        }
        // Music on the phone plays straight from its file.
        if LocalLibrary.isLocal(song) {
            return graph.local.fileURL(song).map { .file($0, mimeType: song.contentType) }
        }
        let settings = graph.settings.current
        if settings.offlineFirst, let file = graph.offline.fileFor(song.id) {
            return .file(file, mimeType: song.contentType)
        }
        guard let client = graph.auth.client else { return nil }
        let bitrate = settings.bitrateFor(metered: graph.network.isMetered)
        let format: String? = bitrate > 0 ? playableFormat(settings.preferredFormat) : nil
        guard let url = client.streamUrl(song.id, maxBitRate: bitrate > 0 ? bitrate : nil, format: format) else { return nil }
        if direct { return .direct(url) }
        let ext = format ?? ((song.suffix ?? "").isEmpty ? "mp3" : song.suffix!.lowercased())
        let key = "song:\(graph.auth.active?.id ?? ""):\(song.id):\(bitrate):\(format ?? "")"
        let cache = StreamCache.shared
        if let hit = cache.hit(for: key, fileExtension: ext) {
            return .file(hit, mimeType: format == nil ? song.contentType : nil)
        }
        let type = audioTypeIdentifier(suffix: ext, mimeType: format == nil ? song.contentType : nil)
        let target = settings.streamCacheMb > 0 ? cache.location(for: key, fileExtension: ext) : nil
        let resource = StreamingResource(remoteURL: url, contentType: type, cacheTarget: target, userAgent: "Kultr-iOS/\(appVersion)")
        return .stream(resource, direct: url)
    }
}

/**
 * One of the engine's two players: an AVQueuePlayer whose items carry
 * Kultr's audio tap (fades, bass swap, sweep, equaliser). Gapless hand-overs
 * queue the next item behind the current one.
 */
@MainActor
final class AVDeck: NSObject, Deck {
    let name: String
    private(set) var player = AVQueuePlayer()
    private let params = DeckParams()
    private let eq: EqState
    private let sources: DeckSources
    private weak var listener: DeckListener?

    private(set) var item: QueueItem?
    private var following: QueueItem?
    private var currentPlayerItem: AVPlayerItem?
    private var followingPlayerItem: AVPlayerItem?
    private var resources: [ObjectIdentifier: AudioResource] = [:]
    private var itemObservers: [ObjectIdentifier: NSKeyValueObservation] = [:]
    private var playerObservers: [NSKeyValueObservation] = []

    private var token = 0
    private var wantPlay = false
    private var ended = false
    private var failed = false
    private var pendingSeekMs: Int64?
    private var startMs: Int64 = 0
    private var triedDirect = false
    private var isRadio = false

    private var level: Float = 0
    private var master: Float = 1
    private var rate: Float = 1
    /** Exact lengths measured from the audio files, by queue item uid (see [measure]). */
    private var measuredMs: [Int64: Int64] = [:]
    /** Items played from a file with exact timing, so their length and position are exact too. */
    private var preciseUids: Set<Int64> = []

    init(name: String, sources: DeckSources, eq: EqState) {
        self.name = name
        self.sources = sources
        self.eq = eq
        super.init()
        attachPlayer()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(itemEnded(_:)), name: .AVPlayerItemDidPlayToEndTime, object: nil)
        center.addObserver(self, selector: #selector(itemFailed(_:)), name: .AVPlayerItemFailedToPlayToEndTime, object: nil)
        center.addObserver(self, selector: #selector(itemStalled(_:)), name: .AVPlayerItemPlaybackStalled, object: nil)
    }

    private func attachPlayer() {
        player.actionAtItemEnd = .pause
        player.automaticallyWaitsToMinimizeStalling = true
        player.volume = isRadio ? min(1, level * master) : 1
        playerObservers = [
            player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.timeControlChanged() } }
            },
            player.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.currentItemChanged() } }
            },
        ]
    }

    /**
     * iOS restarted its audio system: every player made before that is dead
     * and stays silent whatever it is told. Start over with a new one; the
     * engine loads the track again.
     */
    func replacePlayer() {
        stop()
        playerObservers = []
        player = AVQueuePlayer()
        attachPlayer()
    }

    // ----------------------------------------------------------- state --

    var status: DeckStatus {
        if failed { return .error }
        guard item != nil else { return .idle }
        if ended { return .ended }
        guard let current = currentPlayerItem, current.status == .readyToPlay, pendingSeekMs == nil else { return .buffering }
        if wantPlay && player.timeControlStatus == .waitingToPlayAtSpecifiedRate { return .buffering }
        return .ready
    }

    var positionMs: Int64 {
        if ended { return max(0, durationMs) }
        if let pendingSeekMs { return pendingSeekMs }
        guard let current = currentPlayerItem else { return 0 }
        let seconds = CMTimeGetSeconds(current.currentTime())
        return seconds.isFinite ? Int64(seconds * 1000) : 0
    }

    var durationMs: Int64 {
        guard let current = currentPlayerItem else { return -1 }
        if let uid = item?.uid, let exact = measuredMs[uid] { return exact }
        let seconds = CMTimeGetSeconds(current.duration)
        return seconds.isFinite && seconds > 0 ? Int64(seconds * 1000) : -1
    }

    var durationIsExact: Bool {
        guard currentPlayerItem != nil, let uid = item?.uid else { return false }
        return measuredMs[uid] != nil || (preciseUids.contains(uid) && durationMs > 0)
    }

    var bufferedPositionMs: Int64 {
        guard let current = currentPlayerItem else { return 0 }
        let now = current.currentTime()
        for value in current.loadedTimeRanges {
            let range = value.timeRangeValue
            if CMTimeRangeContainsTime(range, time: now) {
                let end = CMTimeGetSeconds(CMTimeRangeGetEnd(range))
                return end.isFinite ? Int64(end * 1000) : positionMs
            }
        }
        return positionMs
    }

    var isPlaying: Bool {
        player.currentItem != nil && player.timeControlStatus == .playing
    }

    /** What the engine was last told about this deck; the same again is not news. */
    private struct Reported: Equatable {
        var uid: Int64?
        var status: DeckStatus
        var isPlaying: Bool
        var hasDuration: Bool
    }

    private var reported: Reported?
    /** Updates in the current one-second window: all of them, and those that changed something. */
    private var windowStart = Date()
    private var windowCalls = 0
    private var windowKvo = 0
    private var windowNews = 0
    private var lastStormNote = Date.distantPast

    /**
     * Tells the engine, but only when something it cares about changed. AVPlayer
     * can report its play state many hundreds of times a second while nothing
     * changes (seen after a beat-matched blend), and passing each one on made
     * Kultr redo its Lock Screen and widget work every time, until iOS closed
     * it for using too much processor time. [force]: a seek finished, so the
     * position jumped even though nothing else did.
     */
    private func changed(force: Bool = false, fromPlayer: Bool = false) {
        noteRate(fromPlayer: fromPlayer)
        let now = Reported(uid: item?.uid, status: status, isPlaying: isPlaying, hasDuration: durationMs > 0)
        if !force, now == reported { return }
        reported = now
        windowNews += 1
        listener?.onStatusChanged(self)
    }

    /** For the playback log: say so when updates come in a flood, and from where. */
    private func noteRate(fromPlayer: Bool) {
        let now = Date()
        if now.timeIntervalSince(windowStart) >= 1 {
            if windowCalls >= 40, now.timeIntervalSince(lastStormNote) >= 30 {
                lastStormNote = now
                PlaybackLog.note(
                    "\(name): \(windowCalls) player updates in a second (\(windowKvo) from AVPlayer's play state), "
                        + "\(windowNews) of them news · rate \(player.rate), \(diagnosis)"
                )
            }
            windowStart = now
            windowCalls = 0
            windowKvo = 0
            windowNews = 0
        }
        windowCalls += 1
        if fromPlayer { windowKvo += 1 }
    }

    /** For the playback log: what this deck is doing right now. */
    var diagnosis: String {
        guard let item else { return "\(name): empty" }
        let control: String
        switch player.timeControlStatus {
        case .playing: control = "playing"
        case .paused: control = "paused"
        case .waitingToPlayAtSpecifiedRate: control = "waiting (\(waitReason))"
        @unknown default: control = "?"
        }
        let at = "\(positionMs / 1000) s of \(max(0, durationMs) / 1000) s, buffered to \(bufferedPositionMs / 1000) s"
        return "\(name): “\(item.song.title)” \(status), player \(control)\(wantPlay ? "" : " (not wanted)"), \(at)"
    }

    private var waitReason: String {
        (player.reasonForWaitingToPlay?.rawValue ?? "?")
            .replacingOccurrences(of: "AVPlayerWaiting", with: "")
            .replacingOccurrences(of: "Reason", with: "")
    }

    /** The player started, paused or began waiting; note it when that is not what Kultr asked for. */
    private func timeControlChanged() {
        if wantPlay, !ended, item != nil, currentPlayerItem?.status == .readyToPlay, pendingSeekMs == nil {
            let nearEnd = durationMs > 0 && positionMs >= durationMs - 1_500
            switch player.timeControlStatus {
            case .paused where !nearEnd:
                PlaybackLog.note("\(name): the player stopped by itself · \(diagnosis)")
            case .waitingToPlayAtSpecifiedRate where positionMs > 1_000 && !nearEnd:
                PlaybackLog.note("\(name): waiting for audio · \(diagnosis)")
            default:
                break
            }
        }
        changed(fromPlayer: true)
    }

    // --------------------------------------------------------- loading --

    func load(_ item: QueueItem, startMs: Int64) {
        token += 1
        teardown()
        self.item = item
        following = nil
        ended = false
        failed = false
        wantPlay = false
        triedDirect = false
        pendingSeekMs = startMs > 0 ? startMs : nil
        self.startMs = startMs
        isRadio = item.song.isRadio
        player.pause()
        applyLevel()
        guard let source = sources.source(for: item) else {
            fail(item.song.kultrVisit == nil ? "Sign in to a server to play this." : VisitorSong.ended)
            return
        }
        measuredMs = [:]
        preciseUids = []
        measure(source, for: item)
        prepare(source, for: item, token: token)
    }

    // ---------------------------------------------------------- length --

    /**
     * Makes sure [queued]'s length is exact. A file on the phone is opened
     * with exact timing (see [makePlayerItem]), so its player already knows;
     * a stream is measured from the cache once it has fully arrived.
     */
    private func measure(_ source: DeckSource, for queued: QueueItem) {
        switch source {
        case .file:
            preciseUids.insert(queued.uid)
        case .stream(let streaming, _):
            let mime = queued.song.contentType
            let uid = queued.uid
            streaming.whenCached { [weak self] url in
                Task { @MainActor in self?.measure(url, mime: mime, for: uid) }
            }
        case .radio, .direct, .visitor:
            break
        }
    }

    private func measure(_ url: URL, mime: String?, for uid: Int64) {
        Task { [weak self] in
            guard let ms = await Self.exactLength(of: url, mime: mime) else { return }
            guard let self, self.item?.uid == uid || self.following?.uid == uid else { return }
            let before = self.durationMs
            self.measuredMs[uid] = ms
            guard self.item?.uid == uid else { return }
            if abs(before - ms) > 1_000 {
                PlaybackLog.note("\(self.name): “\(self.item?.song.title ?? "")” is \(ms / 1000) s long, not \(max(0, before) / 1000) s as first read")
            }
            self.changed(force: true)
        }
    }

    /** The length of the audio in [url], read precisely (the whole file if need be). */
    nonisolated private static func exactLength(of url: URL, mime: String?) async -> Int64? {
        var options: [String: Any] = [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        if let mime, !knownExtensions.contains(url.pathExtension.lowercased()) {
            options[AVURLAssetOverrideMIMETypeKey] = mime
        }
        let asset = AVURLAsset(url: url, options: options)
        guard let time = try? await asset.load(.duration) else { return nil }
        let seconds = CMTimeGetSeconds(time)
        return seconds.isFinite && seconds > 1 ? Int64((seconds * 1000).rounded()) : nil
    }

    /** File types AVFoundation recognises by their extension alone. */
    nonisolated private static let knownExtensions: Set<String> = [
        "mp3", "m4a", "m4b", "mp4", "aac", "flac", "wav", "aif", "aiff", "caf", "alac",
    ]

    private func prepare(_ source: DeckSource, for queued: QueueItem, token expected: Int) {
        Task { [weak self] in
            guard let self else { return }
            var built: (AVPlayerItem, AudioResource?)?
            var trouble: Error?
            do { built = try await self.makePlayerItem(source) } catch { trouble = error }
            guard self.token == expected, self.item?.uid == queued.uid else {
                built?.1?.invalidate()
                return
            }
            guard let built else {
                self.sourceFailed(trouble)
                return
            }
            self.install(built.0, resource: built.1)
        }
    }

    /** Build an item for [source], with the tap on its audio track where one can go. Throws only what the person should read. */
    private func makePlayerItem(_ source: DeckSource) async throws -> (AVPlayerItem, AudioResource?)? {
        let asset: AVURLAsset
        var resource: AudioResource?
        switch source {
        case .radio(let url):
            let item = AVPlayerItem(url: url)
            return (item, nil)
        case .file(let url, let mime):
            // Exact timing: without it AVFoundation guesses where a time is in
            // a FLAC (or VBR MP3) file from its average bitrate. Every jump
            // (a seek, InjeKt's intro skip, resuming a song) then landed some
            // seconds early while the clock showed the time asked for, so the
            // clock ran past the end time with the song still playing. For a
            // file on the phone the extra reading takes a moment at most.
            var options: [String: Any] = [AVURLAssetPreferPreciseDurationAndTimingKey: true]
            if let mime, !Self.knownExtensions.contains(url.pathExtension.lowercased()) {
                options[AVURLAssetOverrideMIMETypeKey] = mime
            }
            asset = AVURLAsset(url: url, options: options)
        case .stream(let streaming, _):
            asset = streaming.asset
            resource = streaming
        case .direct(let url):
            asset = AVURLAsset(url: url)
        case .visitor(let visitor):
            if let url = await visitor.address() {
                let type = audioTypeIdentifier(suffix: visitor.song.suffix, mimeType: nil)
                let streaming = StreamingResource(remoteURL: url, contentType: type, cacheTarget: nil, userAgent: "Kultr-iOS/\(appVersion)")
                asset = streaming.asset
                resource = streaming
            } else {
                do {
                    guard let song = visitor.incoming else { return nil }
                    let coming = VisitorResource(song, size: try await song.open(), suffix: visitor.song.suffix)
                    asset = coming.asset
                    resource = coming
                } catch {
                    throw NetworkError(message: visitor.explain(error))
                }
            }
        }
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio), let track = tracks.first else {
            resource?.invalidate()
            return nil
        }
        let playerItem = AVPlayerItem(asset: asset)
        playerItem.audioTimePitchAlgorithm = .spectral
        playerItem.audioMix = DeckTap.audioMix(for: track, processor: TapProcessor(params: params, eq: eq))
        return (playerItem, resource)
    }

    private func install(_ playerItem: AVPlayerItem, resource: AudioResource?) {
        currentPlayerItem = playerItem
        if let resource { resources[ObjectIdentifier(playerItem)] = resource }
        observe(playerItem)
        player.removeAllItems()
        player.insert(playerItem, after: nil)
        player.actionAtItemEnd = .pause
        applyLevel()
        if playerItem.status == .readyToPlay { ready(playerItem) }
        changed()
    }

    private func observe(_ playerItem: AVPlayerItem) {
        itemObservers[ObjectIdentifier(playerItem)] = playerItem.observe(\.status, options: [.new]) { [weak self, weak playerItem] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let playerItem else { return }
                    self.itemStatusChanged(playerItem)
                }
            }
        }
    }

    private func itemStatusChanged(_ playerItem: AVPlayerItem) {
        switch playerItem.status {
        case .readyToPlay:
            if playerItem === currentPlayerItem { ready(playerItem) }
        case .failed:
            if playerItem === currentPlayerItem {
                sourceFailed(playerItem.error)
            } else if playerItem === followingPlayerItem {
                dropFollowing()
            }
        default:
            break
        }
    }

    /** The current item can play: apply a pending seek, then resume if wanted. */
    private func ready(_ playerItem: AVPlayerItem) {
        if let target = pendingSeekMs {
            seek(playerItem, to: target)
            return
        }
        if wantPlay { startPlayer() }
        changed()
    }

    /** A source did not work; the cached stream falls back to a plain one once. */
    private func sourceFailed(_ error: Error?) {
        guard let queued = item else { return }
        if !triedDirect, queued.song.kultrVisit != nil, let source = sources.source(for: queued), case .visitor(let visitor) = source, visitor.addressFailed() {
            PlaybackLog.note("\(name): the address stopped working (\(Self.code(error))); trying the device itself")
            again(source, for: queued)
            return
        }
        if !triedDirect, !isRadio, let direct = sources.source(for: queued, direct: true), case .direct = direct {
            let hadCache = currentPlayerItem.map { resources[ObjectIdentifier($0)] != nil } ?? true
            if hadCache {
                PlaybackLog.note("\(name): the stream stopped (\(Self.code(error))); trying again without the cache")
                again(direct, for: queued)
                return
            }
        }
        fail(describe(error))
    }

    private func again(_ source: DeckSource, for queued: QueueItem) {
        triedDirect = true
        let position = currentPlayerItem.map { _ in positionMs } ?? startMs
        teardown()
        pendingSeekMs = position > 0 ? position : nil
        prepare(source, for: queued, token: token)
    }

    private func fail(_ message: String) {
        PlaybackLog.note("\(name): failed: \(message)")
        failed = true
        listener?.onError(self, message: message)
        changed()
    }

    private func describe(_ error: Error?) -> String {
        let title = item?.song.title ?? "this track"
        if let item, item.song.kultrVisit != nil, !(error is NetworkError) {
            guard case .visitor(let visitor) = sources.source(for: item) else { return VisitorSong.ended }
            return visitor.explain(SongTrouble(why: "failed"))
        }
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost:
                return "The connection to your server dropped while streaming."
            case .fileDoesNotExist:
                return "The offline copy of “\(title)” is missing."
            default:
                return "The server refused to stream “\(title)”."
            }
        }
        if let error = error as? NetworkError { return error.message }
        let ns = error.map { $0 as NSError }
        if ns?.domain == AVFoundationErrorDomain {
            return "This iPhone cannot play “\(title)”. Try a transcode format in Settings → Audio."
        }
        return ns.map { "Playback failed: \($0.localizedDescription)" } ?? "This iPhone cannot play “\(title)”. Try a transcode format in Settings → Audio."
    }

    // ------------------------------------------------------- transport --

    private func startPlayer() {
        player.defaultRate = rate
        player.play()
        if abs(player.rate - rate) > 0.0001 && player.rate != 0 { player.rate = rate }
    }

    func play() {
        wantPlay = true
        guard !ended, let current = currentPlayerItem, current.status == .readyToPlay, pendingSeekMs == nil else {
            changed()
            return
        }
        startPlayer()
    }

    func pause() {
        wantPlay = false
        player.pause()
    }

    func seekTo(_ positionMs: Int64) {
        ended = false
        guard let current = currentPlayerItem, current.status == .readyToPlay, pendingSeekMs == nil else {
            pendingSeekMs = positionMs
            return
        }
        seek(current, to: positionMs)
    }

    /** Seek [playerItem] exactly to [ms]; once there, play on if that is wanted. */
    private func seek(_ playerItem: AVPlayerItem, to ms: Int64) {
        pendingSeekMs = ms
        let expected = token
        playerItem.seek(to: CMTime(value: ms, timescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.token == expected else { return }
                    self.pendingSeekMs = nil
                    if self.wantPlay { self.startPlayer() }
                    self.changed(force: true)
                }
            }
        }
    }

    func stop() {
        token += 1
        wantPlay = false
        item = nil
        following = nil
        ended = false
        failed = false
        pendingSeekMs = nil
        player.pause()
        teardown()
    }

    private func teardown() {
        player.removeAllItems()
        for resource in resources.values { resource.invalidate() }
        resources = [:]
        itemObservers = [:]
        currentPlayerItem = nil
        followingPlayerItem = nil
    }

    // ---------------------------------------------------------- gapless --

    func setNext(_ next: QueueItem?) {
        dropFollowing()
        guard let next, item != nil, !isRadio, let source = sources.source(for: next) else { return }
        following = next
        measure(source, for: next)
        let expected = token
        Task { [weak self] in
            guard let self else { return }
            let built = try? await self.makePlayerItem(source)
            guard self.token == expected, self.following?.uid == next.uid, let built,
                  let current = self.currentPlayerItem, self.player.items().contains(current)
            else {
                built?.1?.invalidate()
                if self.following?.uid == next.uid { self.following = nil }
                return
            }
            let playerItem = built.0
            self.followingPlayerItem = playerItem
            if let resource = built.1 { self.resources[ObjectIdentifier(playerItem)] = resource }
            self.observe(playerItem)
            self.player.insert(playerItem, after: current)
            self.player.actionAtItemEnd = .advance
        }
    }

    private func dropFollowing() {
        if let pending = followingPlayerItem {
            player.remove(pending)
            resources.removeValue(forKey: ObjectIdentifier(pending))?.invalidate()
            itemObservers[ObjectIdentifier(pending)] = nil
        }
        following = nil
        followingPlayerItem = nil
        player.actionAtItemEnd = .pause
    }

    private func currentItemChanged() {
        guard let now = player.currentItem, now === followingPlayerItem, let next = following else { return }
        if let old = currentPlayerItem {
            resources.removeValue(forKey: ObjectIdentifier(old))?.invalidate()
            itemObservers[ObjectIdentifier(old)] = nil
        }
        currentPlayerItem = now
        followingPlayerItem = nil
        following = nil
        item = next
        measuredMs = measuredMs.filter { $0.key == next.uid }
        preciseUids = preciseUids.filter { $0 == next.uid }
        ended = false
        player.actionAtItemEnd = .pause
        listener?.onAutoAdvanced(self, item: next)
    }

    @objc nonisolated private func itemEnded(_ note: Notification) {
        let object = note.object as AnyObject?
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard let object, object === self.currentPlayerItem else { return }
                // With a follower queued, the player moves on by itself.
                if self.followingPlayerItem != nil { return }
                self.ended = true
                self.changed()
            }
        }
    }

    @objc nonisolated private func itemStalled(_ note: Notification) {
        let object = note.object as AnyObject?
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard let object, object === self.currentPlayerItem else { return }
                PlaybackLog.note("\(self.name): ran out of audio · \(self.diagnosis)")
            }
        }
    }

    /** An error's domain and code, which say more than its text. */
    private static func code(_ error: Error?) -> String {
        guard let error else { return "no error given" }
        let ns = error as NSError
        return "\(ns.domain) \(ns.code)"
    }

    @objc nonisolated private func itemFailed(_ note: Notification) {
        let object = note.object as AnyObject?
        let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard let object, object === self.currentPlayerItem else { return }
                PlaybackLog.note("\(self.name): could not play to the end (\(Self.code(error)))")
                if self.item?.song.kultrVisit != nil { self.sourceFailed(error) } else { self.fail(self.describe(error)) }
            }
        }
    }

    // ------------------------------------------------------------ sound --

    private func applyLevel() {
        let gain = level * master
        params.set { $0.targetGain = gain }
        // The tap does the fading; the player's own volume only matters for radio,
        // which has no tap. Touch it only when it changes: during a fade this runs
        // sixty times a second, and every write goes down to the audio system.
        let volume: Float = isRadio ? min(1, gain) : 1
        if player.volume != volume { player.volume = volume }
    }

    /** Kultr's own volume, on top of the fades. */
    func setMaster(_ master: Float) {
        self.master = master
        applyLevel()
    }

    func setLevel(_ level: Float) {
        self.level = level
        applyLevel()
    }

    func setRate(_ rate: Float) {
        guard rate != self.rate else { return }
        self.rate = rate
        player.defaultRate = rate
        if player.rate != 0 { player.rate = rate }
    }

    func setBassDb(_ db: Float) {
        params.set { $0.bassDb = db }
    }

    func setSweepHz(_ hz: Float) {
        params.set { $0.sweepHz = hz }
    }

    func setListener(_ listener: DeckListener?) {
        self.listener = listener
    }
}
