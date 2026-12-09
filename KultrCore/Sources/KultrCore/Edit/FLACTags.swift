import Foundation

/**
 * A FLAC file's metadata blocks, changed in place: Vorbis comments and
 * pictures are rewritten, every other block is kept as it was.
 */
struct FLACMetadata {
    struct Block {
        var type: UInt8
        var data: [UInt8]
    }

    /** Anything before "fLaC" (an ID3 tag some programs put there), kept as is. */
    var prefix: [UInt8]
    var blocks: [Block]
    /** Where the audio frames start in the file this came from. */
    var audioOffset: Int

    static let streamInfo: UInt8 = 0
    static let padding: UInt8 = 1
    static let seekTable: UInt8 = 3
    static let vorbisComment: UInt8 = 4
    static let cueSheet: UInt8 = 5
    static let picture: UInt8 = 6

    static func parse(_ b: [UInt8]) -> FLACMetadata? {
        var offset = 0
        while let (_, length) = ID3Tag.parse(b, at: offset) { offset += length }
        guard Bytes.matches(b, offset, "fLaC") else { return nil }
        let prefix = Array(b[0..<offset])
        offset += 4
        var blocks: [Block] = []
        while offset + 4 <= b.count {
            let last = b[offset] & 0x80 != 0
            let type = b[offset] & 0x7F
            let length = Bytes.be(b, offset + 1, 3)
            guard offset + 4 + length <= b.count else { return nil }
            if type != padding {
                blocks.append(Block(type: type, data: Array(b[(offset + 4)..<(offset + 4 + length)])))
            }
            offset += 4 + length
            if last { break }
        }
        guard blocks.first?.type == streamInfo else { return nil }
        return FLACMetadata(prefix: prefix, blocks: blocks, audioOffset: offset)
    }

    // ----------------------------------------------------------- comments --

    struct Comments {
        var vendor: [UInt8]
        var entries: [String]
    }

    var comments: Comments {
        guard let block = blocks.first(where: { $0.type == Self.vorbisComment }) else {
            return Comments(vendor: Array("Kultr".utf8), entries: [])
        }
        return Self.parseComments(block.data)
    }

    static func parseComments(_ b: [UInt8]) -> Comments {
        let vendorLength = Bytes.le(b, 0, 4)
        guard 4 + vendorLength + 4 <= b.count else { return Comments(vendor: Array("Kultr".utf8), entries: []) }
        let vendor = Array(b[4..<(4 + vendorLength)])
        var i = 4 + vendorLength
        let count = Bytes.le(b, i, 4)
        i += 4
        var entries: [String] = []
        for _ in 0..<min(count, 10_000) {
            let length = Bytes.le(b, i, 4)
            i += 4
            guard length >= 0, i + length <= b.count else { break }
            entries.append(String(decoding: b[i..<(i + length)], as: UTF8.self))
            i += length
        }
        return Comments(vendor: vendor, entries: entries)
    }

    static func renderComments(_ comments: Comments) -> [UInt8] {
        var out = Bytes.le(comments.vendor.count, 4) + comments.vendor + Bytes.le(comments.entries.count, 4)
        for entry in comments.entries {
            let bytes = Array(entry.utf8)
            out += Bytes.le(bytes.count, 4) + bytes
        }
        return out
    }

    /** Every value of the comment [key] (case does not matter). */
    static func values(_ comments: Comments, _ keys: [String]) -> [String] {
        let wanted = Set(keys.map { $0.uppercased() })
        return comments.entries.compactMap { entry in
            guard let equals = entry.firstIndex(of: "=") else { return nil }
            guard wanted.contains(entry[..<equals].uppercased()) else { return nil }
            return String(entry[entry.index(after: equals)...])
        }
    }

    static let keys: [TagField: [String]] = [
        .title: ["TITLE"],
        .artist: ["ARTIST"],
        .album: ["ALBUM"],
        .albumArtist: ["ALBUMARTIST", "ALBUM ARTIST", "ALBUM_ARTIST"],
        .track: ["TRACKNUMBER"],
        .disc: ["DISCNUMBER"],
        .year: ["DATE", "YEAR"],
        .genre: ["GENRE"],
        .lyrics: ["LYRICS", "UNSYNCEDLYRICS"],
    ]

    func values() -> TagValues {
        var values = TagValues()
        let comments = self.comments
        for field in TagField.allCases {
            let found = Self.values(comments, Self.keys[field] ?? []).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            guard !found.isEmpty else { continue }
            switch field {
            case .track, .disc: values.offer(field, leadingNumberText(found[0]))
            case .artist, .genre, .albumArtist: values.offer(field, found.joined(separator: "; "))
            default: values.offer(field, found[0])
            }
        }
        let pictures = blocks.filter { $0.type == Self.picture }.compactMap { Self.parsePicture($0.data) }
        values.cover = (pictures.first { $0.type == 3 } ?? pictures.first).map { CoverArt(data: $0.data, mimeType: $0.mime) }
        return values
    }

    static func parsePicture(_ b: [UInt8]) -> (type: Int, mime: String?, data: Data)? {
        let type = Bytes.be(b, 0, 4)
        var i = 4
        let mimeLength = Bytes.be(b, i, 4)
        i += 4
        guard i + mimeLength <= b.count else { return nil }
        let mime = String(bytes: b[i..<(i + mimeLength)], encoding: .isoLatin1)
        i += mimeLength
        let descriptionLength = Bytes.be(b, i, 4)
        i += 4 + descriptionLength + 16
        let length = Bytes.be(b, i, 4)
        i += 4
        guard length > 0, i + length <= b.count else { return nil }
        let normalized = mime.map { $0.lowercased().contains("png") ? "image/png" : "image/jpeg" }
        return (type, normalized, Data(b[i..<(i + length)]))
    }

    static func renderPicture(_ art: CoverArt) -> [UInt8] {
        let mime = Array(art.mimeType.utf8)
        let size = art.size
        var out = Bytes.be(3, 4) + Bytes.be(mime.count, 4) + mime + Bytes.be(0, 4)
        out += Bytes.be(size.width, 4) + Bytes.be(size.height, 4) + Bytes.be(24, 4) + Bytes.be(0, 4)
        out += Bytes.be(art.data.count, 4) + Array(art.data)
        return out
    }

    mutating func apply(_ changes: TagChanges) {
        if !changes.fields.isEmpty {
            var comments = self.comments
            for (field, value) in changes.fields {
                let keys = Self.keys[field] ?? []
                let old = Self.values(comments, keys).first
                let upper = Set(keys.map { $0.uppercased() })
                comments.entries.removeAll { entry in
                    guard let equals = entry.firstIndex(of: "=") else { return false }
                    return upper.contains(entry[..<equals].uppercased())
                }
                guard !value.isEmpty, let key = keys.first else { continue }
                if field == .track || field == .disc {
                    // FLAC keeps totals in their own comment; only the number is written here.
                    let typed = TagChanges.number(value, keepingTotalOf: old)
                    let (number, total) = TagChanges.numberAndTotal(typed)
                    comments.entries.append("\(key)=\(number.map { String($0) } ?? typed)")
                    if let total {
                        let totalKey = field == .track ? "TRACKTOTAL" : "DISCTOTAL"
                        comments.entries.removeAll { $0.uppercased().hasPrefix("\(totalKey)=") }
                        comments.entries.append("\(totalKey)=\(total)")
                    }
                } else {
                    comments.entries.append("\(key)=\(value)")
                }
            }
            let data = Self.renderComments(comments)
            if let index = blocks.firstIndex(where: { $0.type == Self.vorbisComment }) {
                blocks[index].data = data
            } else {
                blocks.insert(Block(type: Self.vorbisComment, data: data), at: 1)
            }
        }
        switch changes.cover {
        case .keep: break
        case .remove: blocks.removeAll { $0.type == Self.picture }
        case .set(let art):
            blocks.removeAll { $0.type == Self.picture }
            blocks.append(Block(type: Self.picture, data: Self.renderPicture(art)))
        }
    }

    /**
     * The metadata of a re-encoded copy: its own stream info and seek table,
     * with everything else from the original (cue sheets go: they would
     * point at the wrong places).
     */
    func adopting(metadataOf original: FLACMetadata) -> FLACMetadata {
        var copy = self
        let own = blocks.filter { $0.type == Self.streamInfo || $0.type == Self.seekTable }
        let kept = original.blocks.filter { ![Self.streamInfo, Self.seekTable, Self.cueSheet, Self.padding].contains($0.type) }
        copy.blocks = own + kept
        copy.prefix = original.prefix
        return copy
    }

    /** The whole file: metadata, then [audio] (the frames, from the file this was read from or another). */
    func render(audio: ArraySlice<UInt8>, padding: Int = 4096) -> [UInt8] {
        var out = prefix + Array("fLaC".utf8)
        let all = blocks + [Block(type: Self.padding, data: [UInt8](repeating: 0, count: padding))]
        for (index, block) in all.enumerated() {
            let last = index == all.count - 1
            out.append((last ? 0x80 : 0) | block.type)
            out += Bytes.be(min(block.data.count, 0xFFFFFF), 3)
            out += block.data
        }
        out += audio
        return out
    }
}
