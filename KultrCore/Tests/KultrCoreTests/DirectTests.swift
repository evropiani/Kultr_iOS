import XCTest
@testable import KultrCore

/** Music straight from one device to the other, without WebRTC: what is asked for, what comes, and what happens when it doesn't. */
final class DirectTests: XCTestCase {
    /** Two ends that find each other by a number, in order and on a thread of their own, like WebRTC's. */
    private final class Pretend: DirectConnections, @unchecked Sendable {
        final class End: DirectConnection, @unchecked Sendable {
            let events: DirectEvents
            let thread: DispatchQueue
            let name: String
            weak var other: End?
            var isOpen = false
            var waiting: Int { 0 }

            init(_ events: DirectEvents, _ thread: DispatchQueue, _ name: String) {
                self.events = events
                self.thread = thread
                self.name = name
            }

            func describe() async -> String? { name }
            func answered(_ answer: String) {}
            func send(_ text: String) { thread.async { [self] in if isOpen { other?.events.text(text) } } }
            func send(_ bytes: Data) { thread.async { [self] in if isOpen { other?.events.bytes(bytes) } } }
            func close() {
                thread.async { [self] in
                    let there = other
                    isOpen = false
                    other = nil
                    if there?.isOpen == true {
                        there?.isOpen = false
                        there?.events.closed()
                    }
                }
            }
        }

        let thread = DispatchQueue(label: "pretend")
        var works = true
        private(set) var ends: [String: End] = [:]
        private(set) var offers = 0

        func offer(_ events: DirectEvents) -> DirectConnection? {
            thread.sync {
                offers += 1
                let end = End(events, thread, "offer \(offers)")
                ends[end.name] = end
                return end
            }
        }

        func answer(_ offer: String, _ events: DirectEvents) -> DirectConnection? {
            thread.sync {
                guard works, let there = ends[offer] else { return nil }
                let end = End(events, thread, "answer")
                ends[end.name] = end
                end.other = there
                there.other = end
                thread.async {
                    end.isOpen = true
                    there.isOpen = true
                    end.events.open()
                    there.events.open()
                }
                return end
            }
        }

        /** The network goes. */
        func cut() {
            thread.sync {
                for end in ends.values where end.isOpen {
                    end.isOpen = false
                    end.events.closed()
                }
            }
        }
    }

    private static func music(_ size: Int) -> Data { Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 / 256) }) }

    private var folder: URL!
    private let pretend = Pretend()
    private let queue = DispatchQueue(label: "direct")
    private var taker: Taker!
    private var giver: Giver!
    private let asked = Counter()

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [Int64] = []
        func add(_ value: Int64) { lock.withLock { all.append(value) } }
        var values: [Int64] { lock.withLock { all } }
    }

    private final class Place: @unchecked Sendable {
        private var at: Int
        init(at: Int) { self.at = at }
        func next(in data: Data) -> Data? {
            guard at < data.count else { return nil }
            let piece = data[at..<min(at + SongSource.piece, data.count)]
            at += piece.count
            return Data(piece)
        }
    }

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("direct-\(UUID().uuidString)")
        let queue = queue
        let asked = asked
        // Either end hears what the other signals; here there is no messenger in between.
        final class Ends: @unchecked Sendable { var taker: Taker?; var giver: Giver? }
        let ends = Ends()
        taker = Taker(pretend, queue: queue) { attempt, offer in queue.async { ends.giver?.heard(attempt, offer) } }
        giver = Giver(
            pretend, queue: queue,
            signal: { attempt, answer in queue.async { ends.taker?.heard(attempt, answer) } },
            serving: { _ in },
            source: { id, formats in
                guard id != "missing", formats.contains("mp3") else { return nil }
                let data = Self.music(id == "long" ? 3_000_000 : 40_000)
                return SongSource(size: Int64(data.count), type: "audio/mpeg") { from in
                    asked.add(from)
                    let place = Place(at: Int(from))
                    return {
                        // A network isn't as quick as memory.
                        if data.count > 1_000_000 { try await Task.sleep(nanoseconds: 1_000_000) }
                        return place.next(in: data)
                    }
                }
            }
        )
        ends.taker = taker
        ends.giver = giver
    }

    override func tearDown() {
        queue.sync {
            taker.close()
            giver.close()
        }
        try? FileManager.default.removeItem(at: folder)
    }

    private func song(_ id: String) -> IncomingSong { IncomingSong(taker, folder: folder, id: id, formats: ["mp3"]) }

    private func whole(_ song: IncomingSong, from: Int64 = 0) async throws -> Data {
        var all = Data()
        while true {
            let next = try await song.read(from: from + Int64(all.count), count: 100_000)
            if next.isEmpty { return all }
            all += next
        }
    }

    private func assertTrouble(_ why: String, _ work: () async throws -> Void) async {
        do {
            try await work()
            XCTFail("no trouble at all")
        } catch {
            XCTAssertEqual((error as? SongTrouble)?.why, why)
        }
    }

    func testAWholeSong() async throws {
        let song = song("short")
        let size = try await song.open()
        XCTAssertEqual(size, 40_000)
        let got = try await whole(song)
        XCTAssertEqual(got, Self.music(40_000))
        // It is here now: nothing is fetched twice.
        let again = try await song.read(from: 39_990, count: 100)
        XCTAssertEqual(again, Self.music(40_000).suffix(10))
        XCTAssertEqual(asked.values, [0])
        queue.sync { song.close() }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
        await assertTrouble("gone") { _ = try await song.read(from: 0, count: 1) }
    }

    func testAJumpAheadIsFetchedFromThere() async throws {
        let song = song("long")
        _ = try await song.open()
        let end = try await song.read(from: 2_900_000, count: 1_000)
        XCTAssertEqual(end, Self.music(3_000_000)[2_900_000..<2_900_000 + end.count])
        // Then what is missing in between.
        let all = try await whole(song)
        XCTAssertEqual(all, Self.music(3_000_000))
        XCTAssertEqual(asked.values.prefix(2), [0, 2_900_000])
        XCTAssertLessThan(asked.values.count, 6)
        queue.sync { song.close() }
    }

    func testItGoesOnAfterADropout() async throws {
        let song = song("long")
        _ = try await song.read(from: 0, count: 1)
        pretend.cut()
        let all = try await whole(song)
        XCTAssertEqual(all, Self.music(3_000_000))
        XCTAssertEqual(pretend.offers, 2)
        queue.sync { song.close() }
    }

    func testAReaderThatGivesUpIsLetGo() async throws {
        let song = song("long")
        _ = try await song.open()
        let far = Task { try await song.read(from: 2_999_999, count: 1) }
        far.cancel()
        _ = try? await far.value
        let all = try await whole(song)
        XCTAssertEqual(all.count, 3_000_000)
        queue.sync { song.close() }
    }

    func testWhatCantBeHad() async throws {
        await assertTrouble("missing") { _ = try await song("missing").open() }
        let strange = IncomingSong(taker, folder: folder, id: "short", formats: ["ogg"])
        await assertTrouble("missing") { _ = try await strange.read(from: 0, count: 1) }
        XCTAssertTrue(queue.sync { strange.dead })
        // With nobody there, the end of the connection says so before the time is up.
        let alone = Taker(nil, queue: queue) { _, _ in }
        await assertTrouble("unreachable") { _ = try await IncomingSong(alone, folder: folder, id: "x", formats: []).open() }
    }

    func testAFileOnThisDevice() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("file.mp3")
        try Self.music(50_000).write(to: file)
        let source = try XCTUnwrap(SongSource(file: file, type: "audio/mpeg"))
        XCTAssertEqual(source.size, 50_000)
        let pieces = try await source.open(20_000)
        var all = Data()
        while let piece = try await pieces() {
            XCTAssertLessThanOrEqual(piece.count, SongSource.piece)
            all += piece
        }
        XCTAssertEqual(all, Self.music(50_000).suffix(30_000))
        XCTAssertNil(SongSource(file: folder.appendingPathComponent("none"), type: ""))
    }

    func testPartsThatMeetAreOne() {
        XCTAssertEqual(IncomingSong.joined([0..<10, 20..<30], 10..<20), [0..<30])
        XCTAssertEqual(IncomingSong.joined([0..<10], 20..<30), [0..<10, 20..<30])
        XCTAssertEqual(IncomingSong.joined([5..<30], 0..<10), [0..<30])
    }
}
