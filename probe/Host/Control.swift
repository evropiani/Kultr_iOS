import AVFoundation
import MediaPlayer
import UIKit

private func note(_ text: String) {
    NSLog("CONTROL %@ (app state %d)", text, UIApplication.shared.applicationState.rawValue)
}

private let everything = UnsafeMutableRawPointer(bitPattern: -2)
private let registerDispatch = unsafeBitCast(
    dlsym(everything, "notify_register_dispatch")!,
    to: (@convention(c) (UnsafePointer<CChar>, UnsafeMutablePointer<Int32>, DispatchQueue, @escaping @convention(block) (Int32) -> Void) -> UInt32).self
)
private let getState = unsafeBitCast(
    dlsym(everything, "notify_get_state")!, to: (@convention(c) (Int32, UnsafeMutablePointer<UInt64>) -> UInt32).self
)

/** The smallest player there is: one tone, the system's Now Playing, and notes on what iOS tells it. */
@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    static let tone = Tone()
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        for name in ["com.apple.springboard.lockstate", "com.apple.springboard.lockcomplete", "com.apple.springboard.hasBlankedScreen"] {
            var token: Int32 = 0
            let status = registerDispatch(name, &token, .main) { token in
                var state: UInt64 = 0
                _ = getState(token, &state)
                note("\(name) \(state)")
            }
            NSLog("CONTROL registered \(name) \(status)")
        }
        for name in [UIApplication.protectedDataDidBecomeAvailableNotification, UIApplication.protectedDataWillBecomeUnavailableNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note("\($0.name.rawValue)") }
        }
        return true
    }
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        note("connect \(options)")
        let window = UIWindow(windowScene: scene as! UIWindowScene)
        let controller = UIViewController()
        controller.view.backgroundColor = .systemIndigo
        window.rootViewController = controller
        window.makeKeyAndVisible()
        self.window = window
        AppDelegate.tone.start()
    }
    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) { note("open \(contexts)") }
    func scene(_ scene: UIScene, willContinueUserActivityWithType type: String) { note("will continue \(type)") }
    func scene(_ scene: UIScene, continue activity: NSUserActivity) { note("continue \(activity.activityType) \(activity.userInfo ?? [:])") }
    func sceneWillEnterForeground(_ scene: UIScene) { note("will enter foreground") }
    func sceneDidBecomeActive(_ scene: UIScene) { note("did become active"); AppDelegate.tone.claim() }
    func sceneWillResignActive(_ scene: UIScene) { note("will resign active") }
    func sceneDidEnterBackground(_ scene: UIScene) { note("did enter background") }
}

final class Tone {
    private var player: AVPlayer?
    func claim() {
        guard ProcessInfo.processInfo.environment["PROBE_FIX"] == "1" else { return }
        guard let library = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY),
              let a = dlsym(library, "MRMediaRemoteGetLocalOrigin"), let b = dlsym(library, "MRMediaRemoteSetParentApplication")
        else { NSLog("CONTROL no MediaRemote functions"); return }
        let origin = unsafeBitCast(a, to: (@convention(c) () -> UnsafeRawPointer?).self)()
        NSLog("CONTROL claiming \(Bundle.main.bundleIdentifier ?? "?"), origin \(origin != nil)")
        if let origin { unsafeBitCast(b, to: (@convention(c) (UnsafeRawPointer, CFString) -> Void).self)(origin, Bundle.main.bundleIdentifier! as CFString) }
    }
    func start() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, policy: .longFormAudio)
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
        claim()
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
