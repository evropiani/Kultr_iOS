import Foundation

/*
 * Music straight from one device to the other, for when it can't be fetched
 * from a server: a WebRTC data channel, which finds a way between two
 * networks and is encrypted by itself. The two agree on it through their
 * visit's room.
 *
 * The device that wants to hear asks, over the channel:
 *   {"r":1,"id":"song","from":0,"f":["mp3","flac"]}    song `id` from byte `from`
 *   {"r":1,"stop":true}                                 no more of it
 * and the other one answers:
 *   {"r":1,"ok":true,"size":123,"type":"audio/mpeg"}    then binary messages: the
 *     number of the request (4 bytes, big-endian) and up to 16 KB of the file
 *   {"r":1,"end":true}
 *   {"r":1,"ok":false,"why":"missing"}
 */

/** What Kultr needs from WebRTC, so everything else can be tried out without it. */
protocol DirectConnections: AnyObject, Sendable {
    /** The end that wants to hear: a new connection with a channel for the music. Nil when WebRTC doesn't start. */
    func offer(_ events: DirectEvents) -> DirectConnection?

    /** The end that has the music, for an offer that came in. */
    func answer(_ offer: String, _ events: DirectEvents) -> DirectConnection?
}

/** Every call may come from any thread. */
protocol DirectConnection: AnyObject, Sendable {
    var isOpen: Bool { get }

    /** Bytes that haven't left yet. */
    var waiting: Int { get }

    /** The offer or the answer, with all of this device's addresses in it. Nil when there is none. */
    func describe() async -> String?

    /** The other end's answer to the offer. */
    func answered(_ answer: String)
    func send(_ text: String)
    func send(_ bytes: Data)
    func close()
}

/** What happens on a connection, one after the other, on a thread of its own. */
struct DirectEvents: Sendable {
    var open: @Sendable () -> Void
    var text: @Sendable (String) -> Void
    var bytes: @Sendable (Data) -> Void

    /** It failed, or the other end closed it. */
    var closed: @Sendable () -> Void
}

/** A song's file, or the song converted: what is sent over a direct connection. */
struct SongSource: Sendable {
    /** Gives the next bytes each time, up to 16 KB, and nil at the end. */
    typealias Pieces = @Sendable () async throws -> Data?

    let size: Int64
    let type: String
    let open: @Sendable (_ from: Int64) async throws -> Pieces

    static let piece = 16 * 1024

    init(size: Int64, type: String, open: @escaping @Sendable (_ from: Int64) async throws -> Pieces) {
        self.size = size
        self.type = type
        self.open = open
    }

    /** A file on this device. Nil when it isn't there. */
    init?(file: URL, type: String) {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value, size > 0 else { return nil }
        self.init(size: size, type: type) { from in
            let handle = try FileHandle(forReadingFrom: file)
            try handle.seek(toOffset: UInt64(from))
            return {
                guard let data = try handle.read(upToCount: Self.piece), !data.isEmpty else {
                    try? handle.close()
                    return nil
                }
                return data
            }
        }
    }
}

private struct Wanted: Codable {
    var r: Int
    var id: String?
    var from: Int64?
    var f: [String]?
    var stop: Bool?
}

private struct Answered: Codable {
    var r: Int
    var ok: Bool?
    var size: Int64?
    var type: String?
    var end: Bool?
    var why: String?
}

private func text(_ value: some Encodable) -> String {
    (try? JSONEncoder().encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
}

private let connectSeconds = 12.0
private let highWater = 1024 * 1024

// ------------------------------------------------------------- wanting it --

/** The end that hears the music: asks for songs, and connects when it has to. Everything happens on `queue`. */
final class Taker: @unchecked Sendable {
    struct Request {
        /** The file's size and what kind it is, or nil and why there is none. */
        var head: (_ size: Int64?, _ type: String?, _ why: String?) -> Void
        var piece: (Data) -> Void
        var end: (_ whole: Bool) -> Void
    }

    let queue: DispatchQueue
    private let connections: DirectConnections?
    private let signal: @Sendable (_ attempt: Int, _ offer: String) -> Void
    private var connection: DirectConnection?
    private var attempt = 0
    /** Who waits for the connection that is being made. */
    private var opening: [(Bool) -> Void] = []
    private var count = 0
    private var requests: [Int: Request] = [:]
    private var over = false

    init(_ connections: DirectConnections?, queue: DispatchQueue, signal: @escaping @Sendable (_ attempt: Int, _ offer: String) -> Void) {
        self.connections = connections
        self.queue = queue
        self.signal = signal
    }

    func connect(_ then: @escaping (Bool) -> Void) {
        if over { return then(false) }
        if opening.isEmpty, connection?.isOpen == true { return then(true) }
        opening.append(then)
        if opening.count == 1 { open() }
    }

    private func open() {
        drop()
        let mine = Int.random(in: 1..<Int(Int32.max))
        attempt = mine
        let made = connections?.offer(DirectEvents(
            open: { [weak self] in self?.during(mine) { $0.opened(mine, true) } },
            text: { [weak self] text in self?.during(mine) { $0.read(text) } },
            bytes: { [weak self] bytes in self?.during(mine) { $0.read(bytes) } },
            closed: { [weak self] in self?.during(mine) { $0.opened(mine, false) } }
        ))
        guard let made else { return opened(mine, false) }
        connection = made
        Task { [weak self] in
            let offer = await made.describe()
            self?.during(mine) { me in
                guard let offer else { return me.opened(mine, false) }
                me.signal(mine, offer)
                me.queue.asyncAfter(deadline: .now() + connectSeconds) { [weak me] in
                    if !made.isOpen { me?.opened(mine, false) }
                }
            }
        }
    }

    /** Does `work` on the queue, unless another attempt has begun by then. */
    private func during(_ which: Int, _ work: @escaping @Sendable (Taker) -> Void) {
        queue.async { [weak self] in
            if let self, self.attempt == which { work(self) }
        }
    }

    /** It is open, or it isn't going to be, or not any more. */
    private func opened(_ which: Int, _ well: Bool) {
        guard attempt == which else { return }
        // First, because whoever loses its song by this may ask for a new connection at once.
        let waiting = opening
        opening = []
        if !well { drop() }
        for then in waiting { then(well) }
    }

    /** The answer to the offer. */
    func heard(_ attempt: Int, _ answer: String) {
        if self.attempt == attempt { connection?.answered(answer) }
    }

    /** Asks for a song from byte `from` on. What comes back stops it. */
    func ask(_ id: String, from: Int64, formats: [String], _ request: Request) -> () -> Void {
        count += 1
        let r = count
        requests[r] = request
        let through = connection
        through?.send(text(Wanted(r: r, id: id, from: from, f: formats)))
        return { [weak self] in
            if self?.requests.removeValue(forKey: r) != nil, through?.isOpen == true { through?.send(text(Wanted(r: r, stop: true))) }
        }
    }

    private func read(_ text: String) {
        guard let answer = try? JSONDecoder().decode(Answered.self, from: Data(text.utf8)) else { return }
        let last = answer.end == true || answer.ok != true
        guard let request = last ? requests.removeValue(forKey: answer.r) : requests[answer.r] else { return }
        if answer.end == true {
            request.end(true)
        } else if answer.ok == true {
            request.head(answer.size, answer.type, nil)
        } else {
            request.head(nil, nil, answer.why ?? "failed")
        }
    }

    private func read(_ bytes: Data) {
        guard bytes.count >= 4 else { return }
        requests[Int(bytes.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) })]?.piece(bytes.dropFirst(4))
    }

    private func drop() {
        attempt = 0
        let old = connection
        connection = nil
        let waiting = requests.values
        requests = [:]
        old?.close()
        for request in waiting { request.end(false) }
    }

    /** For good. */
    func close() {
        over = true
        drop()
        let waiting = opening
        opening = []
        for then in waiting { then(false) }
    }
}

// -------------------------------------------------------------- giving it --

/** The end that has the music: answers offers and sends what is asked for. Everything happens on `queue`. */
final class Giver: @unchecked Sendable {
    private let queue: DispatchQueue
    private let connections: DirectConnections?
    private let signal: @Sendable (_ attempt: Int, _ answer: String) -> Void
    /** The other end is connected, or isn't any more. */
    private let serving: @Sendable (Bool) -> Void
    /** The song `id` as one of these formats, or nil when there is none to give. */
    private let source: @Sendable (_ id: String, _ formats: [String]) async -> SongSource?
    private var connection: DirectConnection?
    private var attempt = 0
    private var sending: [Int: Task<Void, Never>] = [:]

    init(
        _ connections: DirectConnections?, queue: DispatchQueue,
        signal: @escaping @Sendable (_ attempt: Int, _ answer: String) -> Void,
        serving: @escaping @Sendable (Bool) -> Void,
        source: @escaping @Sendable (_ id: String, _ formats: [String]) async -> SongSource?
    ) {
        self.connections = connections
        self.queue = queue
        self.signal = signal
        self.serving = serving
        self.source = source
    }

    func heard(_ attempt: Int, _ offer: String) {
        close()
        self.attempt = attempt
        let made = connections?.answer(offer, DirectEvents(
            open: { [weak self] in self?.during(attempt) { $0.serving(true) } },
            text: { [weak self] text in self?.during(attempt) { $0.asked(text) } },
            bytes: { _ in },
            closed: { [weak self] in self?.during(attempt) { $0.close() } }
        ))
        guard let made else { return }
        connection = made
        Task { [weak self] in
            let answer = await made.describe()
            self?.during(attempt) { me in
                if let answer { me.signal(attempt, answer) } else { me.close() }
            }
        }
    }

    /** Does `work` on the queue, unless another attempt has begun by then. */
    private func during(_ which: Int, _ work: @escaping @Sendable (Giver) -> Void) {
        queue.async { [weak self] in
            if let self, self.attempt == which { work(self) }
        }
    }

    private func asked(_ text: String) {
        guard let connection, let wanted = try? JSONDecoder().decode(Wanted.self, from: Data(text.utf8)) else { return }
        if wanted.stop == true {
            sending.removeValue(forKey: wanted.r)?.cancel()
            return
        }
        guard let id = wanted.id else { return }
        let source = source
        sending[wanted.r]?.cancel()
        let attempt = attempt
        sending[wanted.r] = Task.detached(priority: .userInitiated) { [weak self] in
            await Self.send(through: connection, wanted, id, source)
            // Cancelled ones are off the list already, and the number may be in use again.
            if !Task.isCancelled { self?.during(attempt) { $0.sending[wanted.r] = nil } }
        }
    }

    private static func send(
        through: DirectConnection, _ wanted: Wanted, _ id: String, _ source: @Sendable (String, [String]) async -> SongSource?
    ) async {
        func tell(_ answer: Answered) {
            if through.isOpen, !Task.isCancelled { through.send(text(answer)) }
        }
        guard let file = await source(id, wanted.f ?? []) else { return tell(Answered(r: wanted.r, ok: false, why: "missing")) }
        do {
            let pieces = try await file.open(min(max(0, wanted.from ?? 0), file.size))
            tell(Answered(r: wanted.r, ok: true, size: file.size, type: file.type))
            let number = withUnsafeBytes(of: UInt32(truncatingIfNeeded: wanted.r).bigEndian) { Data($0) }
            while let piece = try await pieces() {
                // Not more on its way than the network takes.
                while through.isOpen, through.waiting > highWater { try await Task.sleep(nanoseconds: 20_000_000) }
                guard through.isOpen, !Task.isCancelled else { return }
                through.send(number + piece)
            }
            tell(Answered(r: wanted.r, end: true))
        } catch {
            tell(Answered(r: wanted.r, ok: false, why: "failed"))
        }
    }

    func close() {
        guard let old = connection else { return }
        connection = nil
        attempt = 0
        for task in sending.values { task.cancel() }
        sending = [:]
        old.close()
        serving(false)
    }
}

// ------------------------------------------------------ a song on its way --

/** Why a song can't be had: `unreachable`, `missing`, `failed` or `gone`. */
struct SongTrouble: Error, Equatable {
    let why: String
}

/**
 * A song coming in from the other device, kept in a file while it plays. It
 * is read like any file: whoever wants a part of it hears back once that is
 * there, and a jump ahead is fetched from that place on.
 */
final class IncomingSong: @unchecked Sendable {
    private final class Fetch {
        /** Where its next bytes go. */
        var at: Int64
        var stop: (() -> Void)?

        init(at: Int64) { self.at = at }
    }

    private final class Reader {
        let from: Int64
        let count: Int
        /** It has had its second go. */
        var again = false
        let done: (Result<Data, SongTrouble>) -> Void

        init(from: Int64, count: Int, done: @escaping (Result<Data, SongTrouble>) -> Void) {
            self.from = from
            self.count = count
            self.done = done
        }
    }

    /** How far ahead of what is arriving a reader may be before the song is asked for from there. */
    static let leap: Int64 = 512 * 1024
    private static let tries = 5
    /** No song is larger than that, whatever the other end says. */
    private static let largest: Int64 = 1024 * 1024 * 1024

    let id: String
    /** What kind of file it is, as the other device says; known once `open` has answered. */
    private(set) var type: String?
    private let taker: Taker
    private let formats: [String]
    private let path: URL
    private var queue: DispatchQueue { taker.queue }

    private var size: Int64 = 0
    private var file: FileHandle?
    /** The parts that are here, in order. */
    private var have: [Range<Int64>] = []
    /** What is being fetched. */
    private var job: Fetch?
    private var broken: String?
    private var failed = 0
    private var gone = false
    /** Who waits for a part, the latest last: that one decides where to fetch from. */
    private var readers: [Reader] = []
    private var openers: [(Result<Int64, SongTrouble>) -> Void] = []

    init(_ taker: Taker, folder: URL, id: String, formats: [String]) {
        self.taker = taker
        self.id = id
        self.formats = formats
        path = folder.appendingPathComponent("song-\(UUID().uuidString)")
    }

    /** Not to be had, or let go of. On the queue. */
    var dead: Bool { gone || (broken != nil && job == nil) }

    /** The song's size, once the other device has said it. Throws a `SongTrouble` when it can't be had. */
    func open() async throws -> Int64 {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                openers.append { continuation.resume(with: $0) }
                if size == 0, job == nil, broken == nil, !gone { fetch(from: 0) }
                news()
            }
        }
    }

    /** At least one byte from `from` on, up to `count`; none at the end. */
    func read(from: Int64, count: Int) async throws -> Data {
        let ticket = Ticket()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                queue.async { [self] in
                    let reader = Reader(from: from, count: count) { continuation.resume(with: $0) }
                    ticket.reader = reader
                    readers.append(reader)
                    if ticket.cancelled { letGo(ticket) } else { news() }
                }
            }
        } onCancel: {
            queue.async { [self] in letGo(ticket) }
        }
    }

    /** One call of `read`, for taking it back. On the queue. */
    private final class Ticket: @unchecked Sendable {
        var reader: Reader?
        var cancelled = false
    }

    private func letGo(_ ticket: Ticket) {
        ticket.cancelled = true
        guard let reader = ticket.reader, let at = readers.firstIndex(where: { $0 === reader }) else { return }
        readers.remove(at: at)
        reader.done(.failure(SongTrouble(why: "gone")))
        // Someone else may have waited for a turn.
        news()
    }

    private var telling = false
    private var stale = false

    /** Something changed: whoever can be answered is, and the last one says where to go on. */
    private func news() {
        guard !telling else {
            stale = true
            return
        }
        telling = true
        repeat {
            stale = false
            tell()
        } while stale
        telling = false
    }

    private func tell() {
        if size > 0 || gone || broken != nil {
            let answer: Result<Int64, SongTrouble> = gone ? .failure(SongTrouble(why: "gone")) : size > 0 ? .success(size) : .failure(SongTrouble(why: broken!))
            let waiting = openers
            openers = []
            for done in waiting { done(answer) }
        }
        for reader in readers {
            if let answer = answer(for: reader) {
                readers.removeAll { $0 === reader }
                reader.done(answer)
            }
        }
        guard let last = readers.last else { return }
        if broken != nil, job == nil {
            // One more go: the two may have found each other again.
            broken = nil
            for reader in readers { reader.again = true }
            fetch(from: last.from)
        } else if job == nil || last.from < job!.at || last.from > job!.at + Self.leap {
            fetch(from: last.from)
        }
    }

    private func answer(for reader: Reader) -> Result<Data, SongTrouble>? {
        if gone { return .failure(SongTrouble(why: "gone")) }
        if size > 0, reader.from >= size { return .success(Data()) }
        let count = min(Int64(reader.count), end(of: reader.from) - reader.from)
        if count > 0, let file {
            do {
                try file.seek(toOffset: UInt64(reader.from))
                guard let data = try file.read(upToCount: Int(count)), !data.isEmpty else { return .failure(SongTrouble(why: "failed")) }
                return .success(data)
            } catch {
                return .failure(SongTrouble(why: "failed"))
            }
        }
        if let broken, job == nil, reader.again { return .failure(SongTrouble(why: broken)) }
        return nil
    }

    private func fetch(from: Int64) {
        job?.stop?()
        let mine = Fetch(at: from)
        job = mine
        taker.connect { [weak self] connected in
            guard let self, self.job === mine else { return }
            guard connected else { return self.fail("unreachable") }
            mine.stop = self.taker.ask(self.id, from: from, formats: self.formats, self.request(mine, from))
        }
    }

    private func request(_ mine: Fetch, _ from: Int64) -> Taker.Request {
        Taker.Request(
            head: { [weak self] size, type, why in
                guard let self, self.job === mine else { return }
                guard let size, size > 0, size <= Self.largest else { return self.fail(why ?? "failed") }
                if self.size == 0 {
                    self.type = type
                    self.begin(size)
                } else if self.size != size {
                    // Not the file it was a moment ago.
                    self.fail("failed")
                }
            },
            piece: { [weak self] bytes in
                guard let self, self.job === mine else { return }
                self.arrived(mine, bytes)
            },
            end: { [weak self] whole in
                guard let self, self.job === mine else { return }
                self.job = nil
                if let next = self.gap() {
                    // Cut off: again from where it stopped, a few times.
                    if !whole { self.failed += 1 }
                    if whole ? next != from : self.failed < Self.tries { self.fetch(from: next) } else { return self.fail("failed") }
                }
                self.news()
            }
        )
    }

    private func begin(_ whole: Int64) {
        try? FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: path.path, contents: nil)
        guard let handle = try? FileHandle(forUpdating: path) else { return fail("failed") }
        file = handle
        size = whole
        news()
    }

    private func fail(_ why: String) {
        let old = job
        job = nil
        broken = why
        old?.stop?()
        news()
    }

    private func arrived(_ mine: Fetch, _ bytes: Data) {
        guard let file else { return }
        failed = 0
        let from = mine.at
        let count = min(size - from, Int64(bytes.count))
        guard count > 0 else { return }
        do {
            try file.seek(toOffset: UInt64(from))
            try file.write(contentsOf: bytes.prefix(Int(count)))
        } catch {
            // No room left on the device.
            return fail("failed")
        }
        let to = from + count
        mine.at = to
        have = Self.joined(have, from..<to)
        // What follows is here already: go on where something is missing.
        if end(of: to) - to > Self.leap / 4 {
            if let next = gap() {
                fetch(from: next)
            } else {
                mine.stop?()
                job = nil
            }
        }
        news()
    }

    /** The next place something is missing, after where it is being read if there is one. */
    private func gap() -> Int64? {
        guard size > 0 else { return 0 }
        let after = end(of: readers.last?.from ?? 0)
        if after < size { return after }
        let first = end(of: 0)
        return first < size ? first : nil
    }

    /** How far the part that contains `from` reaches; `from` itself when nothing is there. */
    private func end(of from: Int64) -> Int64 { have.first { $0.contains(from) }?.upperBound ?? from }

    func close() {
        guard !gone else { return }
        gone = true
        job?.stop?()
        job = nil
        try? file?.close()
        file = nil
        try? FileManager.default.removeItem(at: path)
        news()
    }

    static func joined(_ parts: [Range<Int64>], _ more: Range<Int64>) -> [Range<Int64>] {
        var out: [Range<Int64>] = []
        for part in (parts + [more]).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = out.last, part.lowerBound <= last.upperBound {
                out[out.count - 1] = last.lowerBound..<max(last.upperBound, part.upperBound)
            } else {
                out.append(part)
            }
        }
        return out
    }
}
