import Foundation

/**
 * WAV and AIFF files: cut sample-exactly by copying the kept samples (no
 * re-encoding at all), and tagged through their ID3 chunk and, in WAV, the
 * INFO list.
 */
enum PCMAudio {
    struct Chunk {
        var id: String
        var content: [UInt8]
    }

    struct Layout {
        var aiff: Bool
        var formType: String
        var chunks: [Chunk]
        var sampleRate: Double
        var blockAlign: Int
    }

    static func layout(_ b: [UInt8]) -> Layout? {
        let aiff: Bool
        if Bytes.matches(b, 0, "RIFF"), Bytes.matches(b, 8, "WAVE") {
            aiff = false
        } else if Bytes.matches(b, 0, "FORM"), Bytes.matches(b, 8, "AIFF") || Bytes.matches(b, 8, "AIFC") {
            aiff = true
        } else {
            return nil
        }
        var chunks: [Chunk] = []
        var offset = 12
        while offset + 8 <= b.count {
            let id = Bytes.fourCC(b, offset)
            var size = aiff ? Bytes.be(b, offset + 4, 4) : Bytes.le(b, offset + 4, 4)
            // A data chunk written while recording can claim more than the file holds.
            size = min(size, b.count - offset - 8)
            chunks.append(Chunk(id: id, content: Array(b[(offset + 8)..<(offset + 8 + size)])))
            offset += 8 + size + (size & 1)
        }
        var rate = 0.0
        var align = 0
        if aiff {
            guard let comm = chunks.first(where: { $0.id == "COMM" })?.content, comm.count >= 18 else { return nil }
            let channels = Bytes.be(comm, 0, 2)
            let bits = Bytes.be(comm, 6, 2)
            rate = extended(comm, 8)
            align = channels * ((bits + 7) / 8)
            if Bytes.matches(b, 8, "AIFC"), comm.count >= 22 {
                let compression = Bytes.fourCC(comm, 18)
                guard ["NONE", "sowt", "twos", "fl32", "FL32", "fl64", "FL64", "raw "].contains(compression) else { return nil }
            }
        } else {
            guard let fmt = chunks.first(where: { $0.id == "fmt " })?.content, fmt.count >= 16 else { return nil }
            var format = Bytes.le(fmt, 0, 2)
            if format == 0xFFFE, fmt.count >= 26 { format = Bytes.le(fmt, 24, 2) }
            guard format == 1 || format == 3 else { return nil }
            rate = Double(Bytes.le(fmt, 4, 4))
            align = Bytes.le(fmt, 12, 2)
        }
        guard rate > 0, rate < 10_000_000, align > 0 else { return nil }
        return Layout(aiff: aiff, formType: Bytes.fourCC(b, 8), chunks: chunks, sampleRate: rate, blockAlign: align)
    }

    /** An 80-bit extended float, which is how AIFF writes its sample rate. */
    static func extended(_ b: [UInt8], _ i: Int) -> Double {
        guard i + 10 <= b.count else { return 0 }
        let exponent = ((Int(b[i]) & 0x7F) << 8) | Int(b[i + 1])
        var mantissa: UInt64 = 0
        for k in 0..<8 { mantissa = (mantissa << 8) | UInt64(b[i + 2 + k]) }
        if exponent == 0 && mantissa == 0 { return 0 }
        let sign = b[i] & 0x80 != 0 ? -1.0 : 1.0
        return sign * Double(mantissa) * pow(2.0, Double(exponent - 16383 - 63))
    }

    static func render(_ layout: Layout) -> [UInt8] {
        var body = Bytes.fourCC(layout.formType)
        for chunk in layout.chunks {
            body += Bytes.fourCC(chunk.id)
            body += layout.aiff ? Bytes.be(chunk.content.count, 4) : Bytes.le(chunk.content.count, 4)
            body += chunk.content
            if chunk.content.count & 1 == 1 { body.append(0) }
        }
        let size = layout.aiff ? Bytes.be(body.count, 4) : Bytes.le(body.count, 4)
        return Bytes.fourCC(layout.aiff ? "FORM" : "RIFF") + size + body
    }

    // --------------------------------------------------------------- cut --

    static func cut(_ b: [UInt8], kept: [Range<Int64>]) throws -> [UInt8] {
        guard var layout = layout(b) else { throw EditError.damaged }
        let dataId = layout.aiff ? "SSND" : "data"
        guard let dataIndex = layout.chunks.firstIndex(where: { $0.id == dataId }) else { throw EditError.damaged }
        let content = layout.chunks[dataIndex].content
        let header = layout.aiff ? 8 + Bytes.be(content, 0, 4) : 0
        guard header <= content.count else { throw EditError.damaged }
        let frames = (content.count - header) / layout.blockAlign
        var samples: [UInt8] = []
        var keptFrames = 0
        for piece in kept {
            let from = min(frames, Int((Double(piece.lowerBound) * layout.sampleRate / 1000).rounded()))
            let to = min(frames, Int((Double(piece.upperBound) * layout.sampleRate / 1000).rounded()))
            guard to > from else { continue }
            samples += content[(header + from * layout.blockAlign)..<(header + to * layout.blockAlign)]
            keptFrames += to - from
        }
        guard keptFrames > 0 else { throw EditError("Nothing would be left of the song.") }
        layout.chunks[dataIndex].content = layout.aiff ? Bytes.be(0, 4) + Bytes.be(0, 4) + samples : samples
        if layout.aiff, let comm = layout.chunks.firstIndex(where: { $0.id == "COMM" }) {
            let count = Bytes.be(keptFrames, 4)
            for k in 0..<4 { layout.chunks[comm].content[2 + k] = count[k] }
        }
        // Markers and loop points would point at the wrong places now.
        layout.chunks.removeAll { ["cue ", "smpl", "MARK", "INST", "inst", "fact"].contains($0.id) }
        return render(layout)
    }

    // -------------------------------------------------------------- tags --

    private static let infoIds: [TagField: String] = [
        .title: "INAM", .artist: "IART", .album: "IPRD", .genre: "IGNR", .year: "ICRD", .track: "ITRK",
    ]

    private static func isID3(_ id: String) -> Bool { id == "id3 " || id == "ID3 " }

    private static func isInfo(_ chunk: Chunk) -> Bool { chunk.id == "LIST" && Bytes.matches(chunk.content, 0, "INFO") }

    static func info(_ content: [UInt8]) -> [(id: String, value: [UInt8])] {
        var entries: [(id: String, value: [UInt8])] = []
        var i = 4
        while i + 8 <= content.count {
            let id = Bytes.fourCC(content, i)
            let size = min(Bytes.le(content, i + 4, 4), content.count - i - 8)
            entries.append((id: id, value: Array(content[(i + 8)..<(i + 8 + size)])))
            i += 8 + size + (size & 1)
        }
        return entries
    }

    static func values(_ b: [UInt8]) -> TagValues {
        guard let layout = layout(b) else { return TagValues() }
        var values = layout.chunks.first(where: { isID3($0.id) }).flatMap { ID3Tag.parse($0.content)?.tag.values() } ?? TagValues()
        if let list = layout.chunks.first(where: isInfo) {
            let entries = info(list.content)
            for (field, id) in infoIds {
                guard let entry = entries.first(where: { $0.id == id }) else { continue }
                let text = String(decoding: entry.value, as: UTF8.self)
                values.offer(field, field == .track ? leadingNumberText(text) : text)
            }
        }
        return values
    }

    static func apply(_ changes: TagChanges, to b: [UInt8]) throws -> [UInt8] {
        guard var layout = layout(b) else { throw EditError.damaged }
        if changes.isEmpty { return b }
        var tag = layout.chunks.first(where: { isID3($0.id) }).flatMap { ID3Tag.parse($0.content)?.tag } ?? ID3Tag(version: 4)
        tag.apply(changes)
        let rendered = tag.render(padding: 0)
        if let index = layout.chunks.firstIndex(where: { isID3($0.id) }) {
            layout.chunks[index].content = rendered
        } else {
            layout.chunks.append(Chunk(id: layout.aiff ? "ID3 " : "id3 ", content: rendered))
        }
        if let index = layout.chunks.firstIndex(where: isInfo) {
            var entries = info(layout.chunks[index].content)
            for (field, value) in changes.fields {
                guard let id = infoIds[field] else { continue }
                let position = entries.firstIndex { $0.id == id }
                entries.removeAll { $0.id == id }
                guard !value.isEmpty else { continue }
                let entry = (id: id, value: Array(value.utf8) + [0])
                if let position, position <= entries.count { entries.insert(entry, at: position) } else { entries.append(entry) }
            }
            var content = Bytes.fourCC("INFO")
            for entry in entries {
                content += Bytes.fourCC(entry.id) + Bytes.le(entry.value.count, 4) + entry.value
                if entry.value.count & 1 == 1 { content.append(0) }
            }
            layout.chunks[index].content = content
        }
        return render(layout)
    }
}
