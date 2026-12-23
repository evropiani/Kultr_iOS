import XCTest
@testable import KultrCore

/** Replacing a song's file with the connection dropping at every step, before and after the step went through. */
final class FileSwapTests: XCTestCase {
    private struct Dropped: Error {}

    /** A server whose connection drops at call [dropAt], for [downFor] tries to get back in. */
    private final class Server: SwapFiles {
        var files: [String: String]
        var calls = 0
        private let dropAt: Int
        private let applied: Bool
        private var downFor: Int
        private let refused: Bool
        private var up = true

        init(_ files: [String: String], dropAt: Int = .max, applied: Bool = false, downFor: Int = 0, refused: Bool = false) {
            self.files = files
            self.dropAt = dropAt
            self.applied = applied
            self.downFor = downFor
            self.refused = refused
        }

        private func run<T>(_ work: () throws -> T) throws -> T {
            guard up else { throw Dropped() }
            calls += 1
            if calls == dropAt {
                up = false
                if applied { _ = try work() }
                throw Dropped()
            }
            return try work()
        }

        func exactSize(_ path: String) async throws -> Int64? { try run { files[path].map { Int64($0.count) } } }

        func rename(_ from: String, to: String) async throws {
            try run {
                if refused && from == upload { throw Dropped() }
                guard let file = files[from], files[to] == nil else { throw Dropped() }
                files[from] = nil
                files[to] = file
            }
        }

        func remove(_ path: String) async throws {
            try run { if files.removeValue(forKey: path) == nil { throw Dropped() } }
        }

        func reconnect() async throws {
            downFor -= 1
            if downFor >= 0 { throw Dropped() }
            up = true
        }
    }

    private static let target = "/m/song.mp3"
    private static let upload = "/m/.song.mp3.kultr-upload"
    private static let old = "/m/.song.mp3.kultr-old"
    private let fresh = [FileSwapTests.target: "ORIGINAL", FileSwapTests.upload: "fresh"]

    private func swap(_ server: Server) async -> Swap {
        await FileSwap(files: server, target: Self.target, upload: Self.upload, old: Self.old, bytes: 5, pause: { _ in }).run()
    }

    func testADroppedConnectionEndsDoneOrUndone() async {
        let plain = Server(fresh)
        let whole = await swap(plain)
        XCTAssertEqual(whole, .done)
        XCTAssertEqual(plain.files, [Self.target: "fresh"])
        for applied in [false, true] {
            for step in 1...plain.calls {
                let server = Server(fresh, dropAt: step, applied: applied)
                let end = await swap(server)
                XCTAssertNotEqual(end, .unsure, "step \(step), applied \(applied)")
                XCTAssertEqual(server.files[Self.target], end == .done ? "fresh" : "ORIGINAL", "step \(step), applied \(applied)")
                XCTAssertNil(server.files[Self.upload], "step \(step), applied \(applied)")
            }
        }
    }

    func testAServerThatStaysAwayIsNeverCalledUnchanged() async {
        let plain = Server(fresh)
        _ = await swap(plain)
        for applied in [false, true] {
            for step in 1...plain.calls {
                let server = Server(fresh, dropAt: step, applied: applied, downFor: 99)
                let end = await swap(server)
                XCTAssertNotEqual(end, .unchanged)
                if end == .done { XCTAssertEqual(server.files[Self.target], "fresh") }
            }
        }
    }

    func testARefusedRenameIsUndone() async {
        let server = Server(fresh, refused: true)
        let end = await swap(server)
        XCTAssertEqual(end, .unchanged)
        XCTAssertEqual(server.files[Self.target], "ORIGINAL")
    }

    func testAMissingSongCanBePutBack() async {
        let server = Server([Self.old: "ORIGINAL", Self.upload: "fresh"])
        let end = await swap(server)
        XCTAssertEqual(end, .done)
        XCTAssertEqual(server.files[Self.target], "fresh")
        XCTAssertNil(server.files[Self.upload])
    }
}
