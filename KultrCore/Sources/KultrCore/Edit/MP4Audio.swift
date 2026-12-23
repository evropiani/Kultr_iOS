import Foundation

/**
 * Cuts the sound of an M4A by copying the packets it keeps into a new file,
 * without decoding or encoding anything. Joins fall on packet edges (1024
 * samples for AAC, about 23 ms); the start of the first kept part is exact,
 * through the edit list, with one packet before it to warm the decoder up.
 * The new file has its movie box first and one sound track.
 */
enum MP4Audio {
    struct Sample: Equatable {
        var offset: Int
        var size: Int
        var time: Int64
        var duration: Int64
    }

    struct Track {
        var trak: MP4Tags.Atom
        var timescale: Int64
        var samples: [Sample]
        /** Where playback starts in the media (the encoder's start-up samples), from the edit list. */
        var mediaStart: Int64
        /** How much plays, in media units, from the edit list; nil without one. */
        var presented: Int64?
        var sampleDescription: Int

        var mediaDuration: Int64 { samples.last.map { $0.time + $0.duration } ?? 0 }
    }

    private typealias Atom = MP4Tags.Atom

    private static func children(_ b: [UInt8], _ parent: Atom) -> [Atom] {
        MP4Tags.atoms(b, from: parent.contentStart, to: parent.end)
    }

    private static func child(_ b: [UInt8], _ parent: Atom, _ type: String) -> Atom? {
        children(b, parent).first { $0.type == type }
    }

    private static func path(_ b: [UInt8], _ from: Atom, _ types: [String]) -> Atom? {
        var current = from
        for type in types {
            guard let next = child(b, current, type) else { return nil }
            current = next
        }
        return current
    }

    /** mvhd and mdhd: the timescale and the duration, by version. */
    private static func timescale(_ b: [UInt8], _ header: Atom) -> Int64 {
        Int64(Bytes.be(b, header.contentStart + (Bytes.be(b, header.contentStart, 1) == 1 ? 20 : 12), 4))
    }

    /** [value] * [by] / [over], for lengths a damaged file may give as anything: too big ones stay big instead of overflowing. */
    static func scaled(_ value: Int64, _ by: Int64, _ over: Int64) -> Int64 {
        guard over > 0 else { return 0 }
        let (product, overflow) = value.multipliedReportingOverflow(by: by)
        if !overflow { return product / over }
        return Int64(max(-1e18, min(1e18, Double(value) * Double(by) / Double(over))))
    }

    private static func isSound(_ b: [UInt8], _ trak: Atom) -> Bool {
        guard let hdlr = path(b, trak, ["mdia", "hdlr"]) else { return false }
        return Bytes.fourCC(b, hdlr.contentStart + 8) == "soun"
    }

    // ------------------------------------------------------------ reading --

    /** The first sound track and every one of its packets. */
    static func soundTrack(_ b: [UInt8]) throws -> (moov: MP4Tags.Atom, track: Track) {
        let top = MP4Tags.atoms(b, from: 0, to: b.count)
        if top.contains(where: { $0.type == "moof" }) { throw EditError("Kultr can't cut a fragmented MP4 file.") }
        guard MP4Tags.isMP4(b), let moov = top.first(where: { $0.type == "moov" }) else { throw EditError.damaged }
        guard let trak = children(b, moov).first(where: { $0.type == "trak" && isSound(b, $0) }) else { throw EditError.unsupported }
        guard let mdhd = path(b, trak, ["mdia", "mdhd"]), let stbl = path(b, trak, ["mdia", "minf", "stbl"]) else { throw EditError.damaged }
        let scale = timescale(b, mdhd)
        guard scale > 0 else { throw EditError.damaged }

        // Sizes.
        guard let stsz = child(b, stbl, "stsz") else { throw EditError("Kultr can't cut this M4A (compact sample sizes).") }
        let uniform = Bytes.be(b, stsz.contentStart + 4, 4)
        let count = Bytes.be(b, stsz.contentStart + 8, 4)
        guard count > 0, uniform != 0 ? count <= b.count / uniform : stsz.contentStart + 12 + count * 4 <= stsz.end else { throw EditError.damaged }
        let sizes = (0..<count).map { uniform != 0 ? uniform : Bytes.be(b, stsz.contentStart + 12 + $0 * 4, 4) }

        // Chunk offsets.
        var chunks: [Int] = []
        if let stco = child(b, stbl, "stco") {
            let n = Bytes.be(b, stco.contentStart + 4, 4)
            guard stco.contentStart + 8 + n * 4 <= stco.end else { throw EditError.damaged }
            chunks = (0..<n).map { Bytes.be(b, stco.contentStart + 8 + $0 * 4, 4) }
        } else if let co64 = child(b, stbl, "co64") {
            let n = Bytes.be(b, co64.contentStart + 4, 4)
            guard co64.contentStart + 8 + n * 8 <= co64.end else { throw EditError.damaged }
            chunks = (0..<n).map { Bytes.be(b, co64.contentStart + 8 + $0 * 8, 8) }
        } else {
            throw EditError.damaged
        }

        // Samples per chunk.
        guard let stsc = child(b, stbl, "stsc") else { throw EditError.damaged }
        let entryCount = Bytes.be(b, stsc.contentStart + 4, 4)
        guard entryCount > 0, stsc.contentStart + 8 + entryCount * 12 <= stsc.end else { throw EditError.damaged }
        let entries = (0..<entryCount).map { k -> (first: Int, perChunk: Int, description: Int) in
            let at = stsc.contentStart + 8 + k * 12
            return (Bytes.be(b, at, 4), Bytes.be(b, at + 4, 4), Bytes.be(b, at + 8, 4))
        }
        var offsets: [Int] = []
        offsets.reserveCapacity(count)
        var entry = 0
        for (index, start) in chunks.enumerated() {
            while entry + 1 < entries.count && entries[entry + 1].first <= index + 1 { entry += 1 }
            var position = start
            for _ in 0..<min(entries[entry].perChunk, count - offsets.count) {
                offsets.append(position)
                position &+= sizes[offsets.count - 1]
            }
        }
        guard offsets.count == count else { throw EditError.damaged }
        for (k, offset) in offsets.enumerated() where offset < 0 || offset > b.count - sizes[k] { throw EditError.damaged }

        // Durations.
        guard let stts = child(b, stbl, "stts") else { throw EditError.damaged }
        let runs = Bytes.be(b, stts.contentStart + 4, 4)
        guard stts.contentStart + 8 + runs * 8 <= stts.end else { throw EditError.damaged }
        var samples: [Sample] = []
        samples.reserveCapacity(count)
        var time: Int64 = 0
        for run in 0..<runs {
            let at = stts.contentStart + 8 + run * 8
            let n = Bytes.be(b, at, 4)
            let delta = Int64(Bytes.be(b, at + 4, 4))
            for _ in 0..<min(n, count - samples.count) {
                let k = samples.count
                samples.append(Sample(offset: offsets[k], size: sizes[k], time: time, duration: delta))
                time += delta
            }
        }
        guard samples.count == count else { throw EditError.damaged }

        // The edit list: the first edit that plays something.
        var mediaStart: Int64 = 0
        var presented: Int64?
        if let elst = path(b, trak, ["edts", "elst"]) {
            let wide = Bytes.be(b, elst.contentStart, 1) == 1
            let width = wide ? 8 : 4
            let n = Bytes.be(b, elst.contentStart + 4, 4)
            var at = elst.contentStart + 8
            let movieScale = child(b, moov, "mvhd").map { timescale(b, $0) } ?? scale
            for _ in 0..<n where at + width * 2 + 4 <= elst.end {
                let segment = Int64(Bytes.be(b, at, width))
                var start = Int64(Bytes.be(b, at + width, width))
                if !wide && start == 0xFFFF_FFFF { start = -1 }
                at += width * 2 + 4
                if start >= 0 {
                    mediaStart = min(start, time)
                    if segment > 0 && movieScale > 0 { presented = min(scaled(segment, scale, movieScale), time) }
                    break
                }
            }
        }
        return (moov, Track(trak: trak, timescale: scale, samples: samples, mediaStart: mediaStart, presented: presented, sampleDescription: max(1, entries[0].description)))
    }

    // ------------------------------------------------------------ cutting --

    /** Which packets to keep for [kept] (in milliseconds of what plays), and where playback starts and stops. */
    static func plan(_ track: Track, kept: [Range<Int64>]) throws -> (indices: [Int], mediaStart: Int64, presented: Int64) {
        let samples = track.samples
        let scale = track.timescale
        let total = track.mediaDuration
        let playedEnd = min(total, track.mediaStart + (track.presented ?? (total - track.mediaStart)))
        let ranges = kept
            .compactMap { piece -> Range<Int64>? in
                let from = track.mediaStart + scaled(piece.lowerBound, scale, 1000)
                let to = min(playedEnd, track.mediaStart + scaled(piece.upperBound, scale, 1000))
                return from < to ? from..<to : nil
            }
        guard let first = ranges.first, let last = ranges.last else { throw EditError("Nothing would be left of the song.") }

        func containing(_ time: Int64) -> Int {
            var low = 0, high = samples.count - 1
            while low < high {
                let mid = (low + high + 1) / 2
                if samples[mid].time <= time { low = mid } else { high = mid - 1 }
            }
            return low
        }

        var keep = [Bool](repeating: false, count: samples.count)
        // The first part: exact, with one packet before it for the decoder.
        let firstIndex: Int
        var mediaStart: Int64
        if first.lowerBound <= track.mediaStart {
            firstIndex = 0
            mediaStart = track.mediaStart
        } else {
            let at = containing(first.lowerBound)
            firstIndex = max(0, at - 1)
            mediaStart = first.lowerBound - samples[firstIndex].time
        }
        for (n, range) in ranges.enumerated() {
            let reachesEnd = n == ranges.count - 1 && range.upperBound >= playedEnd
            for k in samples.indices {
                let mid = samples[k].time + samples[k].duration / 2
                let inside = n == 0 ? (k >= firstIndex && mid < range.upperBound) : range.contains(mid)
                if inside || (reachesEnd && mid >= range.lowerBound) { keep[k] = true }
            }
        }
        let indices = keep.indices.filter { keep[$0] }
        guard !indices.isEmpty else { throw EditError("Nothing would be left of the song.") }
        let keptDuration = indices.reduce(Int64(0)) { $0 + samples[$1].duration }
        let trailing = last.upperBound >= playedEnd ? total - playedEnd : 0
        mediaStart = max(0, min(mediaStart, keptDuration - 1))
        let presented = max(1, keptDuration - mediaStart - trailing)
        return (indices, mediaStart, presented)
    }

    static func cut(_ b: [UInt8], kept: [Range<Int64>]) throws -> [UInt8] {
        let (moov, track) = try soundTrack(b)
        let (indices, mediaStart, presented) = try plan(track, kept: kept)
        let samples = indices.map { track.samples[$0] }
        let movieScale = child(b, moov, "mvhd").map { timescale(b, $0) } ?? track.timescale
        let moviePresented = scaled(presented, movieScale, track.timescale)
        let mediaDuration = samples.reduce(Int64(0)) { $0 + $1.duration }
        let dataSize = samples.reduce(0) { $0 + $1.size }
        guard let ftyp = MP4Tags.atoms(b, from: 0, to: b.count).first(where: { $0.type == "ftyp" }) else { throw EditError.damaged }

        // Chunks of up to 32 packets; offsets relative to the start of the new mdat's data.
        let perChunk = 32
        var chunkStarts: [Int] = []
        var position = 0
        for (k, sample) in samples.enumerated() {
            if k % perChunk == 0 { chunkStarts.append(position) }
            position += sample.size
        }
        let wide = b.count > Int(UInt32.max) - 1024

        func stbl(base: Int) -> [UInt8] {
            guard let original = path(b, track.trak, ["mdia", "minf", "stbl"]), let stsd = child(b, original, "stsd") else { return [] }
            var runs: [(Int, Int64)] = []
            for sample in samples {
                if let lastRun = runs.last, lastRun.1 == sample.duration { runs[runs.count - 1].0 += 1 } else { runs.append((1, sample.duration)) }
            }
            let stts = MP4Tags.atom("stts", Bytes.be(0, 4) + Bytes.be(runs.count, 4) + runs.flatMap { Bytes.be($0.0, 4) + Bytes.be(Int($0.1), 4) })
            var stscEntries: [UInt8] = Bytes.be(1, 4) + Bytes.be(min(perChunk, samples.count), 4) + Bytes.be(track.sampleDescription, 4)
            var stscCount = 1
            let remainder = samples.count % perChunk
            if remainder != 0 && samples.count > perChunk {
                stscEntries += Bytes.be(chunkStarts.count, 4) + Bytes.be(remainder, 4) + Bytes.be(track.sampleDescription, 4)
                stscCount = 2
            }
            let stsc = MP4Tags.atom("stsc", Bytes.be(0, 4) + Bytes.be(stscCount, 4) + stscEntries)
            let sizes = samples.map { $0.size }
            let same = sizes.allSatisfy { $0 == sizes[0] }
            let stsz = MP4Tags.atom("stsz", Bytes.be(0, 4) + Bytes.be(same ? sizes[0] : 0, 4) + Bytes.be(sizes.count, 4) + (same ? [] : sizes.flatMap { Bytes.be($0, 4) }))
            let offsets = wide
                ? MP4Tags.atom("co64", Bytes.be(0, 4) + Bytes.be(chunkStarts.count, 4) + chunkStarts.flatMap { Bytes.be(base + $0, 8) })
                : MP4Tags.atom("stco", Bytes.be(0, 4) + Bytes.be(chunkStarts.count, 4) + chunkStarts.flatMap { Bytes.be(base + $0, 4) })
            return MP4Tags.atom("stbl", Array(b[stsd.start..<stsd.end]) + stts + stsc + stsz + offsets)
        }

        func newMoov(base: Int) -> [UInt8] {
            let trak = track.trak
            var trakChildren: [UInt8] = []
            var placedEdit = false
            let edit = MP4Tags.atom("edts", MP4Tags.atom("elst",
                Bytes.be(0x0100_0000, 4) + Bytes.be(1, 4) + Bytes.be(Int(moviePresented), 8) + Bytes.be(Int(mediaStart), 8) + Bytes.be(0x0001_0000, 4)))
            for item in children(b, trak) {
                switch item.type {
                case "tkhd":
                    trakChildren += withDuration(b, item, moviePresented, v0: 20, v1: 28)
                    trakChildren += edit
                    placedEdit = true
                case "edts", "tref":
                    continue
                case "mdia":
                    var mdia: [UInt8] = []
                    for part in children(b, item) {
                        switch part.type {
                        case "mdhd": mdia += withDuration(b, part, mediaDuration, v0: 16, v1: 24)
                        case "minf":
                            var minf: [UInt8] = []
                            for piece in children(b, part) {
                                minf += piece.type == "stbl" ? stbl(base: base) : Array(b[piece.start..<piece.end])
                            }
                            mdia += MP4Tags.atom("minf", minf)
                        default: mdia += Array(b[part.start..<part.end])
                        }
                    }
                    trakChildren += MP4Tags.atom("mdia", mdia)
                default:
                    trakChildren += Array(b[item.start..<item.end])
                }
            }
            if !placedEdit { trakChildren = edit + trakChildren }
            var moovChildren: [UInt8] = []
            for item in children(b, moov) {
                switch item.type {
                case "mvhd": moovChildren += withDuration(b, item, moviePresented, v0: 16, v1: 24)
                case "trak": if item.start == trak.start { moovChildren += MP4Tags.atom("trak", trakChildren) }
                default: moovChildren += Array(b[item.start..<item.end])
                }
            }
            return MP4Tags.atom("moov", moovChildren)
        }

        let head = Array(b[ftyp.start..<ftyp.end])
        let mdatHeader = dataSize + 8 > Int(UInt32.max) ? 16 : 8
        let sized = newMoov(base: 0).count
        let moovBytes = newMoov(base: head.count + sized + mdatHeader)
        var result = head + moovBytes
        result.reserveCapacity(result.count + mdatHeader + dataSize)
        if mdatHeader == 16 {
            result += Bytes.be(1, 4) + Bytes.fourCC("mdat") + Bytes.be(dataSize + 16, 8)
        } else {
            result += Bytes.be(dataSize + 8, 4) + Bytes.fourCC("mdat")
        }
        for sample in samples { result += b[sample.offset..<(sample.offset + sample.size)] }
        return result
    }

    /** A copy of a version-0 or version-1 header atom with a new duration. */
    private static func withDuration(_ b: [UInt8], _ atom: Atom, _ duration: Int64, v0: Int, v1: Int) -> [UInt8] {
        var bytes = Array(b[atom.start..<atom.end])
        let wide = Bytes.be(b, atom.contentStart, 1) == 1
        let at = atom.headerSize + (wide ? v1 : v0)
        let width = wide ? 8 : 4
        guard at + width <= bytes.count else { return bytes }
        let value = wide ? Int(duration) : Int(min(duration, Int64(UInt32.max)))
        bytes.replaceSubrange(at..<(at + width), with: Bytes.be(value, width))
        return bytes
    }
}
