#if canImport(AVFoundation)
import AVFoundation
import XCTest
@testable import KultrCore

/** Cutting through AVFoundation, on real files written here (FLAC, Apple Lossless, AAC). */
final class AudioEditingTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("kultr-edit-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /** [seconds] of a stereo tone, each second a different pitch, written with [settings]. */
    private func tone(_ name: String, seconds: Double, settings: [String: Any]) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let rate = 44_100.0
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let frames = AVAudioFrameCount(seconds * rate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { throw EditError("buffer") }
        buffer.frameLength = frames
        for channel in 0..<Int(format.channelCount) {
            let samples = buffer.floatChannelData![channel]
            for k in 0..<Int(frames) {
                // A new pitch every second, never a whole number of waves in half a second.
                let pitch = 223.0 + 220.0 * Double(k / 44_100)
                samples[k] = Float(sin(2 * Double.pi * pitch * Double(k) / rate) * 0.5)
            }
        }
        try file.write(from: buffer)
        return url
    }

    private func samples(_ url: URL, from: AVAudioFramePosition, count: AVAudioFrameCount) throws -> [Float] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        file.framePosition = from
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count)!
        try file.read(into: buffer, frameCount: count)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }

    func testFLACCutIsLossless() async throws {
        let source = try tone("song.flac", seconds: 3, settings: [
            AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2, AVEncoderBitDepthHintKey: 24,
        ])
        var titled = [UInt8](try Data(contentsOf: source))
        var changes = TagChanges()
        changes.fields[.title] = "Before"
        titled = try AudioFileEditor.applyTags(changes, to: titled, format: .flac)
        try Data(titled).write(to: source)

        let output = folder.appendingPathComponent("cut.flac")
        var edit = TagChanges()
        edit.fields[.artist] = "After"
        try await AudioEditing.render(input: source, output: output, kept: [0..<1_000, 2_000..<3_000], changes: edit)
        let opened = try AudioEditing.open(output)
        XCTAssertEqual(opened.format, .flac)
        XCTAssertEqual(opened.values[.title], "Before")
        XCTAssertEqual(opened.values[.artist], "After")
        XCTAssertEqual(Double(opened.durationMs), 2_000, accuracy: 5)
        let written = try AVAudioFile(forReading: output)
        XCTAssertEqual(AudioEditing.sourceBits(written.fileFormat.streamDescription.pointee), 24)
        // The second kept second starts at frame 44100 of the cut and frame 88200 of the source.
        XCTAssertEqual(try samples(output, from: 44_100, count: 4_096), try samples(source, from: 88_200, count: 4_096))
        XCTAssertEqual(try samples(output, from: 1_000, count: 4_096), try samples(source, from: 1_000, count: 4_096))
    }

    func testAppleLosslessCutIsLossless() async throws {
        let source = try tone("song.m4a", seconds: 3, settings: [
            AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2, AVEncoderBitDepthHintKey: 16,
        ])
        XCTAssertEqual(MP4Tags.codec([UInt8](try Data(contentsOf: source))), "alac")
        let output = folder.appendingPathComponent("cut.m4a")
        var edit = TagChanges()
        edit.fields[.title] = "Lossless"
        // The cut itself, before any tags: one second, as written.
        let plain = folder.appendingPathComponent("plain.m4a")
        try AudioEditing.recodeLossless(input: source, output: plain, kept: [500..<1_500])
        XCTAssertEqual(try AVAudioFile(forReading: plain).length, 44_100)
        try await AudioEditing.render(input: source, output: output, kept: [500..<1_500], changes: edit)
        let opened = try AudioEditing.open(output)
        XCTAssertEqual(opened.values[.title], "Lossless")
        XCTAssertEqual(Double(opened.durationMs), 1_000, accuracy: 5)
        XCTAssertEqual(try samples(output, from: 0, count: 4_096), try samples(source, from: 22_050, count: 4_096))
    }

    func testAACCutWithoutReencoding() async throws {
        let source = try tone("song.m4a", seconds: 4, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000,
        ])
        var tagged = [UInt8](try Data(contentsOf: source))
        var changes = TagChanges()
        changes.fields[.album] = "Kept album"
        tagged = try MP4Tags.apply(changes, to: tagged)
        try Data(tagged).write(to: source)
        XCTAssertEqual(MP4Tags.codec(tagged), "mp4a")

        let output = folder.appendingPathComponent("cut.m4a")
        try await AudioEditing.render(input: source, output: output, kept: [0..<1_000, 3_000..<4_000], changes: TagChanges())
        let length = await AudioEditing.playbackMs(output)
        XCTAssertNotNil(length)
        XCTAssertEqual(Double(length ?? 0), 2_000, accuracy: 120)
        XCTAssertEqual(try AudioEditing.open(output).values[.album], "Kept album")
    }

    func testWaveform() throws {
        let source = try tone("wave.flac", seconds: 2, settings: [
            AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2, AVEncoderBitDepthHintKey: 16,
        ])
        let peaks = try AudioEditing.peaks(source, count: 100)
        XCTAssertEqual(peaks.count, 100)
        XCTAssertEqual(peaks.max() ?? 0, 1, accuracy: 0.001)
        XCTAssertGreaterThan(peaks.min() ?? 0, 0.5)
    }
}
#endif
