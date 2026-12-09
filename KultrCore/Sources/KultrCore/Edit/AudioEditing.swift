#if canImport(AVFoundation)
import AVFoundation
import Foundation

/**
 * Renders an edited copy of a song: cuts at full quality (MP3, WAV and AIFF
 * by copying bytes, FLAC and Apple Lossless by decoding and encoding again
 * losslessly, AAC by copying its packets) and then writes the tags.
 */
enum AudioEditing {
    /** What the file is and what is in it, for the editor. */
    struct Opened: Sendable {
        var format: EditableFormat
        var codec: String?
        var values: TagValues
        var durationMs: Int64

        /** Whether the sound can be cut (tags can always be written). */
        var canCut: Bool { format != .mp4 || codec == "mp4a" || codec == "alac" }
    }

    static func open(_ url: URL) throws -> Opened {
        let b = [UInt8](try Data(contentsOf: url, options: .mappedIfSafe))
        guard let format = EditableFormat.detect(b, fileExtension: url.pathExtension) else { throw EditError.unsupported }
        let codec = format == .mp4 ? MP4Tags.codec(b) : nil
        var duration: Int64 = 0
        if format == .mp3 { duration = MP3Audio.durationMs(b) }
        if duration <= 0, let file = try? AVAudioFile(forReading: url) {
            duration = Int64((Double(file.length) / file.fileFormat.sampleRate * 1000).rounded())
        }
        return Opened(format: format, codec: codec, values: AudioFileEditor.values(b, format: format), durationMs: duration)
    }

    /**
     * Writes the edited song to [output]. [kept] is nil when only the tags
     * change. Every step happens on a copy; [input] is never touched.
     */
    static func render(input: URL, output: URL, kept: [Range<Int64>]?, changes: TagChanges) async throws {
        let original = [UInt8](try Data(contentsOf: input, options: .mappedIfSafe))
        guard let format = EditableFormat.detect(original, fileExtension: input.pathExtension) else { throw EditError.unsupported }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("kultr-edit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        var result: [UInt8]
        switch format {
        case .mp3, .wav, .aiff:
            result = original
            if let kept { result = try AudioFileEditor.cut(result, format: format, kept: kept) }
            result = try AudioFileEditor.applyTags(changes, to: result, format: format)
        case .flac:
            guard let originalMeta = FLACMetadata.parse(original) else { throw EditError.damaged }
            if let kept {
                let source = work.appendingPathComponent("in.flac")
                let cut = work.appendingPathComponent("out.flac")
                try FileManager.default.copyItem(at: input, to: source)
                try recodeLossless(input: source, output: cut, kept: kept)
                let fresh = [UInt8](try Data(contentsOf: cut))
                guard let freshMeta = FLACMetadata.parse(fresh) else { throw EditError("The cut FLAC could not be read back.") }
                var meta = freshMeta.adopting(metadataOf: originalMeta)
                meta.apply(changes)
                result = meta.render(audio: fresh[freshMeta.audioOffset...])
            } else {
                var meta = originalMeta
                meta.apply(changes)
                result = meta.render(audio: original[originalMeta.audioOffset...])
            }
        case .mp4:
            if let kept {
                let source = work.appendingPathComponent("in.m4a")
                let cut = work.appendingPathComponent("out.m4a")
                try FileManager.default.copyItem(at: input, to: source)
                switch MP4Tags.codec(original) {
                case "alac": try recodeLossless(input: source, output: cut, kept: kept)
                case "mp4a": try await passthroughCut(input: source, output: cut, kept: kept)
                default: throw EditError("Kultr can cut AAC and Apple Lossless M4A files, not this one.")
                }
                let fresh = [UInt8](try Data(contentsOf: cut))
                result = try MP4Tags.apply(changes, to: fresh, itemsFrom: original)
            } else {
                result = try MP4Tags.apply(changes, to: original)
            }
        }
        try? FileManager.default.removeItem(at: output)
        try Data(result).write(to: output, options: .atomic)
    }

    /** How long a file plays, as AVFoundation sees it (what the iPhone will play). */
    static func playbackMs(_ url: URL) async -> Int64? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration), duration.isNumeric, duration.seconds > 0 else { return nil }
        return Int64((duration.seconds * 1000).rounded())
    }

    // ------------------------------------------------------------- recode --

    /** The source bit depth a FLAC or Apple Lossless stream says it came from. */
    static func sourceBits(_ description: AudioStreamBasicDescription) -> Int {
        switch description.mFormatFlags {
        case 1: return 16
        case 2: return 20
        case 3: return 24
        case 4: return 32
        default: return description.mBitsPerChannel > 0 ? Int(description.mBitsPerChannel) : 16
        }
    }

    /**
     * Cuts a FLAC or Apple Lossless file: the kept samples are decoded and
     * encoded again with the same codec, rate, channels and bit depth, which
     * loses nothing.
     */
    static func recodeLossless(input: URL, output: URL, kept: [Range<Int64>]) throws {
        let source = try AVAudioFile(forReading: input, commonFormat: .pcmFormatFloat32, interleaved: false)
        let description = source.fileFormat.streamDescription.pointee
        let bits = sourceBits(description)
        let common: AVAudioCommonFormat = bits > 24 ? .pcmFormatInt32 : .pcmFormatFloat32
        let reader = common == .pcmFormatFloat32 ? source : try AVAudioFile(forReading: input, commonFormat: common, interleaved: false)
        var settings = source.fileFormat.settings
        settings[AVFormatIDKey] = description.mFormatID
        settings[AVSampleRateKey] = description.mSampleRate
        settings[AVNumberOfChannelsKey] = description.mChannelsPerFrame
        settings[AVEncoderBitDepthHintKey] = bits
        try? FileManager.default.removeItem(at: output)
        let sink = try AVAudioFile(forWriting: output, settings: settings, commonFormat: common, interleaved: false)
        let rate = source.fileFormat.sampleRate
        let capacity: AVAudioFrameCount = 32_768
        guard let buffer = AVAudioPCMBuffer(pcmFormat: reader.processingFormat, frameCapacity: capacity) else {
            throw EditError("Not enough memory to cut this file.")
        }
        var written: AVAudioFramePosition = 0
        for piece in kept {
            let from = max(0, AVAudioFramePosition((Double(piece.lowerBound) * rate / 1000).rounded()))
            let to = min(reader.length, AVAudioFramePosition((Double(piece.upperBound) * rate / 1000).rounded()))
            guard to > from else { continue }
            reader.framePosition = from
            var remaining = to - from
            while remaining > 0 {
                let want = AVAudioFrameCount(min(AVAudioFramePosition(capacity), remaining))
                try reader.read(into: buffer, frameCount: want)
                if buffer.frameLength == 0 { break }
                try sink.write(from: buffer)
                remaining -= AVAudioFramePosition(buffer.frameLength)
                written += AVAudioFramePosition(buffer.frameLength)
            }
        }
        guard written > 0 else { throw EditError("Nothing would be left of the song.") }
    }

    /** Cuts AAC in an M4A by copying the kept packets: no re-encoding. */
    static func passthroughCut(input: URL, output: URL, kept: [Range<Int64>]) async throws {
        let asset = AVURLAsset(url: input)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw EditError.damaged }
        let composition = AVMutableComposition()
        guard let target = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw EditError("The M4A could not be cut.")
        }
        var cursor = CMTime.zero
        for piece in kept {
            let range = CMTimeRange(start: CMTime(value: piece.lowerBound, timescale: 1000), end: CMTime(value: piece.upperBound, timescale: 1000))
            try target.insertTimeRange(range, of: track, at: cursor)
            cursor = CMTimeAdd(cursor, range.duration)
        }
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw EditError("The M4A could not be cut without re-encoding it.")
        }
        try? FileManager.default.removeItem(at: output)
        if #available(iOS 18, macOS 15, *) {
            try await session.export(to: output, as: .m4a)
        } else {
            session.outputURL = output
            session.outputFileType = .m4a
            await session.export()
            if session.status != .completed {
                throw session.error ?? EditError("The M4A could not be cut without re-encoding it.")
            }
        }
    }

    // ----------------------------------------------------------- waveform --

    /** The loudest sample in each of [count] equal slices of the song, from 0 to 1. */
    static func peaks(_ url: URL, count: Int) throws -> [Float] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let total = file.length
        guard total > 0, count > 0 else { return [] }
        var peaks = [Float](repeating: 0, count: count)
        let capacity: AVAudioFrameCount = 65_536
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: capacity) else { return [] }
        var position: AVAudioFramePosition = 0
        let channels = Int(file.processingFormat.channelCount)
        while position < total {
            try file.read(into: buffer, frameCount: capacity)
            let frames = Int(buffer.frameLength)
            if frames == 0 { break }
            guard let data = buffer.floatChannelData else { break }
            let perSlice = Double(total) / Double(count)
            for channel in 0..<channels {
                let samples = data[channel]
                for frame in 0..<frames {
                    let index = min(count - 1, Int(Double(position + AVAudioFramePosition(frame)) / perSlice))
                    let value = abs(samples[frame])
                    if value > peaks[index] { peaks[index] = value }
                }
            }
            position += AVAudioFramePosition(frames)
        }
        let top = peaks.max() ?? 0
        return top > 0 ? peaks.map { min(1, $0 / top) } : peaks
    }
}
#endif
