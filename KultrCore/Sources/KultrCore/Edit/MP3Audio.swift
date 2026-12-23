import Foundation

/**
 * MP3s cut without re-encoding: whole frames (about 26 ms each) are kept or
 * dropped. A frame right after a cut that borrows bits from a dropped frame
 * (MP3's bit reservoir) is made silent rather than left to crackle, and the
 * Xing/Info header is rewritten so players get the new length right.
 */
enum MP3Audio {
    struct Frame {
        var offset: Int
        var length: Int
        var mpeg1: Bool
        var layer: Int
        var protected: Bool
        var mono: Bool
        var sampleRate: Int
        var samples: Int

        var sideInfoLength: Int { layer == 3 ? (mpeg1 ? (mono ? 17 : 32) : (mono ? 9 : 17)) : 0 }
        var sideInfoOffset: Int { 4 + (protected ? 2 : 0) }
        var mainDataLength: Int { max(0, length - sideInfoOffset - sideInfoLength) }
    }

    private static let bitrates: [[Int]] = [
        [0, 32, 64, 96, 128, 160, 192, 224, 256, 288, 320, 352, 384, 416, 448],
        [0, 32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384],
        [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320],
        [0, 32, 48, 56, 64, 80, 96, 112, 128, 144, 160, 176, 192, 224, 256],
        [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160],
    ]

    static func frame(_ b: [UInt8], at i: Int) -> Frame? {
        guard i >= 0, i + 4 <= b.count, b[i] == 0xFF, b[i + 1] & 0xE0 == 0xE0 else { return nil }
        let version = (b[i + 1] >> 3) & 3
        let layerBits = (b[i + 1] >> 1) & 3
        guard version != 1, layerBits != 0 else { return nil }
        let bitrateIndex = Int(b[i + 2] >> 4)
        let rateIndex = Int((b[i + 2] >> 2) & 3)
        guard bitrateIndex != 0, bitrateIndex != 15, rateIndex != 3 else { return nil }
        let mpeg1 = version == 3
        let layer = 4 - Int(layerBits)
        let rates = [[44100, 48000, 32000], [22050, 24000, 16000], [11025, 12000, 8000]]
        let sampleRate = rates[mpeg1 ? 0 : (version == 2 ? 1 : 2)][rateIndex]
        let table = mpeg1 ? layer - 1 : (layer == 1 ? 3 : 4)
        let bitrate = bitrates[table][bitrateIndex] * 1000
        let padding = Int((b[i + 2] >> 1) & 1)
        let length: Int
        switch layer {
        case 1: length = (12 * bitrate / sampleRate + padding) * 4
        case 2: length = 144 * bitrate / sampleRate + padding
        default: length = (mpeg1 ? 144 : 72) * bitrate / sampleRate + padding
        }
        guard length > 4 else { return nil }
        let samples = layer == 1 ? 384 : (layer == 2 || mpeg1 ? 1152 : 576)
        return Frame(
            offset: i, length: length, mpeg1: mpeg1, layer: layer, protected: b[i + 1] & 1 == 0,
            mono: (b[i + 3] >> 6) == 3, sampleRate: sampleRate, samples: samples
        )
    }

    /** Whether MP3 sound begins a little after [offset]: some files have padding or junk before their first frame. */
    static func startsSoon(_ b: [UInt8], after offset: Int) -> Bool {
        guard offset < b.count else { return false }
        return (offset..<min(b.count, offset + 128 * 1024)).contains { i in
            guard let first = frame(b, at: i) else { return false }
            return frame(b, at: first.offset + first.length) != nil
        }
    }

    /** Where the audio starts (after ID3v2) and ends (before APE, Lyrics3 and ID3v1 at the end). */
    static func audioBounds(_ b: [UInt8]) -> (start: Int, end: Int) {
        var start = 0
        while let (_, length) = ID3Tag.parse(b, at: start) { start += length }
        var end = b.count
        if ID3v1.range(in: b) != nil { end -= 128 }
        if end - 32 >= start, Bytes.matches(b, end - 32, "APETAGEX") {
            let size = Bytes.le(b, end - 32 + 12, 4)
            let flags = Bytes.le(b, end - 32 + 20, 4)
            end -= size + (flags & (1 << 31) != 0 ? 32 : 0)
        }
        if end - 15 >= start, Bytes.matches(b, end - 9, "LYRICS200"),
           let size = Int(String(decoding: b[(end - 15)..<(end - 9)], as: UTF8.self)) {
            end -= size + 15
        }
        return (start, max(start, min(end, b.count)))
    }

    /** Every frame between [start] and [end], skipping junk between them. */
    static func frames(_ b: [UInt8], from start: Int, to end: Int) -> [Frame] {
        var result: [Frame] = []
        var i = start
        var stream: (Bool, Int, Int)?
        while i + 4 <= end {
            if let f = frame(b, at: i), i + f.length <= end {
                let same = { (g: Frame) in g.mpeg1 == f.mpeg1 && g.layer == f.layer && g.sampleRate == f.sampleRate }
                if let stream {
                    if stream.0 == f.mpeg1 && stream.1 == f.layer && stream.2 == f.sampleRate {
                        result.append(f)
                        i += f.length
                        continue
                    }
                } else {
                    // The first frame counts only if another one follows it.
                    let next = i + f.length
                    if next + 4 > end || frame(b, at: next).map(same) == true {
                        stream = (f.mpeg1, f.layer, f.sampleRate)
                        result.append(f)
                        i += f.length
                        continue
                    }
                }
            }
            i += 1
        }
        return result
    }

    /** "Xing", "Info" or "VBRI" when [f] is a header frame rather than sound. */
    static func headerKind(_ b: [UInt8], _ f: Frame) -> String? {
        let at = f.offset + f.sideInfoOffset + f.sideInfoLength
        if Bytes.matches(b, at, "Xing") { return "Xing" }
        if Bytes.matches(b, at, "Info") { return "Info" }
        if Bytes.matches(b, f.offset + 36, "VBRI") { return "VBRI" }
        return nil
    }

    static func mainDataBegin(_ bytes: [UInt8], _ f: Frame) -> Int {
        let s = f.sideInfoOffset
        guard s + 1 < bytes.count else { return 0 }
        return f.mpeg1 ? (Int(bytes[s]) << 1) | Int(bytes[s + 1] >> 7) : Int(bytes[s])
    }

    /** Clears a frame's side info, which makes it decode as silence, and fixes its checksum. */
    static func silence(_ bytes: inout [UInt8], _ f: Frame) {
        let s = f.sideInfoOffset
        for k in s..<min(bytes.count, s + f.sideInfoLength) { bytes[k] = 0 }
        if f.protected, bytes.count >= s + f.sideInfoLength {
            let crc = crc16(Array(bytes[2..<4]) + Array(bytes[s..<(s + f.sideInfoLength)]))
            bytes[4] = UInt8(crc >> 8)
            bytes[5] = UInt8(crc & 0xFF)
        }
    }

    static func crc16(_ data: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in data {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 { crc = crc & 0x8000 != 0 ? (crc << 1) ^ 0x8005 : crc << 1 }
        }
        return crc
    }

    /** The length in milliseconds, counted from the frames. */
    static func durationMs(_ b: [UInt8]) -> Int64 {
        let (start, end) = audioBounds(b)
        var all = frames(b, from: start, to: end)
        if let first = all.first, headerKind(b, first) != nil { all.removeFirst() }
        guard let first = all.first else { return 0 }
        return Int64(all.count) * Int64(first.samples) * 1000 / Int64(first.sampleRate)
    }

    static func cut(_ b: [UInt8], kept: [Range<Int64>]) throws -> [UInt8] {
        let (start, end) = audioBounds(b)
        var all = frames(b, from: start, to: end)
        guard !all.isEmpty else { throw EditError.damaged }
        var header: Frame?
        var headerType: String?
        if let first = all.first, let kind = headerKind(b, first) {
            header = first
            headerType = kind
            all.removeFirst()
        }
        guard let firstAudio = all.first else { throw EditError.damaged }
        let msPerFrame = Double(firstAudio.samples) * 1000 / Double(firstAudio.sampleRate)

        // A frame stays when its middle falls inside a kept piece.
        var chosen: [Int] = []
        for piece in kept {
            let from = max(0, Int((Double(piece.lowerBound) / msPerFrame - 0.5).rounded(.up)))
            let to = min(all.count, Int((Double(piece.upperBound) / msPerFrame - 0.5).rounded(.up)))
            if to > from { chosen += Array(from..<to) }
        }
        guard !chosen.isEmpty else { throw EditError("Nothing would be left of the song.") }

        var audio: [UInt8] = []
        audio.reserveCapacity(chosen.count * firstAudio.length + 4096)
        var offsets: [Int] = []
        offsets.reserveCapacity(chosen.count)
        var reservoir = 0
        var previous: Int?
        for index in chosen {
            let f = all[index]
            let joined = previous.map { index == $0 + 1 } ?? (index == 0)
            if !joined { reservoir = 0 }
            var bytes = Array(b[f.offset..<(f.offset + f.length)])
            if f.layer == 3 {
                if mainDataBegin(bytes, f) > reservoir { silence(&bytes, f) }
                reservoir += f.mainDataLength
            }
            offsets.append(audio.count)
            audio += bytes
            previous = index
        }

        var head: [UInt8] = []
        if let header, let headerType {
            head = Array(b[header.offset..<(header.offset + header.length)])
            for k in 4..<head.count { head[k] = 0 }
            head[1] |= 0x01 // no checksum on the header frame
            var plain = header
            plain.protected = false
            let at = plain.sideInfoOffset + plain.sideInfoLength
            let tag = headerType == "Info" ? "Info" : "Xing"
            let total = head.count + audio.count
            if head.count >= at + 16 {
                let withTOC = head.count >= at + 116
                var fields = Array(tag.utf8) + Bytes.be(withTOC ? 7 : 3, 4) + Bytes.be(chosen.count, 4) + Bytes.be(total, 4)
                if withTOC {
                    for k in 0..<100 {
                        let frameIndex = min(offsets.count - 1, Int(Double(k) / 100 * Double(offsets.count)))
                        let position = head.count + offsets[frameIndex]
                        fields.append(UInt8(min(255, position * 256 / max(1, total))))
                    }
                }
                for (k, byte) in fields.enumerated() { head[at + k] = byte }
            } else {
                head = []
            }
        }
        return Array(b[0..<start]) + head + audio + Array(b[end...])
    }
}
