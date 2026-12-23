import AVFoundation
import MediaPlayer
import SwiftUI

/** The smallest player there is: one tone, the system's Now Playing, nothing else. */
@main
struct ControlApp: App {
    @State private var player = Tone()
    var body: some Scene {
        WindowGroup { Text("Control app").onAppear { player.start() } }
    }
}

final class Tone {
    private var player: AVPlayer?
    func start() {
        let env = ProcessInfo.processInfo.environment
        let session = AVAudioSession.sharedInstance()
        if env["PROBE_POLICY"] == "long" {
            try? session.setCategory(.playback, mode: .default, policy: .longFormAudio)
        } else {
            try? session.setCategory(.playback, mode: .default)
        }
        try? session.setActive(true)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tone.wav")
        try? Self.wav().write(to: url)
        let player = AVPlayer(url: url)
        self.player = player
        let commands = MPRemoteCommandCenter.shared()
        commands.playCommand.addTarget { _ in player.play(); return .success }
        commands.pauseCommand.addTarget { _ in player.pause(); return .success }
        player.play()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: "Control Song", MPMediaItemPropertyArtist: "Control Artist",
            MPMediaItemPropertyPlaybackDuration: 600.0, MPNowPlayingInfoPropertyElapsedPlaybackTime: 0.0,
            MPNowPlayingInfoPropertyPlaybackRate: 1.0,
        ]
    }
    static func wav() -> Data {
        let rate = 8000, n = rate * 600
        var d = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + n * 2); d.append(contentsOf: Array("WAVEfmt ".utf8))
        u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16); d.append(contentsOf: Array("data".utf8)); u32(n * 2)
        var samples = [Int16](repeating: 0, count: n)
        for i in 0..<n { samples[i] = Int16(5000 * sin(Double(i) * 2 * .pi * 330 / Double(rate))) }
        samples.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }
}
