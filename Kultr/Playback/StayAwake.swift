import AVFoundation
import Foundation

/**
 * Keeps Kultr running in the background while a shared device plays music it
 * gets straight from this iPhone. iOS only lets apps run on that play
 * something, so Kultr plays silence, beside whatever else is playing here.
 */
@MainActor
final class StayAwake {
    private var player: AVAudioPlayer?

    func start() {
        if let player {
            // A call may have stopped it.
            if !player.isPlaying { player.play() }
            return
        }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: .mixWithOthers)
        try? session.setActive(true)
        guard let player = try? AVAudioPlayer(data: Self.silence) else { return }
        player.numberOfLoops = -1
        player.play()
        self.player = player
        PlaybackLog.note("Staying awake: a shared device plays from this iPhone")
    }

    func stop() {
        guard let player else { return }
        self.player = nil
        player.stop()
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false)
        try? session.setCategory(.playback, mode: .default, policy: .longFormAudio)
        PlaybackLog.note("No need to stay awake any more")
    }

    /** Ten seconds of nothing, as a WAV file. */
    private static let silence: Data = {
        let rate: UInt32 = 8_000
        let bytes = rate * 2 * 10
        var file = Data("RIFF".utf8)
        func add<T: FixedWidthInteger>(_ number: T) { withUnsafeBytes(of: number.littleEndian) { file.append(contentsOf: $0) } }
        add(36 + bytes)
        file.append(Data("WAVEfmt ".utf8))
        add(UInt32(16))
        add(UInt16(1))
        add(UInt16(1))
        add(rate)
        add(rate * 2)
        add(UInt16(2))
        add(UInt16(16))
        file.append(Data("data".utf8))
        add(bytes)
        file.append(Data(count: Int(bytes)))
        return file
    }()
}
