import XCTest
@testable import KultrCore

/** Cutting an M4A by copying packets, on a small file built here: 100 packets of 100 ms, each 10 bytes of its own number. */
final class MP4CutTests: XCTestCase {
    private func u32(_ value: Int) -> [UInt8] { Bytes.be(value, 4) }

    private func atom(_ type: String, _ content: [UInt8]) -> [UInt8] { MP4Tags.atom(type, content) }

    private func song(edit: (start: Int, length: Int)? = nil) -> [UInt8] {
        let count = 100
        let ftyp = atom("ftyp", Bytes.fourCC("M4A ") + u32(0) + Bytes.fourCC("isom"))
        func moov(dataStart: Int) -> [UInt8] {
            let mvhd = atom("mvhd", u32(0) + u32(0) + u32(0) + u32(1000) + u32(10_000) + [UInt8](repeating: 0, count: 80))
            let tkhd = atom("tkhd", u32(7) + u32(0) + u32(0) + u32(1) + u32(0) + u32(10_000) + [UInt8](repeating: 0, count: 60))
            let edts = edit.map { atom("edts", atom("elst", u32(0) + u32(1) + u32($0.length) + u32($0.start) + u32(0x0001_0000))) } ?? []
            let mdhd = atom("mdhd", u32(0) + u32(0) + u32(0) + u32(1000) + u32(10_000) + u32(0))
            let hdlr = atom("hdlr", u32(0) + u32(0) + Bytes.fourCC("soun") + [UInt8](repeating: 0, count: 13))
            let stsd = atom("stsd", u32(0) + u32(1) + atom("mp4a", [UInt8](repeating: 0, count: 28)))
            let stts = atom("stts", u32(0) + u32(1) + u32(count) + u32(100))
            let stsc = atom("stsc", u32(0) + u32(1) + u32(1) + u32(10) + u32(1))
            let stsz = atom("stsz", u32(0) + u32(0) + u32(count) + (0..<count).flatMap { _ in self.u32(10) })
            let stco = atom("stco", u32(0) + u32(10) + (0..<10).flatMap { self.u32(dataStart + $0 * 100) })
            let minf = atom("minf", atom("smhd", u32(0) + u32(0)) + atom("stbl", stsd + stts + stsc + stsz + stco))
            return atom("moov", mvhd + atom("trak", tkhd + edts + atom("mdia", mdhd + hdlr + minf)))
        }
        let size = moov(dataStart: 0).count
        let data = (0..<count).flatMap { [UInt8](repeating: UInt8($0), count: 10) }
        return ftyp + moov(dataStart: ftyp.count + size + 8) + u32(data.count + 8) + Bytes.fourCC("mdat") + data
    }

    /** The number of each packet, read back through the sample table. */
    private func packets(_ b: [UInt8]) throws -> [Int] {
        let track = try MP4Audio.soundTrack(b).track
        return track.samples.map { sample in
            let bytes = Set(b[sample.offset..<(sample.offset + sample.size)])
            XCTAssertEqual(bytes.count, 1)
            return Int(bytes.first ?? 0)
        }
    }

    func testDamagedFilesNeverTakeKultrDown() {
        readDamaged(song(edit: (start: 200, length: 9_500)), fileExtension: "m4a")
    }

    func testSizesNoNumberCanHoldAreRefused() {
        // Two boxes: a small one, then one that says it is as long as a number can be.
        let huge: [UInt8] = u32(1) + Bytes.fourCC("moov") + [0x7F] + [UInt8](repeating: 0xFF, count: 7)
        let b = atom("ftyp", Bytes.fourCC("M4A ") + u32(0)) + huge + [UInt8](repeating: 0, count: 32)
        XCTAssertEqual(MP4Tags.atoms(b, from: 0, to: b.count).map { $0.type }, ["ftyp"])
        XCTAssertEqual(AudioTagReader.read(DataSource(data: Data(b)), fileExtension: "m4a"), AudioTags())
        // A length of 292 million years, in a version-1 movie header.
        let most: [UInt8] = [0x7F] + [UInt8](repeating: 0xFF, count: 7)
        var header: [UInt8] = [1, 0, 0, 0] + [UInt8](repeating: 0, count: 16)
        header += u32(1) + most + [UInt8](repeating: 0, count: 80)
        let long = atom("mvhd", header)
        let c = atom("ftyp", Bytes.fourCC("M4A ") + u32(0)) + atom("moov", long)
        XCTAssertNil(AudioTagReader.read(DataSource(data: Data(c)), fileExtension: "m4a").durationMs)
        XCTAssertEqual(MP4Audio.scaled(9_500, 44_100, 1_000), 418_950)
        XCTAssertGreaterThan(MP4Audio.scaled(.max, 44_100, 1_000), 1_000_000_000_000)
    }

    func testReadsTheSampleTable() throws {
        let b = song()
        let track = try MP4Audio.soundTrack(b).track
        XCTAssertEqual(track.samples.count, 100)
        XCTAssertEqual(track.mediaDuration, 10_000)
        XCTAssertEqual(try packets(b), Array(0..<100))
    }

    func testCutsKeepThePacketsInsideAndTheirOrder() throws {
        let cut = try MP4Audio.cut(song(), kept: [0..<2_000, 5_000..<6_000])
        XCTAssertEqual(try packets(cut), Array(0..<20) + Array(50..<60))
        let track = try MP4Audio.soundTrack(cut).track
        XCTAssertEqual(track.mediaDuration, 3_000)
        XCTAssertEqual(track.mediaStart, 0)
        XCTAssertEqual(track.presented, 3_000)
        XCTAssertEqual(MP4Tags.codec(cut), "mp4a")
        // The movie box comes first and nothing is left over.
        XCTAssertEqual(MP4Tags.atoms(cut, from: 0, to: cut.count).map { $0.type }, ["ftyp", "moov", "mdat"])
    }

    func testTheFirstPartStartsExactlyWithAPacketBeforeIt() throws {
        let cut = try MP4Audio.cut(song(), kept: [2_550..<10_000])
        XCTAssertEqual(try packets(cut), Array(24..<100))
        let track = try MP4Audio.soundTrack(cut).track
        XCTAssertEqual(track.mediaStart, 150)
        XCTAssertEqual(track.presented, 7_450)
    }

    func testTheEncoderDelayStaysHiddenAndThePaddingAtTheEnd() throws {
        // 200 ms of start-up packets, 300 ms of padding: 9.5 s play.
        let b = song(edit: (start: 200, length: 9_500))
        let cut = try MP4Audio.cut(b, kept: [0..<1_000, 4_000..<9_500])
        let track = try MP4Audio.soundTrack(cut).track
        // From the start: everything up to 1.2 s of media; then 4.2 s on, to the very end.
        XCTAssertEqual(try packets(cut), Array(0..<12) + Array(42..<100))
        XCTAssertEqual(track.mediaStart, 200)
        XCTAssertEqual(track.presented, 7_000 - 200 - 300)
    }

    func testTagsAfterACutKeepThePacketsInPlace() throws {
        let cut = try MP4Audio.cut(song(), kept: [1_000..<3_000])
        var changes = TagChanges()
        changes.fields[.title] = "Cut"
        let tagged = try MP4Tags.apply(changes, to: cut, afterCut: true)
        XCTAssertEqual(MP4Tags.values(tagged)[.title], "Cut")
        XCTAssertEqual(try packets(tagged), try packets(cut))
    }

    func testOldGaplessNotesGoAfterACut() throws {
        let name = atom("mean", u32(0) + Array("com.apple.iTunes".utf8)) + atom("name", u32(0) + Array("iTunSMPB".utf8))
        let note = MP4Tags.Item(type: "----", bytes: atom("----", name + atom("data", u32(1) + u32(0) + Array(" 00000000 00000840".utf8))))
        let title = MP4Tags.Item(type: "\u{A9}nam", bytes: MP4Tags.textItem("\u{A9}nam", "Kept"))
        XCTAssertTrue(MP4Tags.isGaplessNote(note))
        XCTAssertFalse(MP4Tags.isGaplessNote(title))
    }
}
