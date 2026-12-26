import AVFoundation
import Foundation

/**
 * How music gets to the other device of a visit, which isn't signed in to
 * this library, and from there to here. First choice: addresses on the server
 * that work without a login (Navidrome's share links), made for the queue
 * that is sent over, good for a day and taken back when the visit ends. When
 * the server doesn't allow them or can't be reached from there, and for music
 * that is on a device only, the song goes straight from one device to the
 * other (Direct.swift).
 */
@MainActor
final class VisitMusic {
    /** For songs of other devices while they play, and converted ones on their way there. */
    nonisolated static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("konnekt", isDirectory: true)

    /** The kinds of file an iPhone plays, by their endings. */
    private static let formats = ["mp3", "m4a", "m4b", "mp4", "aac", "alac", "flac", "wav", "aif", "aiff"]

    /** Most servers and what is in front of them take an address this long: about 36 letters for each song. */
    private static let inAShare = 100
    private static let linkSeconds = 24 * 3600.0
    private static let linksWait = 10.0
    private static let linkTestSeconds = 4.0
    private static let fineForSeconds = 60.0
    private static let badForSeconds = 300.0
    /** Songs that are kept while they may still be played: the last, this and the next one. */
    private static let kept = 3

    private unowned let graph: AppGraph
    private let visit: String
    private let peerName: String
    private let queue = DispatchQueue(label: "kultr.visit", qos: .userInitiated)
    private let taker: Taker
    private var giver: Giver!
    /** Share links were made on this library's server. */
    private let made: (_ library: String, _ share: String) -> Void

    /** This device's songs the other one knows of, and so may ask for. */
    private var offered: [String: Song] = [:]

    init(
        graph: AppGraph, visit: Visit,
        signal: @escaping @MainActor @Sendable (ConnectMessage) -> Void,
        made: @escaping (_ library: String, _ share: String) -> Void,
        serving: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        self.graph = graph
        self.visit = visit.id
        self.made = made
        peerName = visit.peer.name
        /** In the order it happened. */
        @Sendable func onMain(_ work: @escaping @MainActor @Sendable () -> Void) {
            DispatchQueue.main.async { MainActor.assumeIsolated(work) }
        }
        taker = Taker(WebRtc.shared, queue: queue) { attempt, offer in
            var message = ConnectMessage("rtc")
            message.c = attempt
            message.o = offer
            onMain { [message] in signal(message) }
        }
        giver = Giver(
            WebRtc.shared, queue: queue,
            signal: { attempt, answer in
                var message = ConnectMessage("rtc")
                message.c = attempt
                message.a = answer
                onMain { [message] in signal(message) }
            },
            serving: { on in onMain { serving(on) } },
            source: { [weak self] id, wanted in await self?.give(id, wanted) }
        )
    }

    func heard(_ message: ConnectMessage) {
        guard let attempt = message.c, let giver else { return }
        queue.async { [taker] in
            if let offer = message.o {
                giver.heard(attempt, offer)
            } else if let answer = message.a {
                taker.heard(attempt, answer)
            }
        }
    }

    func close() {
        let songs = songs
        self.songs = []
        queue.async { [taker, giver] in
            taker.close()
            giver?.close()
            songs.forEach { $0.close() }
        }
        for entry in lately { entry.task.cancel() }
        lately = []
        converted.forEach { try? FileManager.default.removeItem(at: $0) }
        converted = []
    }

    // ---------------------------------------------------------- sending --

    /** `song` as the other device hears of it. It may ask for the ones it heard of. */
    func ref(_ song: Song, karousel: Bool = false) -> SongRef {
        if !song.isForeign { offered[song.id] = song }
        return SongRef(song, onVisit: visit, karousel: karousel)
    }

    func offeredSong(_ id: String) -> Song? { offered[id] }

    /** Songs to be played over there, with addresses for the ones that can have one. */
    func pack(_ songs: [(song: Song, karousel: Bool)]) async -> Packed {
        var refs = songs.map { ref($0.song, karousel: $0.karousel) }
        var seen = Set<String>()
        let wanted = songs.map(\.song).filter { !$0.isForeign && seen.insert($0.id).inserted }.map(\.id)
        let links = await withTimeout(Self.linksWait) { await self.linksFor(wanted) } ?? [:]
        guard let end = links.values.first?.range(of: "/", options: .backwards), let any = links.values.first else { return Packed(refs: refs) }
        let base = String(any[..<end.upperBound])
        for at in refs.indices where refs[at].v != true {
            if let link = links[refs[at].id], link.hasPrefix(base) { refs[at].u = String(link.dropFirst(base.count)) }
        }
        return Packed(refs: refs, base: base)
    }

    /** Addresses made so far, by library and song. */
    private var links: [String: (url: String, until: Date)] = [:]

    private func linksFor(_ ids: [String]) async -> [String: String] {
        guard !ids.isEmpty, !graph.isLocal, let library = graph.auth.active?.id, let client = graph.auth.client else { return [:] }
        func known(_ id: String) -> String? { links["\(library):\(id)"].flatMap { $0.until > Date() ? $0.url : nil } }
        let missing = ids.filter { known($0) == nil }
        await withTaskGroup(of: Void.self) { group in
            for from in stride(from: 0, to: missing.count, by: Self.inAShare) {
                let part = Array(missing[from..<min(missing.count, from + Self.inAShare)])
                group.addTask { await self.share(part, library, client) }
            }
        }
        return Dictionary(ids.compactMap { id in known(id).map { (id, $0) } }, uniquingKeysWith: { first, _ in first })
    }

    /** Without share links from this server, the music goes directly. */
    private func share(_ ids: [String], _ library: String, _ client: SubsonicClient) async {
        let until = Date().addingTimeInterval(Self.linkSeconds)
        guard let share = try? await client.createShare(ids, description: "Konnekt · \(peerName)", expires: Int64(until.timeIntervalSince1970 * 1000)) else { return }
        made(library, share.id)
        guard let list = try? await client.sharePlaylist(share.id) else { return }
        for (id, url) in ShareLinks.addresses(in: list, server: client.baseUrl) {
            // Not to the last minute: a long queue plays on for a while.
            links["\(library):\(id)"] = (url, until.addingTimeInterval(-Self.linkSeconds / 2))
        }
    }

    // ---------------------------------------------------------- hearing --

    private var songs: [IncomingSong] = []
    /** Servers that can't be reached from here, and until when that is believed. */
    private var away: [String: Date] = [:]
    /** Addresses that were tried a moment ago and work. */
    private var fine: [String: Date] = [:]
    /** Songs whose address the player got nowhere with. */
    private var useless: Set<String> = []

    /** An address the player here could do something with. */
    private func usable(_ song: Song) -> URL? {
        guard let from = song.kultrVisit, let link = from.link, !useless.contains(from.id) else { return nil }
        let suffix = song.suffix?.lowercased() ?? ""
        return suffix.isEmpty || Self.formats.contains(suffix) ? URL(string: link) : nil
    }

    /** `song`'s address, if it works from here. */
    func address(of song: Song) async -> URL? {
        guard let url = usable(song), await works(url) else { return nil }
        return url
    }

    /** The player got nowhere with the address. False when it wasn't using one. */
    func addressFailed(_ song: Song) -> Bool {
        guard usable(song) != nil, let id = song.kultrVisit?.id else { return false }
        useless.insert(id)
        return true
    }

    /** The song straight from the other device. */
    func incoming(_ id: String) -> IncomingSong {
        if let song = songs.first(where: { $0.id == id }), queue.sync(execute: { !song.dead }) { return song }
        let song = IncomingSong(taker, folder: Self.folder, id: id, formats: Self.formats)
        songs.append(song)
        while songs.count > Self.kept {
            let old = songs.removeFirst()
            queue.async { old.close() }
        }
        return song
    }

    /** Whether a song can be had right now, one way or the other. */
    func reach(_ song: Song) async -> Bool {
        if await address(of: song) != nil { return true }
        guard let id = song.kultrVisit?.id else { return false }
        return (try? await incoming(id).open()) != nil
    }

    private static let quick: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = linkTestSeconds
        return URLSession(configuration: config)
    }()

    private func works(_ url: URL) async -> Bool {
        let link = url.absoluteString
        guard let server = ShareLinks.server(of: link) else { return false }
        if let until = away[server], until > Date() { return false }
        if let until = fine[link], until > Date() { return true }
        var request = Self.request(url)
        request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        do {
            let (bytes, response) = try await Self.quick.bytes(for: request)
            bytes.task.cancel()
            let works = Self.isMusic(response)
            if works { fine[link] = Date().addingTimeInterval(Self.fineForSeconds) }
            return works
        } catch {
            // The player may have moved on, which says nothing about the server.
            if !Task.isCancelled { away[server] = Date().addingTimeInterval(Self.badForSeconds) }
            return false
        }
    }

    private nonisolated static func request(_ url: URL, from: Int64 = 0) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("Kultr-iOS/\(appVersion)", forHTTPHeaderField: "User-Agent")
        if from > 0 { request.setValue("bytes=\(from)-", forHTTPHeaderField: "Range") }
        return request
    }

    private nonisolated static func isMusic(_ response: URLResponse, from: Int64 = 0) -> Bool {
        guard let http = response as? HTTPURLResponse else { return false }
        return (from > 0 ? http.statusCode == 206 : (200..<300).contains(http.statusCode)) && ShareLinks.isMusic(http.value(forHTTPHeaderField: "Content-Type"))
    }

    // ----------------------------------------------------------- giving --

    private var lately: [(key: String, task: Task<SongSource?, Never>)] = []
    private var converted: [URL] = []

    /** A song the other device asks for: only one it has heard of from here. */
    private func give(_ id: String, _ wanted: [String]) async -> SongSource? {
        guard let song = offered[id] else { return nil }
        let suffix = (SongRef(song, onVisit: visit).sf ?? "").lowercased()
        let asIs = suffix.isEmpty || wanted.isEmpty || wanted.contains(suffix)
        let file = LocalLibrary.isLocal(song) ? graph.local.fileURL(song) : graph.offline.fileFor(song.id)
        if let file {
            // A downloaded copy may be of another kind than the song on the server.
            let kind = file.pathExtension.lowercased()
            let fits = kind == (song.suffix ?? kind).lowercased() ? asIs : wanted.isEmpty || wanted.contains(kind)
            if fits, let source = SongSource(file: file, type: song.contentType.flatMap { kind == song.suffix?.lowercased() ? $0 : nil } ?? "audio/\(kind)") { return source }
        }
        let key = "\(id):\(asIs)"
        if let known = lately.first(where: { $0.key == key }) { return await known.task.value }
        let task = Task { await self.make(song, suffix, asIs: asIs, file: file, wanted: wanted) }
        lately = lately.suffix(1) + [(key, task)]
        let source = await task.value
        if source == nil { lately.removeAll { $0.key == key } }
        return source
    }

    /** The song from this device's own server, as it is there; or converted, by the iPhone or the server, when the other end can't play the file. */
    private func make(_ song: Song, _ suffix: String, asIs: Bool, file: URL?, wanted: [String]) async -> SongSource? {
        if let file, wanted.contains("m4a"), let made = await Self.toAac(file) { return keep(made, type: "audio/mp4") }
        guard !graph.isLocal, let client = graph.auth.client else { return nil }
        let limit = graph.settings.current.bitrateFor(metered: graph.network.isMetered)
        if asIs, limit == 0, let size = song.size, size > 0, let url = client.streamUrl(song.id, format: "raw") {
            return SongSource(size: size, type: "audio/\(suffix)") { from in try await Self.stream(url, from) }
        }
        // Converted by the server, whose size nobody knows before it is done.
        guard let url = client.streamUrl(song.id, maxBitRate: limit > 0 ? limit : 320, format: "mp3"),
              let (loaded, response) = try? await URLSession.shared.download(for: Self.request(url)), Self.isMusic(response)
        else { return nil }
        let made = Self.newFile("mp3")
        guard (try? FileManager.default.moveItem(at: loaded, to: made)) != nil else { return nil }
        return keep(made, type: "audio/mpeg")
    }

    private func keep(_ file: URL, type: String) -> SongSource? {
        converted.append(file)
        while converted.count > Self.kept { try? FileManager.default.removeItem(at: converted.removeFirst()) }
        return SongSource(file: file, type: type)
    }

    private nonisolated static func newFile(_ kind: String) -> URL {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("given-\(UUID().uuidString).\(kind)")
    }

    /** What most devices can't play (Apple Lossless, AIFF), as AAC. */
    private nonisolated static func toAac(_ file: URL) async -> URL? {
        guard let export = AVAssetExportSession(asset: AVURLAsset(url: file), presetName: AVAssetExportPresetAppleM4A) else { return nil }
        let made = newFile("m4a")
        do {
            try await export.export(to: made, as: .m4a)
            return made
        } catch {
            try? FileManager.default.removeItem(at: made)
            return nil
        }
    }

    private final class Reader: @unchecked Sendable {
        private var bytes: URLSession.AsyncBytes.Iterator

        init(_ bytes: URLSession.AsyncBytes) { self.bytes = bytes.makeAsyncIterator() }

        func next() async throws -> Data? {
            var from = bytes
            var piece: [UInt8] = []
            piece.reserveCapacity(SongSource.piece)
            while piece.count < SongSource.piece, let byte = try await from.next() { piece.append(byte) }
            bytes = from
            return piece.isEmpty ? nil : Data(piece)
        }
    }

    private nonisolated static func stream(_ url: URL, _ from: Int64) async throws -> SongSource.Pieces {
        let (bytes, response) = try await URLSession.shared.bytes(for: request(url, from: from))
        guard isMusic(response, from: from) else {
            bytes.task.cancel()
            throw URLError(.badServerResponse)
        }
        let reader = Reader(bytes)
        return { try await reader.next() }
    }

    /** Takes back share links nobody needs any more. Gives the ones that are left to do later. */
    static func takeBack(_ client: SubsonicClient, _ shares: [String]) async -> [String] {
        for (at, id) in shares.enumerated() {
            do {
                try await client.deleteShare(id)
            } catch is NetworkError {
                // A server that is away gets another go later.
                return Array(shares[at...])
            } catch {
                // Not there any more is fine too.
            }
        }
        return []
    }
}

/** A song of somebody else's for the player here: from its address, or without one straight from the device it is on. */
@MainActor
struct VisitorSong {
    let visit: Visit
    let song: Song

    static let ended = "This song was on a device that isn't connected any more."

    /** Where the song can be streamed from right now, or nil: then `incoming` has it. */
    func address() async -> URL? { await visit.music.address(of: song) }

    func addressFailed() -> Bool { visit.music.addressFailed(song) }

    var incoming: IncomingSong? { song.kultrVisit.map { visit.music.incoming($0.id) } }

    /** What to tell the person about it. */
    func explain(_ error: Error) -> String {
        let why = (error as? SongTrouble)?.why
        if visit.over || why == "gone" { return Self.ended }
        if why == "unreachable" {
            return "No way to \(visit.peer.name) right now: its server can't be reached from here, and neither can the device itself."
        }
        return "\(visit.peer.name) couldn't send this song."
    }
}
