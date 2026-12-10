#if canImport(AVFoundation)
import AVFoundation
import XCTest

/**
 * Where a jump into a FLAC file really lands. The file is loud noise for its
 * first 140 seconds and nearly silent after, so its bitrate is far from even,
 * and its second channel holds the second it belongs to, so a decoded sample
 * says exactly where reading began. The player opens downloaded songs with
 * exact timing (AVDeck.makePlayerItem); this checks that it lands where asked.
 */
final class SeekTimingTests: XCTestCase {
    private var folder: URL!
    private let rate = 22_050.0

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("kultr-seek-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func unevenFLAC(seconds: Int, loudFor: Int) throws -> URL {
        let url = folder.appendingPathComponent("uneven.flac")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVEncoderBitDepthHintKey: 16,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let perSecond = AVAudioFrameCount(rate)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: perSecond)!
        buffer.frameLength = perSecond
        var seed: UInt32 = 12_345
        for second in 0..<seconds {
            let left = buffer.floatChannelData![0]
            let marker = buffer.floatChannelData![1]
            for k in 0..<Int(perSecond) {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let noise = Float(Int32(bitPattern: seed) >> 16) / 32_768
                left[k] = second < loudFor ? noise * 0.8 : noise * 0.0005
                // A whole number in 16 bits: the second, times 128.
                marker[k] = Float(second * 128) / 32_768
            }
            try file.write(from: buffer)
        }
        return url
    }

    /** The second that reading [url] from [seconds] actually starts in; nil when nothing is there (past the end). */
    private func landing(_ url: URL, at seconds: Double, precise: Bool) async throws -> Int? {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: precise])
        let track = try await asset.loadTracks(withMediaType: .audio)[0]
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: seconds, preferredTimescale: 1_000), duration: CMTime(seconds: 1, preferredTimescale: 1_000))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        guard let sample = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(sample) else {
            reader.cancelReading()
            return nil
        }
        var bytes = [Int16](repeating: 0, count: 2)
        _ = bytes.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: 4, destination: $0.baseAddress!) }
        reader.cancelReading()
        // Rounded: the float to 16-bit conversion may scale by 32767 rather than 32768.
        return (Int(bytes[1]) + 64) / 128
    }

    func testAJumpIntoAnUnevenFLACLandsWhereAsked() async throws {
        let url = try unevenFLAC(seconds: 200, loudFor: 140)
        // Half way into each second, so a decoder starting a few samples early still counts as on time.
        for target in [30.5, 150.5, 190.5] {
            let guessed = try await landing(url, at: target, precise: false)
            let exact = try await landing(url, at: target, precise: true)
            func shown(_ second: Int?) -> String { second.map { "second \($0)" } ?? "nothing (past the end)" }
            print("Jump to \(target) s: lands in \(shown(guessed)) without exact timing, \(shown(exact)) with it")
            XCTAssertEqual(exact, Int(target), "with exact timing")
        }
    }
}
#endif
