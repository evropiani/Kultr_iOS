import Foundation

/**
 * What to keep of a song: everything from [start] to [end], less the
 * sections that are cut out. Times are milliseconds of the original file.
 */
struct EditPlan: Equatable, Codable, Sendable {
    struct Cut: Equatable, Codable, Sendable, Identifiable {
        var id = UUID()
        var from: Int64
        var to: Int64

        var length: Int64 { to - from }
    }

    let durationMs: Int64
    var start: Int64
    var end: Int64
    var cuts: [Cut]

    /** The shortest song an edit may leave, and the shortest section worth cutting. */
    static let minimumResultMs: Int64 = 1_000
    static let minimumCutMs: Int64 = 100

    init(durationMs: Int64) {
        self.durationMs = max(0, durationMs)
        start = 0
        end = max(0, durationMs)
        cuts = []
    }

    /** Whether the sound changes at all (otherwise only the tags are written). */
    var changesAudio: Bool { kept != [0..<durationMs] }

    /** The pieces that stay, in order, without overlaps. */
    var kept: [Range<Int64>] {
        let lower = max(0, min(start, durationMs))
        let upper = max(lower, min(end, durationMs))
        var pieces: [Range<Int64>] = []
        var cursor = lower
        for cut in mergedCuts where cut.upperBound > cursor && cut.lowerBound < upper {
            if cut.lowerBound > cursor { pieces.append(cursor..<cut.lowerBound) }
            cursor = max(cursor, cut.upperBound)
        }
        if cursor < upper { pieces.append(cursor..<upper) }
        return pieces.filter { !$0.isEmpty }
    }

    /** The cut sections, sorted and joined where they touch. */
    var mergedCuts: [Range<Int64>] {
        let sorted = cuts.map { min($0.from, $0.to)..<max($0.from, $0.to) }.filter { !$0.isEmpty }.sorted { $0.lowerBound < $1.lowerBound }
        var merged: [Range<Int64>] = []
        for range in sorted {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    /** How long the edited song is. */
    var resultMs: Int64 { kept.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) } }

    var isValid: Bool { resultMs >= Self.minimumResultMs }

    /** Whether the moment [ms] of the original is left out. */
    func isRemoved(_ ms: Int64) -> Bool { !kept.contains { $0.contains(ms) } }

    /** Where playback of the edit goes from [ms]: [ms] itself if it is kept, else the start of the next kept piece (nil at the end). */
    func playable(from ms: Int64) -> Int64? {
        for piece in kept {
            if piece.contains(ms) { return ms }
            if piece.lowerBound > ms { return piece.lowerBound }
        }
        return nil
    }

    /** Where [ms] of the original lands in the edited song. */
    func resultPosition(of ms: Int64) -> Int64 {
        var position: Int64 = 0
        for piece in kept {
            if ms >= piece.upperBound {
                position += piece.upperBound - piece.lowerBound
            } else {
                if ms > piece.lowerBound { position += ms - piece.lowerBound }
                break
            }
        }
        return position
    }

    // ------------------------------------------------------------ changes --

    mutating func setStart(_ ms: Int64) {
        start = min(max(0, ms), end - Self.minimumResultMs)
        start = max(0, start)
    }

    mutating func setEnd(_ ms: Int64) {
        end = max(min(durationMs, ms), start + Self.minimumResultMs)
        end = min(durationMs, end)
    }

    /** A new cut around [center], about [length] long, kept inside the song. Returns its id. */
    @discardableResult
    mutating func addCut(around center: Int64, length: Int64) -> UUID {
        let half = max(Self.minimumCutMs, length) / 2
        var from = max(start, center - half)
        var to = min(end, from + 2 * half)
        from = max(start, to - 2 * half)
        if to - from < Self.minimumCutMs { to = min(durationMs, from + Self.minimumCutMs) }
        let cut = Cut(from: from, to: to)
        cuts.append(cut)
        return cut.id
    }

    mutating func moveCut(_ id: UUID, from: Int64? = nil, to: Int64? = nil) {
        guard let index = cuts.firstIndex(where: { $0.id == id }) else { return }
        var cut = cuts[index]
        if let from { cut.from = min(max(0, from), cut.to - Self.minimumCutMs) }
        if let to { cut.to = max(min(durationMs, to), cut.from + Self.minimumCutMs) }
        cuts[index] = cut
    }

    mutating func removeCut(_ id: UUID) {
        cuts.removeAll { $0.id == id }
    }

    mutating func reset() {
        start = 0
        end = durationMs
        cuts = []
    }
}
