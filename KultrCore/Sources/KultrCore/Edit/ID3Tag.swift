import Foundation

/**
 * An ID3v2 tag that can be read, changed and written again. Frames Kultr
 * doesn't edit are kept byte for byte. Writes version 2.3 when the file had
 * 2.3, otherwise 2.4.
 */
struct ID3Tag: Equatable {
    struct Frame: Equatable {
        var id: String
        /** The two flag bytes (2.3 and 2.4); zero for frames Kultr writes. */
        var flags: [UInt8] = [0, 0]
        var data: [UInt8]
    }

    var version: UInt8
    var frames: [Frame]

    init(version: UInt8 = 4, frames: [Frame] = []) {
        self.version = version
        self.frames = frames
    }

    // ----------------------------------------------------------- reading --

    /** The tag at [offset] and its whole length on disk, or nil when there is none. */
    static func parse(_ b: [UInt8], at offset: Int = 0) -> (tag: ID3Tag, length: Int)? {
        guard offset >= 0, offset + 10 <= b.count, Bytes.matches(b, offset, "ID3") else { return nil }
        let major = b[offset + 3]
        let flags = b[offset + 5]
        guard (2...4).contains(major), b[offset + 3] != 0xFF else { return nil }
        let size = Bytes.syncsafe(b, offset + 6)
        let footer = major == 4 && flags & 0x10 != 0 ? 10 : 0
        let total = 10 + size + footer
        guard offset + 10 + size <= b.count else { return nil }
        var body = Array(b[(offset + 10)..<(offset + 10 + size)])
        if flags & 0x80 != 0 && major < 4 { body = unsynchronise(body) }
        var i = 0
        if flags & 0x40 != 0 {
            if major == 3 {
                i = 4 + Bytes.be(body, 0, 4)
            } else if major == 4 {
                i = Bytes.syncsafe(body, 0)
            }
        }
        var frames: [Frame] = []
        let wholeTagUnsynced = major == 4 && flags & 0x80 != 0
        while i < body.count {
            if major == 2 {
                guard i + 6 <= body.count, isFrameId(body, i, 3) else { break }
                let id = String(decoding: body[i..<i + 3], as: UTF8.self)
                let length = Bytes.be(body, i + 3, 3)
                guard length > 0, i + 6 + length <= body.count else { break }
                if let converted = convert22(id: id, data: Array(body[(i + 6)..<(i + 6 + length)])) {
                    frames.append(converted)
                }
                i += 6 + length
            } else {
                guard i + 10 <= body.count, isFrameId(body, i, 4) else { break }
                let id = String(decoding: body[i..<i + 4], as: UTF8.self)
                let length = major == 4 ? Bytes.syncsafe(body, i + 4) : Bytes.be(body, i + 4, 4)
                guard length >= 0, i + 10 + length <= body.count else { break }
                var frameFlags = [body[i + 8], body[i + 9]]
                var data = Array(body[(i + 10)..<(i + 10 + length)])
                if major == 4 {
                    // Undo per-frame unsynchronisation and drop the length indicator that goes with it.
                    let unsynced = frameFlags[1] & 0x02 != 0 || wholeTagUnsynced
                    let packed = frameFlags[1] & 0x0C != 0
                    if unsynced && !packed {
                        if frameFlags[1] & 0x01 != 0, data.count >= 4 { data.removeFirst(4) }
                        data = unsynchronise(data)
                        frameFlags[1] &= ~UInt8(0x03)
                    }
                }
                frames.append(Frame(id: id, flags: frameFlags, data: data))
                i += 10 + length
            }
        }
        return (ID3Tag(version: major == 3 ? 3 : 4, frames: frames), total)
    }

    private static func isFrameId(_ b: [UInt8], _ i: Int, _ count: Int) -> Bool {
        guard i + count <= b.count else { return false }
        return b[i..<i + count].allSatisfy { ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x30 && $0 <= 0x39) }
    }

    static func unsynchronise(_ data: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(data.count)
        var i = 0
        while i < data.count {
            out.append(data[i])
            if data[i] == 0xFF, i + 1 < data.count, data[i + 1] == 0x00 { i += 1 }
            i += 1
        }
        return out
    }

    /** The 2.2 frames worth keeping, renamed to their 2.3/2.4 names. */
    private static func convert22(id: String, data: [UInt8]) -> Frame? {
        let names = [
            "TT2": "TIT2", "TP1": "TPE1", "TP2": "TPE2", "TAL": "TALB", "TRK": "TRCK", "TPA": "TPOS",
            "TYE": "TYER", "TCO": "TCON", "TCM": "TCOM", "TBP": "TBPM", "TEN": "TENC", "TT1": "TIT1",
            "TT3": "TIT3", "TP3": "TPE3", "TP4": "TPE4", "TPB": "TPUB", "TCR": "TCOP", "ULT": "USLT", "COM": "COMM",
        ]
        if id == "PIC", data.count >= 5 {
            // 2.2 pictures name the format in three letters where 2.3 has a MIME type.
            let format = String(decoding: data[1..<4], as: UTF8.self).uppercased()
            let mime = format == "PNG" ? "image/png" : "image/jpeg"
            return Frame(id: "APIC", data: [data[0]] + Array(mime.utf8) + [0] + Array(data[4...]))
        }
        guard let name = names[id] else { return nil }
        return Frame(id: name, data: data)
    }

    func frames(_ id: String) -> [Frame] { frames.filter { $0.id == id } }

    /** The text of a text frame, its values joined with "; ". */
    static func text(_ frame: Frame) -> String? {
        guard let encoding = frame.data.first else { return nil }
        let strings = decodeList(Array(frame.data.dropFirst()), encoding: encoding)
        let joined = strings.filter { !$0.isEmpty }.joined(separator: "; ")
        return joined.isEmpty ? nil : joined
    }

    /** Text in one of ID3's four encodings, split at its terminators. */
    static func decodeList(_ bytes: [UInt8], encoding: UInt8) -> [String] {
        if encoding == 1 || encoding == 2 {
            var parts: [[UInt8]] = []
            var current: [UInt8] = []
            var i = 0
            while i + 1 < bytes.count {
                if bytes[i] == 0 && bytes[i + 1] == 0 {
                    parts.append(current)
                    current = []
                } else {
                    current += [bytes[i], bytes[i + 1]]
                }
                i += 2
            }
            if !current.isEmpty { parts.append(current) }
            return parts.map { decode($0, encoding: encoding) }
        }
        return bytes.split(separator: 0, omittingEmptySubsequences: false).map { decode(Array($0), encoding: encoding) }
    }

    static func decode(_ bytes: [UInt8], encoding: UInt8) -> String {
        switch encoding {
        case 1:
            if bytes.starts(with: [0xFF, 0xFE]) { return String(bytes: bytes.dropFirst(2), encoding: .utf16LittleEndian) ?? "" }
            if bytes.starts(with: [0xFE, 0xFF]) { return String(bytes: bytes.dropFirst(2), encoding: .utf16BigEndian) ?? "" }
            return String(bytes: bytes, encoding: .utf16LittleEndian) ?? ""
        case 2: return String(bytes: bytes, encoding: .utf16BigEndian) ?? ""
        case 3: return String(decoding: bytes, as: UTF8.self)
        default: return String(bytes: bytes, encoding: .isoLatin1) ?? ""
        }
    }

    /** Where the text after an encoded, terminated string starts. */
    static func afterTerminatedString(_ bytes: [UInt8], from start: Int, encoding: UInt8) -> Int {
        var i = start
        if encoding == 1 || encoding == 2 {
            while i + 1 < bytes.count {
                if bytes[i] == 0 && bytes[i + 1] == 0 { return i + 2 }
                i += 2
            }
            return bytes.count
        }
        while i < bytes.count {
            if bytes[i] == 0 { return i + 1 }
            i += 1
        }
        return bytes.count
    }

    /** The values the editor shows. */
    func values() -> TagValues {
        var values = TagValues()
        func first(_ id: String) -> String? { frames(id).lazy.compactMap { ID3Tag.text($0) }.first }
        values.offer(.title, first("TIT2"))
        values.offer(.artist, first("TPE1"))
        values.offer(.album, first("TALB"))
        values.offer(.albumArtist, first("TPE2"))
        values.offer(.track, leadingNumberText(first("TRCK")))
        values.offer(.disc, leadingNumberText(first("TPOS")))
        values.offer(.year, first("TDRC") ?? first("TYER") ?? first("TORY") ?? first("TDOR"))
        values.offer(.genre, first("TCON").flatMap { AudioTagReader.genre($0) })
        if let lyrics = frames("USLT").first, lyrics.data.count > 4 {
            let encoding = lyrics.data[0]
            let textStart = ID3Tag.afterTerminatedString(lyrics.data, from: 4, encoding: encoding)
            if textStart < lyrics.data.count {
                values.offer(.lyrics, ID3Tag.decode(Array(lyrics.data[textStart...]), encoding: encoding))
            }
        }
        let pictures = frames("APIC").compactMap { ID3Tag.picture($0) }
        values.cover = (pictures.first { $0.type == 3 } ?? pictures.first).map { CoverArt(data: $0.data, mimeType: $0.mime) }
        return values
    }

    /** The raw value of a text frame, for keeping a total ("3/12") when only the number changes. */
    func rawText(_ id: String) -> String? { frames(id).lazy.compactMap { ID3Tag.text($0) }.first }

    static func picture(_ frame: Frame) -> (type: UInt8, mime: String?, data: Data)? {
        let b = frame.data
        guard b.count > 4 else { return nil }
        let encoding = b[0]
        let mimeEnd = afterTerminatedString(b, from: 1, encoding: 0)
        let mime = String(bytes: b[1..<max(1, mimeEnd - 1)], encoding: .isoLatin1)
        guard mimeEnd < b.count else { return nil }
        let type = b[mimeEnd]
        let dataStart = afterTerminatedString(b, from: mimeEnd + 1, encoding: encoding)
        guard dataStart < b.count else { return nil }
        let normalized = mime.map { $0.lowercased() }.map { $0.contains("png") ? "image/png" : "image/jpeg" }
        return (type, normalized, Data(b[dataStart...]))
    }

    // ----------------------------------------------------------- writing --

    mutating func apply(_ changes: TagChanges) {
        for (field, value) in changes.fields {
            switch field {
            case .title: setText("TIT2", value)
            case .artist: setText("TPE1", value)
            case .album: setText("TALB", value)
            case .albumArtist: setText("TPE2", value)
            case .track: setText("TRCK", TagChanges.number(value, keepingTotalOf: rawText("TRCK")))
            case .disc: setText("TPOS", TagChanges.number(value, keepingTotalOf: rawText("TPOS")))
            case .genre: setText("TCON", value)
            case .year:
                remove(["TDRC", "TYER", "TDAT", "TIME", "TRDA"])
                if !value.isEmpty {
                    if version == 3 {
                        setText("TYER", String(value.prefix(4)))
                    } else {
                        setText("TDRC", value)
                    }
                }
            case .lyrics:
                remove(["USLT"])
                if !value.isEmpty {
                    let encoding = textEncoding(for: value)
                    frames.append(Frame(id: "USLT", data: [encoding] + Array("eng".utf8) + terminator(encoding) + encode(value, encoding)))
                }
            }
        }
        switch changes.cover {
        case .keep: break
        case .remove: remove(["APIC"])
        case .set(let art):
            remove(["APIC"])
            frames.append(Frame(id: "APIC", data: [0] + Array(art.mimeType.utf8) + [0, 3, 0] + Array(art.data)))
        }
    }

    mutating func remove(_ ids: Set<String>) {
        frames.removeAll { ids.contains($0.id) }
    }

    /** Replaces every frame [id] with one holding [value]; empty removes them. Keeps the frame's place. */
    mutating func setText(_ id: String, _ value: String) {
        let position = frames.firstIndex { $0.id == id }
        frames.removeAll { $0.id == id }
        guard !value.isEmpty else { return }
        let encoding = textEncoding(for: value)
        let frame = Frame(id: id, data: [encoding] + encode(value, encoding))
        if let position, position <= frames.count {
            frames.insert(frame, at: position)
        } else {
            frames.append(frame)
        }
    }

    /** Latin-1 when the text fits; otherwise UTF-16 for 2.3 and UTF-8 for 2.4. */
    private func textEncoding(for text: String) -> UInt8 {
        if Bytes.latin1(text) != nil { return 0 }
        return version == 3 ? 1 : 3
    }

    private func terminator(_ encoding: UInt8) -> [UInt8] {
        encoding == 1 || encoding == 2 ? [0, 0] : [0]
    }

    private func encode(_ text: String, _ encoding: UInt8) -> [UInt8] {
        switch encoding {
        case 0: return Bytes.latin1Lossy(text)
        case 1: return [0xFF, 0xFE] + Array(text.data(using: .utf16LittleEndian) ?? Data())
        default: return Array(text.utf8)
        }
    }

    /** The whole tag, with [padding] zero bytes for later edits. */
    func render(padding: Int = 2048) -> [UInt8] {
        var body: [UInt8] = []
        for frame in frames {
            let size = frame.data.count
            body += Bytes.fourCC(frame.id)
            body += version == 3 ? Bytes.be(size, 4) : Bytes.syncsafe(size)
            body += frame.flags.count == 2 ? frame.flags : [0, 0]
            body += frame.data
        }
        body += [UInt8](repeating: 0, count: max(0, padding))
        return Array("ID3".utf8) + [version, 0, 0] + Bytes.syncsafe(body.count) + body
    }
}

/** The 128-byte ID3v1 tag at the end of old MP3s: title, artist, album and year are kept in step. */
enum ID3v1 {
    static func range(in b: [UInt8]) -> Range<Int>? {
        guard b.count >= 128, Bytes.matches(b, b.count - 128, "TAG") else { return nil }
        return (b.count - 128)..<b.count
    }

    static func apply(_ changes: TagChanges, to tag: inout [UInt8]) {
        guard tag.count == 128 else { return }
        func put(_ text: String, at start: Int, length: Int) {
            let bytes = Array(Bytes.latin1Lossy(text).prefix(length))
            for k in 0..<length { tag[start + k] = k < bytes.count ? bytes[k] : 0 }
        }
        if let title = changes.fields[.title] { put(title, at: 3, length: 30) }
        if let artist = changes.fields[.artist] { put(artist, at: 33, length: 30) }
        if let album = changes.fields[.album] { put(album, at: 63, length: 30) }
        if let year = changes.fields[.year] { put(String(year.prefix(4)), at: 93, length: 4) }
    }
}
