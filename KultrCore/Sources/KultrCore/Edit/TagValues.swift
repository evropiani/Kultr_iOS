import Foundation

/** The tag fields the editor shows and changes. */
enum TagField: String, CaseIterable, Codable, Sendable {
    case title, artist, album, albumArtist, track, disc, year, genre, lyrics

    var label: String {
        switch self {
        case .title: return "Title"
        case .artist: return "Artist"
        case .album: return "Album"
        case .albumArtist: return "Album artist"
        case .track: return "Track"
        case .disc: return "Disc"
        case .year: return "Year"
        case .genre: return "Genre"
        case .lyrics: return "Lyrics"
        }
    }

    /** The fields that belong to the whole album, for editing every song of one at once. */
    static let albumFields: [TagField] = [.album, .albumArtist, .year, .genre]
}

/** A picture for inside a file. */
struct CoverArt: Equatable, Sendable {
    var data: Data
    var mimeType: String

    init(data: Data, mimeType: String? = nil) {
        self.data = data
        self.mimeType = mimeType ?? CoverArt.sniff(data)
    }

    var isPNG: Bool { mimeType == "image/png" }

    static func sniff(_ data: Data) -> String {
        data.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "image/png" : "image/jpeg"
    }

    /** Width and height, read from the PNG or JPEG header; zero when they can't be found. */
    var size: (width: Int, height: Int) {
        let b = [UInt8](data.prefix(64 * 1024))
        if isPNG {
            // The IHDR chunk comes first: width and height right after its type.
            guard b.count >= 24 else { return (0, 0) }
            return (Bytes.be(b, 16, 4), Bytes.be(b, 20, 4))
        }
        var i = 2
        while i + 9 < b.count {
            guard b[i] == 0xFF else { i += 1; continue }
            let marker = b[i + 1]
            if marker == 0xD8 || marker == 0x01 || (0xD0...0xD7).contains(marker) { i += 2; continue }
            let length = Bytes.be(b, i + 2, 2)
            // Start-of-frame markers carry the size; C4, C8 and CC are other tables.
            if (0xC0...0xCF).contains(marker), marker != 0xC4, marker != 0xC8, marker != 0xCC {
                return (Bytes.be(b, i + 7, 2), Bytes.be(b, i + 5, 2))
            }
            i += 2 + max(length, 2)
        }
        return (0, 0)
    }
}

/** What a file's tags say, field by field, as text the editor shows. */
struct TagValues: Equatable, Sendable {
    var fields: [TagField: String] = [:]
    var cover: CoverArt?

    init(fields: [TagField: String] = [:], cover: CoverArt? = nil) {
        self.fields = fields
        self.cover = cover
    }

    subscript(_ field: TagField) -> String {
        get { fields[field] ?? "" }
        set { fields[field] = newValue }
    }

    /** Sets [field] unless it has a value already (formats can say the same thing twice). */
    mutating func offer(_ field: TagField, _ value: String?) {
        guard let value, fields[field] == nil else { return }
        let trimmed = value.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{0}")))
        if !trimmed.isEmpty { fields[field] = trimmed }
    }
}

/** What happens to the picture inside a file. */
enum CoverChange: Equatable, Sendable {
    case keep
    case remove
    case set(CoverArt)
}

/** The changes to make: fields with their new text (empty removes the field), and the picture. */
struct TagChanges: Equatable, Sendable {
    var fields: [TagField: String] = [:]
    var cover: CoverChange = .keep

    init(fields: [TagField: String] = [:], cover: CoverChange = .keep) {
        self.fields = fields
        self.cover = cover
    }

    var isEmpty: Bool { fields.isEmpty && cover == .keep }

    /** Only what differs between what the file said and what was typed. */
    static func between(_ old: TagValues, _ new: TagValues) -> TagChanges {
        var changes = TagChanges()
        for field in TagField.allCases {
            let before = old[field].trimmingCharacters(in: .whitespacesAndNewlines)
            let after = field == .lyrics
                ? new[field].trimmingCharacters(in: .whitespacesAndNewlines)
                : new[field].trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
            if before != after { changes.fields[field] = after }
        }
        if old.cover != new.cover {
            changes.cover = new.cover.map { .set($0) } ?? .remove
        }
        return changes
    }

    /**
     * The number to write for a track or disc: what was typed, keeping the
     * total ("3/12") the file had when only the number was typed.
     */
    static func number(_ typed: String, keepingTotalOf old: String?) -> String {
        let value = typed.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty, !value.contains("/") else { return value }
        guard let old, let slash = old.firstIndex(of: "/") else { return value }
        let total = old[old.index(after: slash)...].trimmingCharacters(in: .whitespaces)
        return total.isEmpty ? value : "\(value)/\(total)"
    }

    /** "3/12" → (3, 12); "3" → (3, nil). */
    static func numberAndTotal(_ text: String) -> (Int?, Int?) {
        let parts = text.split(separator: "/", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        let number = parts.first.flatMap { Int($0) }
        let total = parts.count > 1 ? Int(parts[1]) : nil
        return (number, total)
    }
}

/** "3/12" → "3", for showing a track or disc number. */
func leadingNumberText(_ text: String?) -> String? {
    guard let text else { return nil }
    let digits = text.trimmingCharacters(in: .whitespaces).prefix { $0.isNumber }
    return digits.isEmpty ? nil : String(Int(digits).map { String($0) } ?? String(digits))
}
