import Foundation

/** The kinds of file the editor can change. */
enum EditableFormat: String, Sendable {
    case mp3, flac, mp4, wav, aiff

    static func detect(_ b: [UInt8], fileExtension: String) -> EditableFormat? {
        if MP4Tags.isMP4(b) { return .mp4 }
        if Bytes.matches(b, 0, "RIFF"), Bytes.matches(b, 8, "WAVE") { return .wav }
        if Bytes.matches(b, 0, "FORM"), Bytes.matches(b, 8, "AIFF") || Bytes.matches(b, 8, "AIFC") { return .aiff }
        var offset = 0
        while let (_, length) = ID3Tag.parse(b, at: offset) { offset += length }
        if Bytes.matches(b, offset, "fLaC") { return .flac }
        if MP3Audio.frame(b, at: offset) != nil { return .mp3 }
        // The name alone isn't enough: a server's error message can arrive under a song's name.
        let named = ["mp3", "mp2", "mpga"].contains(fileExtension.lowercased())
        return named && MP3Audio.startsSoon(b, after: offset) ? .mp3 : nil
    }

    /** The extension for a temporary copy, so AVFoundation knows what it is looking at. */
    var fileExtension: String {
        switch self {
        case .mp3: return "mp3"
        case .flac: return "flac"
        case .mp4: return "m4a"
        case .wav: return "wav"
        case .aiff: return "aiff"
        }
    }
}

/**
 * Reads and changes tags in every editable format, and cuts the formats
 * that can be cut by copying bytes (MP3, WAV, AIFF, AAC). FLAC and Apple
 * Lossless are cut through AVFoundation ([AudioEditing]).
 */
enum AudioFileEditor {
    static func values(_ b: [UInt8], format: EditableFormat) -> TagValues {
        switch format {
        case .mp3:
            var values = TagValues()
            var offset = 0
            while let (tag, length) = ID3Tag.parse(b, at: offset) {
                let found = tag.values()
                for (field, value) in found.fields { values.offer(field, value) }
                if values.cover == nil { values.cover = found.cover }
                offset += length
            }
            if let range = ID3v1.range(in: b) {
                let v1 = Array(b[range])
                func field(_ start: Int, _ length: Int) -> String? {
                    let bytes = v1[start..<(start + length)].prefix { $0 != 0 }
                    return String(bytes: bytes, encoding: .isoLatin1)
                }
                values.offer(.title, field(3, 30))
                values.offer(.artist, field(33, 30))
                values.offer(.album, field(63, 30))
                values.offer(.year, field(93, 4))
            }
            return values
        case .flac: return FLACMetadata.parse(b)?.values() ?? TagValues()
        case .mp4: return MP4Tags.values(b)
        case .wav, .aiff: return PCMAudio.values(b)
        }
    }

    /** [b] with [changes] written into its tags. */
    static func applyTags(_ changes: TagChanges, to b: [UInt8], format: EditableFormat) throws -> [UInt8] {
        if changes.isEmpty { return b }
        switch format {
        case .mp3:
            var offset = 0
            var merged: ID3Tag?
            while let (tag, length) = ID3Tag.parse(b, at: offset) {
                if var first = merged {
                    // A second tag right after the first: keep what only it has.
                    let ids = Set(first.frames.map { $0.id })
                    first.frames += tag.frames.filter { !ids.contains($0.id) }
                    merged = first
                } else {
                    merged = tag
                }
                offset += length
            }
            var tag = merged ?? ID3Tag(version: 4)
            tag.apply(changes)
            var rest = Array(b[offset...])
            if let range = ID3v1.range(in: rest) {
                var v1 = Array(rest[range])
                ID3v1.apply(changes, to: &v1)
                rest.replaceSubrange(range, with: v1)
            }
            return tag.render() + rest
        case .flac:
            guard var meta = FLACMetadata.parse(b) else { throw EditError.damaged }
            meta.apply(changes)
            return meta.render(audio: b[meta.audioOffset...])
        case .mp4:
            return try MP4Tags.apply(changes, to: b)
        case .wav, .aiff:
            return try PCMAudio.apply(changes, to: b)
        }
    }

    /** Whether cutting this file takes AVFoundation. */
    static func cutsWithAVFoundation(_ format: EditableFormat) -> Bool {
        format == .flac || format == .mp4
    }

    /** Cuts an MP3, WAV or AIFF, keeping [kept]. */
    static func cut(_ b: [UInt8], format: EditableFormat, kept: [Range<Int64>]) throws -> [UInt8] {
        switch format {
        case .mp3: return try MP3Audio.cut(b, kept: kept)
        case .wav, .aiff: return try PCMAudio.cut(b, kept: kept)
        case .flac, .mp4: throw EditError.unsupported
        }
    }
}
