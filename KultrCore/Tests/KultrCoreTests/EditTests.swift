import XCTest
@testable import KultrCore

final class EditPlanTests: XCTestCase {
    func testKeptPiecesAndLength() {
        var plan = EditPlan(durationMs: 10_000)
        XCTAssertFalse(plan.changesAudio)
        plan.setStart(1_000)
        plan.setEnd(9_000)
        plan.cuts = [EditPlan.Cut(from: 4_000, to: 5_000), EditPlan.Cut(from: 4_500, to: 6_000)]
        XCTAssertEqual(plan.kept, [1_000..<4_000, 6_000..<9_000])
        XCTAssertEqual(plan.resultMs, 6_000)
        XCTAssertTrue(plan.changesAudio)
        XCTAssertTrue(plan.isRemoved(500))
        XCTAssertTrue(plan.isRemoved(5_000))
        XCTAssertFalse(plan.isRemoved(7_000))
        XCTAssertEqual(plan.playable(from: 4_200), 6_000)
        XCTAssertEqual(plan.playable(from: 0), 1_000)
        XCTAssertNil(plan.playable(from: 9_500))
        XCTAssertEqual(plan.resultPosition(of: 7_000), 4_000)
    }

    func testStartAndEndKeepASecond() {
        var plan = EditPlan(durationMs: 5_000)
        plan.setStart(4_800)
        XCTAssertEqual(plan.start, 4_000)
        plan.setEnd(100)
        XCTAssertEqual(plan.end, 5_000)
        let id = plan.addCut(around: 4_900, length: 2_000)
        XCTAssertNotNil(plan.cuts.first { $0.id == id })
        XCTAssertGreaterThanOrEqual(plan.cuts[0].from, plan.start)
    }
}

final class TagWriterTests: XCTestCase {
    // ------------------------------------------------------------- helpers --

    private func id3Frame(_ id: String, _ data: [UInt8]) -> [UInt8] {
        Array(id.utf8) + Bytes.be(data.count, 4) + [0, 0] + data
    }

    private func id3v23(_ frames: [[UInt8]]) -> [UInt8] {
        let body = frames.flatMap { $0 } + [UInt8](repeating: 0, count: 16)
        return Array("ID3".utf8) + [3, 0, 0] + Bytes.syncsafe(body.count) + body
    }

    private let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 0xC0, 0x00, 0x11, 0x08, 0x00, 0x20, 0x00, 0x40, 0x03, 0x01, 0x22, 0x00] + [UInt8](repeating: 7, count: 40)

    /** MPEG-1 Layer III, 128 kbps, 44.1 kHz, stereo: 417-byte frames of 1152 samples. */
    private func mp3Frame(mainDataBegin: Int, fill: UInt8) -> [UInt8] {
        var frame = [UInt8](repeating: fill, count: 417)
        frame[0] = 0xFF
        frame[1] = 0xFB
        frame[2] = 0x90
        frame[3] = 0x00
        for k in 4..<36 { frame[k] = 0x11 }
        frame[4] = UInt8((mainDataBegin >> 1) & 0xFF)
        frame[5] = UInt8((mainDataBegin & 1) << 7) | 0x11
        return frame
    }

    private func infoFrame() -> [UInt8] {
        var frame = [UInt8](repeating: 0, count: 417)
        frame[0] = 0xFF
        frame[1] = 0xFB
        frame[2] = 0x90
        frame[3] = 0x00
        let tag = Array("Info".utf8)
        for k in 0..<4 { frame[36 + k] = tag[k] }
        return frame
    }

    private func mp3(frames count: Int, tag: [UInt8]) -> [UInt8] {
        var audio = infoFrame()
        for index in 0..<count { audio += mp3Frame(mainDataBegin: index == 0 ? 0 : 100, fill: UInt8(index % 200 + 1)) }
        return tag + audio
    }

    // ----------------------------------------------------------------- ID3 --

    func testID3ChangesKeepOtherFramesAndVersion() throws {
        let tag = id3v23([
            id3Frame("TIT2", [0] + Array("Old title".utf8)),
            id3Frame("TRCK", [0] + Array("3/12".utf8)),
            id3Frame("TXXX", [0] + Array("KEEP".utf8) + [0] + Array("me".utf8)),
            id3Frame("APIC", [0] + Array("image/jpeg".utf8) + [0, 3, 0] + jpeg),
        ])
        let file = mp3(frames: 40, tag: tag)
        let before = AudioFileEditor.values(file, format: .mp3)
        XCTAssertEqual(before[.title], "Old title")
        XCTAssertEqual(before[.track], "3")
        XCTAssertEqual(before.cover?.data, Data(jpeg))

        var after = before
        after[.title] = "Nová píseň"
        after[.track] = "5"
        after[.year] = "2021"
        after[.lyrics] = "Line one\nLine two"
        let changes = TagChanges.between(before, after)
        XCTAssertEqual(Set(changes.fields.keys), [.title, .track, .year, .lyrics])
        let written = try AudioFileEditor.applyTags(changes, to: file, format: .mp3)

        guard let (parsed, length) = ID3Tag.parse(written) else { return XCTFail("no tag") }
        XCTAssertEqual(parsed.version, 3)
        XCTAssertEqual(parsed.rawText("TRCK"), "5/12")
        XCTAssertEqual(parsed.rawText("TYER"), "2021")
        XCTAssertEqual(parsed.frames("TXXX").count, 1)
        let values = parsed.values()
        XCTAssertEqual(values[.title], "Nová píseň")
        XCTAssertEqual(values[.lyrics], "Line one\nLine two")
        XCTAssertEqual(values.cover?.data, Data(jpeg))
        // The audio is untouched, right after the new tag.
        XCTAssertEqual(Array(written[length...]), Array(file[tag.count...]))
        // The app's own reader agrees.
        let read = AudioTagReader.read(DataSource(data: Data(written)), fileExtension: "mp3")
        XCTAssertEqual(read.title, "Nová píseň")
        XCTAssertEqual(read.track, 5)
    }

    func testID3CoverReplaceAndRemove() throws {
        let file = mp3(frames: 10, tag: [])
        let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13] + Array("IHDR".utf8) + Bytes.be(300, 4) + Bytes.be(200, 4) + [8, 6, 0, 0, 0]
        let art = CoverArt(data: Data(png))
        XCTAssertEqual(art.mimeType, "image/png")
        XCTAssertEqual(art.size.width, 300)
        XCTAssertEqual(art.size.height, 200)
        let withCover = try AudioFileEditor.applyTags(TagChanges(cover: .set(art)), to: file, format: .mp3)
        XCTAssertEqual(AudioFileEditor.values(withCover, format: .mp3).cover?.data, Data(png))
        XCTAssertEqual(ID3Tag.parse(withCover)?.tag.version, 4)
        let without = try AudioFileEditor.applyTags(TagChanges(cover: .remove), to: withCover, format: .mp3)
        XCTAssertNil(AudioFileEditor.values(without, format: .mp3).cover)
    }

    func testJPEGSize() {
        XCTAssertEqual(CoverArt(data: Data(jpeg)).size.width, 64)
        XCTAssertEqual(CoverArt(data: Data(jpeg)).size.height, 32)
    }

    // ----------------------------------------------------------------- MP3 --

    func testMP3CutKeepsWholeFramesAndFixesHeader() throws {
        let tag = id3v23([id3Frame("TIT2", [0] + Array("Song".utf8))])
        let file = mp3(frames: 200, tag: tag) + Array("TAG".utf8) + [UInt8](repeating: 0, count: 125)
        XCTAssertEqual(MP3Audio.durationMs(file), 200 * 1152 * 1000 / 44100)
        let cut = try MP3Audio.cut(file, kept: [0..<1_000, 2_000..<3_000])
        let (start, end) = MP3Audio.audioBounds(cut)
        XCTAssertEqual(start, tag.count)
        XCTAssertEqual(cut.count - end, 128)
        let frames = MP3Audio.frames(cut, from: start, to: end)
        XCTAssertEqual(MP3Audio.headerKind(cut, frames[0]), "Info")
        let audioFrames = frames.count - 1
        // 26.12 ms frames: about 38 in each second.
        XCTAssertEqual(audioFrames, 76)
        XCTAssertEqual(Bytes.be(cut, frames[0].offset + 36 + 8, 4), audioFrames)
        XCTAssertEqual(Bytes.be(cut, frames[0].offset + 36 + 12, 4), end - start)
        XCTAssertEqual(abs(MP3Audio.durationMs(cut) - 2_000), 0, accuracy: 30)
        // The first frame after the cut borrowed from a dropped frame: silenced. The one after it is intact.
        let afterCut = frames[1 + 38]
        XCTAssertEqual(MP3Audio.mainDataBegin(Array(cut[afterCut.offset..<(afterCut.offset + afterCut.length)]), afterCut), 0)
        let next = frames[1 + 39]
        XCTAssertEqual(MP3Audio.mainDataBegin(Array(cut[next.offset..<(next.offset + next.length)]), next), 100)
        // Frames before the cut are unchanged.
        let second = frames[2]
        XCTAssertEqual(Array(cut[second.offset..<(second.offset + 417)]), mp3Frame(mainDataBegin: 100, fill: 2))
    }

    func testMP3CRC() {
        XCTAssertEqual(MP3Audio.crc16([0x90, 0x00] + [UInt8](repeating: 0, count: 32)), MP3Audio.crc16([0x90, 0x00] + [UInt8](repeating: 0, count: 32)))
        XCTAssertNotEqual(MP3Audio.crc16([1]), MP3Audio.crc16([2]))
    }

    // ---------------------------------------------------------------- FLAC --

    private func flac(comments: [String], picture: Bool) -> [UInt8] {
        var streamInfo = [UInt8](repeating: 0, count: 34)
        // 44100 Hz, 2 channels, 16 bits, 441000 samples.
        let rate = 44100
        streamInfo[10] = UInt8((rate >> 12) & 0xFF)
        streamInfo[11] = UInt8((rate >> 4) & 0xFF)
        streamInfo[12] = UInt8(((rate & 0x0F) << 4) | (1 << 1) | 0)
        streamInfo[13] = 0xF0
        let samples = Bytes.be(441_000, 4)
        for k in 0..<4 { streamInfo[14 + k] = samples[k] }
        var blocks: [(UInt8, [UInt8])] = [(0, streamInfo)]
        blocks.append((4, FLACMetadata.renderComments(.init(vendor: Array("test".utf8), entries: comments))))
        if picture { blocks.append((6, FLACMetadata.renderPicture(CoverArt(data: Data(jpeg))))) }
        blocks.append((1, [UInt8](repeating: 0, count: 10)))
        var out = Array("fLaC".utf8)
        for (index, block) in blocks.enumerated() {
            out.append((index == blocks.count - 1 ? 0x80 : 0) | block.0)
            out += Bytes.be(block.1.count, 3) + block.1
        }
        return out + [0xFF, 0xF8, 0x69, 0x08, 1, 2, 3, 4, 5]
    }

    func testFLACCommentsAndPictures() throws {
        let file = flac(comments: ["TITLE=Old", "ARTIST=A", "ARTIST=B", "TRACKNUMBER=3", "TRACKTOTAL=12", "COMMENT=keep"], picture: true)
        let before = AudioFileEditor.values(file, format: .flac)
        XCTAssertEqual(before[.artist], "A; B")
        XCTAssertEqual(before[.track], "3")
        XCTAssertNotNil(before.cover)
        var after = before
        after[.title] = "New"
        after[.artist] = "Solo"
        after[.track] = "4"
        after[.lyrics] = "la la"
        after.cover = nil
        let written = try AudioFileEditor.applyTags(TagChanges.between(before, after), to: file, format: .flac)
        let values = AudioFileEditor.values(written, format: .flac)
        XCTAssertEqual(values[.title], "New")
        XCTAssertEqual(values[.artist], "Solo")
        XCTAssertEqual(values[.track], "4")
        XCTAssertEqual(values[.lyrics], "la la")
        XCTAssertNil(values.cover)
        guard let meta = FLACMetadata.parse(written) else { return XCTFail("unreadable") }
        let comments = meta.comments.entries
        XCTAssertTrue(comments.contains("COMMENT=keep"))
        XCTAssertTrue(comments.contains("TRACKTOTAL=12"))
        XCTAssertEqual(Array(written[meta.audioOffset...]), [0xFF, 0xF8, 0x69, 0x08, 1, 2, 3, 4, 5])
        let read = AudioTagReader.read(DataSource(data: Data(written)), fileExtension: "flac")
        XCTAssertEqual(read.title, "New")
        XCTAssertEqual(read.durationMs, 10_000)
    }

    // ----------------------------------------------------------------- MP4 --

    private func mp4(withTags: Bool) -> (file: [UInt8], payloadMarkers: [[UInt8]]) {
        let ftyp = MP4Tags.atom("ftyp", Array("M4A ".utf8) + Bytes.be(0, 4) + Array("M4A mp42isom".utf8))
        let stsdEntry = MP4Tags.atom("mp4a", [UInt8](repeating: 0, count: 28))
        let stsd = MP4Tags.atom("stsd", Bytes.be(0, 4) + Bytes.be(1, 4) + stsdEntry)
        func moov(offsets: [Int]) -> [UInt8] {
            let stco = MP4Tags.atom("stco", Bytes.be(0, 4) + Bytes.be(offsets.count, 4) + offsets.flatMap { Bytes.be($0, 4) })
            let stbl = MP4Tags.atom("stbl", stsd + stco)
            let trak = MP4Tags.atom("trak", MP4Tags.atom("mdia", MP4Tags.atom("minf", stbl)))
            let mvhd = MP4Tags.atom("mvhd", [UInt8](repeating: 0, count: 100))
            var udta: [UInt8] = []
            if withTags {
                let ilst = MP4Tags.atom("ilst", MP4Tags.textItem("\u{A9}nam", "Old") + MP4Tags.numberItem("trkn", number: 2, total: 9))
                let hdlr = MP4Tags.atom("hdlr", Bytes.be(0, 4) + Bytes.be(0, 4) + Array("mdir".utf8) + Array("appl".utf8) + [UInt8](repeating: 0, count: 9))
                udta = MP4Tags.atom("udta", MP4Tags.atom("meta", Bytes.be(0, 4) + hdlr + ilst))
            }
            return MP4Tags.atom("moov", mvhd + trak + udta)
        }
        let markers: [[UInt8]] = [Array("CHUNKONE".utf8), Array("CHUNKTWO".utf8)]
        let mdatContent = markers[0] + [UInt8](repeating: 9, count: 20) + markers[1]
        let draft = moov(offsets: [0, 0])
        let mdatStart = ftyp.count + draft.count
        let offsets = [mdatStart + 8, mdatStart + 8 + markers[0].count + 20]
        return (ftyp + moov(offsets: offsets) + MP4Tags.atom("mdat", mdatContent), markers)
    }

    private func chunkOffsets(_ b: [UInt8]) -> [Int] {
        var result: [Int] = []
        func walk(_ start: Int, _ end: Int) {
            for atom in MP4Tags.atoms(b, from: start, to: end) {
                if ["moov", "trak", "mdia", "minf", "stbl"].contains(atom.type) {
                    walk(atom.contentStart, atom.end)
                } else if atom.type == "stco" {
                    let count = Bytes.be(b, atom.contentStart + 4, 4)
                    for k in 0..<count { result.append(Bytes.be(b, atom.contentStart + 8 + 4 * k, 4)) }
                }
            }
        }
        walk(0, b.count)
        return result
    }

    func testMP4TagsMoveChunkOffsets() throws {
        let (file, markers) = mp4(withTags: false)
        XCTAssertEqual(MP4Tags.codec(file), "mp4a")
        for (offset, marker) in zip(chunkOffsets(file), markers) {
            XCTAssertEqual(Array(file[offset..<(offset + marker.count)]), marker)
        }
        var changes = TagChanges()
        changes.fields[.title] = "Brand new title"
        changes.fields[.track] = "7/10"
        changes.cover = .set(CoverArt(data: Data(jpeg)))
        let written = try MP4Tags.apply(changes, to: file)
        XCTAssertGreaterThan(written.count, file.count)
        for (offset, marker) in zip(chunkOffsets(written), markers) {
            XCTAssertEqual(Array(written[offset..<(offset + marker.count)]), marker)
        }
        let values = MP4Tags.values(written)
        XCTAssertEqual(values[.title], "Brand new title")
        XCTAssertEqual(values[.track], "7")
        XCTAssertEqual(values.cover?.data, Data(jpeg))
        let read = AudioTagReader.read(DataSource(data: Data(written)), fileExtension: "m4a")
        XCTAssertEqual(read.title, "Brand new title")
        XCTAssertEqual(read.track, 7)
    }

    func testMP4KeepsTotalsAndShrinks() throws {
        let (file, markers) = mp4(withTags: true)
        XCTAssertEqual(MP4Tags.values(file)[.title], "Old")
        var changes = TagChanges()
        changes.fields[.title] = ""
        changes.fields[.track] = "4"
        let written = try MP4Tags.apply(changes, to: file)
        XCTAssertNil(MP4Tags.values(written).fields[.title])
        let trkn = MP4Tags.items(written).first { $0.type == "trkn" }.flatMap { MP4Tags.data($0) }
        XCTAssertEqual(trkn.map { Bytes.be($0.value, 2, 2) }, 4)
        XCTAssertEqual(trkn.map { Bytes.be($0.value, 4, 2) }, 9)
        for (offset, marker) in zip(chunkOffsets(written), markers) {
            XCTAssertEqual(Array(written[offset..<(offset + marker.count)]), marker)
        }
        // Carrying the tags of one file over to another.
        let (plain, _) = mp4(withTags: false)
        let carried = try MP4Tags.apply(TagChanges(), to: plain, itemsFrom: file)
        XCTAssertEqual(MP4Tags.values(carried)[.title], "Old")
    }

    // ------------------------------------------------------------ WAV/AIFF --

    private func wav(seconds: Int, rate: Int, info: Bool) -> [UInt8] {
        let frames = seconds * rate
        var samples: [UInt8] = []
        for k in 0..<frames { samples += Bytes.le(k & 0xFFFF, 2) + Bytes.le(k & 0xFFFF, 2) }
        let fmt = Bytes.le(1, 2) + Bytes.le(2, 2) + Bytes.le(rate, 4) + Bytes.le(rate * 4, 4) + Bytes.le(4, 2) + Bytes.le(16, 2)
        var chunks = Array("fmt ".utf8) + Bytes.le(fmt.count, 4) + fmt
        chunks += Array("data".utf8) + Bytes.le(samples.count, 4) + samples
        if info {
            let entry = Array("INAM".utf8) + Bytes.le(4, 4) + Array("Old".utf8) + [0]
            let list = Array("INFO".utf8) + entry
            chunks += Array("LIST".utf8) + Bytes.le(list.count, 4) + list
        }
        return Array("RIFF".utf8) + Bytes.le(chunks.count + 4, 4) + Array("WAVE".utf8) + chunks
    }

    func testWAVCutIsSampleExact() throws {
        let file = wav(seconds: 2, rate: 8_000, info: true)
        let cut = try PCMAudio.cut(file, kept: [0..<500, 1_000..<1_500])
        guard let layout = PCMAudio.layout(cut), let data = layout.chunks.first(where: { $0.id == "data" })?.content else { return XCTFail("unreadable") }
        XCTAssertEqual(data.count, 8_000 * 4)
        // Frame 4000 of the result is frame 8000 of the original.
        XCTAssertEqual(Bytes.le(data, 4_000 * 4, 2), 8_000)
        XCTAssertEqual(Bytes.le(cut, 4, 4), cut.count - 8)
        XCTAssertEqual(AudioFileEditor.values(cut, format: .wav)[.title], "Old")
        var changes = TagChanges()
        changes.fields[.title] = "New"
        changes.fields[.artist] = "Someone"
        let tagged = try AudioFileEditor.applyTags(changes, to: cut, format: .wav)
        XCTAssertEqual(AudioFileEditor.values(tagged, format: .wav)[.title], "New")
        XCTAssertEqual(AudioFileEditor.values(tagged, format: .wav)[.artist], "Someone")
        let read = AudioTagReader.read(DataSource(data: Data(tagged)), fileExtension: "wav")
        XCTAssertEqual(read.title, "New")
        XCTAssertEqual(read.durationMs, 1_000)
        let entries = PCMAudio.info(PCMAudio.layout(tagged)!.chunks.first { $0.id == "LIST" }!.content)
        XCTAssertEqual(entries.first { $0.id == "INAM" }.map { String(decoding: $0.value.dropLast(), as: UTF8.self) }, "New")
    }

    func testAIFFCutUpdatesFrameCount() throws {
        let rate = 8_000
        // 8000 Hz as an 80-bit float: exponent 16383 + 12, mantissa 8000 << 51.
        let exponent = 16383 + 12
        let mantissa = UInt64(8_000) << 51
        var rateBytes = [UInt8(exponent >> 8), UInt8(exponent & 0xFF)]
        for k in (0..<8).reversed() { rateBytes.append(UInt8((mantissa >> (8 * UInt64(k))) & 0xFF)) }
        let frames = 2 * rate
        let comm = Bytes.be(1, 2) + Bytes.be(frames, 4) + Bytes.be(16, 2) + rateBytes
        var samples: [UInt8] = []
        for k in 0..<frames { samples += Bytes.be(k & 0xFFFF, 2) }
        let ssnd = Bytes.be(0, 4) + Bytes.be(0, 4) + samples
        let chunks = Array("COMM".utf8) + Bytes.be(comm.count, 4) + comm + Array("SSND".utf8) + Bytes.be(ssnd.count, 4) + ssnd
        let file = Array("FORM".utf8) + Bytes.be(chunks.count + 4, 4) + Array("AIFF".utf8) + chunks
        XCTAssertEqual(PCMAudio.layout(file)?.sampleRate, 8_000)
        let cut = try PCMAudio.cut(file, kept: [250..<750])
        guard let layout = PCMAudio.layout(cut), let newComm = layout.chunks.first(where: { $0.id == "COMM" })?.content,
              let newSsnd = layout.chunks.first(where: { $0.id == "SSND" })?.content else { return XCTFail("unreadable") }
        XCTAssertEqual(Bytes.be(newComm, 2, 4), 4_000)
        XCTAssertEqual(newSsnd.count, 8 + 4_000 * 2)
        XCTAssertEqual(Bytes.be(newSsnd, 8, 2), 2_000)
        var changes = TagChanges()
        changes.fields[.title] = "Aiff title"
        let tagged = try AudioFileEditor.applyTags(changes, to: cut, format: .aiff)
        XCTAssertEqual(AudioFileEditor.values(tagged, format: .aiff)[.title], "Aiff title")
        XCTAssertEqual(EditableFormat.detect(tagged, fileExtension: "aiff"), .aiff)
    }

    func testFormatDetection() {
        XCTAssertEqual(EditableFormat.detect(mp3(frames: 3, tag: []), fileExtension: "bin"), .mp3)
        XCTAssertEqual(EditableFormat.detect(flac(comments: [], picture: false), fileExtension: "bin"), .flac)
        XCTAssertEqual(EditableFormat.detect(mp4(withTags: false).file, fileExtension: "bin"), .mp4)
        XCTAssertEqual(EditableFormat.detect(wav(seconds: 1, rate: 8_000, info: false), fileExtension: "bin"), .wav)
        XCTAssertNil(EditableFormat.detect(Array("OggS-not-supported".utf8), fileExtension: "ogg"))
    }

    func testAServersAnswerIsNotAnMP3() {
        let json = #"{"subsonic-response":{"status":"failed","version":"1.16.1","error":{"code":50,"message":"not allowed"}}}"#
        let xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><subsonic-response status=\"failed\"><error code=\"50\"/></subsonic-response>"
        for answer in [json, xml, "<html>Sign in</html>", ""] {
            XCTAssertNil(EditableFormat.detect(Array(answer.utf8), fileExtension: "mp3"), answer)
        }
        // Padding or junk before the first frame is fine in a file that is called .mp3.
        let song = mp3(frames: 3, tag: [])
        XCTAssertEqual(EditableFormat.detect([UInt8](repeating: 0, count: 300) + song, fileExtension: "mp3"), .mp3)
        XCTAssertNil(EditableFormat.detect([UInt8](repeating: 0, count: 300) + song, fileExtension: "bin"))
    }

    func testDamagedFilesNeverTakeKultrDown() {
        let tag = id3v23([id3Frame("TIT2", [0] + Array("Title".utf8)), id3Frame("TLEN", [0] + Array("9223372036854775807".utf8))])
        readDamaged(mp3(frames: 6, tag: tag), fileExtension: "mp3")
        readDamaged(flac(comments: ["TITLE=One", "ARTIST=Two"], picture: true), fileExtension: "flac")
        readDamaged(mp4(withTags: true).file, fileExtension: "m4a")
        readDamaged(wav(seconds: 1, rate: 8_000, info: true), fileExtension: "wav", count: 400)
    }

    func testChangesOnlyWhatDiffers() {
        var old = TagValues()
        old[.title] = "Same"
        old[.artist] = "Before"
        var new = old
        new[.artist] = "  After  "
        let changes = TagChanges.between(old, new)
        XCTAssertEqual(changes.fields, [.artist: "After"])
        XCTAssertEqual(changes.cover, .keep)
        XCTAssertEqual(TagChanges.number("5", keepingTotalOf: "3/12"), "5/12")
        XCTAssertEqual(TagChanges.number("5/6", keepingTotalOf: "3/12"), "5/6")
        XCTAssertEqual(TagChanges.number("5", keepingTotalOf: nil), "5")
    }
}
