import Foundation

/** What putting an uploaded file in the place of the one on the server came to. */
enum Swap: Equatable, Sendable { case done, unchanged, unsure }

/** The connection dropped mid-swap and the server can't be asked how it ended: the copy of the original has to stay. */
struct SwapUnsureError: LocalizedError, Equatable {
    var errorDescription: String? {
        "The connection dropped while the file was being replaced, and the server can't be reached to see how it ended. The original is kept: once the server answers again, check the song, and put the original back under Settings → Song editing if it's missing."
    }
}

/** The few things [FileSwap] needs from a server. */
protocol SwapFiles: AnyObject {
    /** Nil only for a file that isn't there; throws when that can't be told. */
    func exactSize(_ path: String) async throws -> Int64?
    func rename(_ from: String, to: String) async throws
    func remove(_ path: String) async throws

    /** Opens a new connection in place of the one that may be gone. */
    func reconnect() async throws
}

/**
 * Putting an uploaded file in the place of the one on the server, for servers
 * that can't do it in one step (SFTP).
 *
 * The original steps aside, the new file takes its name, then the original
 * goes. When anything fails on the way, the files on the server are looked at
 * (over a new connection if that one is gone) and the swap is undone, or found
 * to be done. [Swap.unchanged] is only said when the original is seen in its
 * place, never on a guess: the copy of the original Kultr keeps is deleted on it.
 */
final class FileSwap {
    private let files: SwapFiles
    private let target: String
    private let upload: String
    private let old: String
    /** The size of the new file. */
    private let bytes: Int64
    private let pause: (Double) async -> Void
    /** Why it didn't go through at first, for the message. */
    private(set) var why: Error?

    init(
        files: SwapFiles, target: String, upload: String, old: String, bytes: Int64,
        pause: @escaping (Double) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
    ) {
        self.files = files
        self.target = target
        self.upload = upload
        self.old = old
        self.bytes = bytes
        self.pause = pause
    }

    func run() async -> Swap {
        do {
            // A song being put back may be missing there: then nothing steps aside,
            // and what an earlier, broken-off swap left as "old" stays until the end.
            if try await files.exactSize(target) != nil {
                try? await files.remove(old)
                try await files.rename(target, to: old)
            }
            try await files.rename(upload, to: target)
            try? await files.remove(old)
            return .done
        } catch {
            why = error
        }
        for attempt in 0..<3 {
            do {
                if attempt > 0 {
                    await pause(Double(attempt) * 1.5)
                    try await files.reconnect()
                }
                if let end = try await settle() { return end }
            } catch {
                // The server can't be asked right now: once more, over a new connection.
            }
        }
        return .unsure
    }

    private func settle() async throws -> Swap? {
        var there = try await files.exactSize(target)
        let aside = try await files.exactSize(old)
        let waiting = try await files.exactSize(upload)
        // Every step went through, only the answer got lost.
        if there == bytes && waiting == nil {
            try? await files.remove(old)
            return .done
        }
        if there == nil && aside != nil {
            try? await files.rename(old, to: target)
            there = try await files.exactSize(target)
        } else if there == nil && waiting != nil {
            // Nothing was there before (a song being put back): finish the job.
            try await files.rename(upload, to: target)
            return .done
        }
        if there == nil { return nil }
        if waiting != nil { try? await files.remove(upload) }
        return .unchanged
    }
}
