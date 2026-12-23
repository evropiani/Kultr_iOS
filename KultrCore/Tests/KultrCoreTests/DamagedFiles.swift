import XCTest
@testable import KultrCore

/** Numbers that repeat from run to run, for files damaged in the same way every time. */
struct SameRandom: RandomNumberGenerator {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 29)
    }
}

/**
 * Runs everything that reads music files over [file] with its headers damaged
 * in [count] ways: whatever a file claims, it must not take the app down.
 */
func readDamaged(_ file: [UInt8], fileExtension: String, count: Int = 1_500) {
    var random = SameRandom(UInt64(file.count))
    let reach = min(file.count, 1_200)
    for round in 0..<count {
        var b = file
        for _ in 0..<Int.random(in: 1...4, using: &random) {
            let at = Int.random(in: 0..<reach, using: &random)
            switch round % 3 {
            // A number that says far too much, one that says nothing, or anything.
            case 0: for k in at..<min(b.count, at + [1, 2, 4, 8].randomElement(using: &random)!) { b[k] = 0xFF }
            case 1: for k in at..<min(b.count, at + 4) { b[k] = 0 }
            default: b[at] = UInt8.random(in: 0...255, using: &random)
            }
        }
        if round % 7 == 0 { b.removeLast(Int.random(in: 0..<b.count, using: &random)) }
        let tags = AudioTagReader.read(DataSource(data: Data(b)), fileExtension: fileExtension, picture: round % 2 == 0)
        var track = LocalTrack(path: "f|a", fileName: "a", folderKey: "f|", folderName: "f", modified: 0, size: Int64(b.count))
        track = track.with(tags)
        _ = LocalCatalogBuilder.build([track])
        guard let format = EditableFormat.detect(b, fileExtension: fileExtension) else { continue }
        _ = AudioFileEditor.values(b, format: format)
        var changes = TagChanges()
        changes.fields[.title] = "New"
        _ = try? AudioFileEditor.applyTags(changes, to: b, format: format)
        _ = try? AudioFileEditor.cut(b, format: format, kept: [0..<300, 500..<900])
        if format == .mp4 {
            _ = MP4Tags.codec(b)
            _ = try? MP4Audio.cut(b, kept: [0..<300, 500..<900])
        }
    }
}
