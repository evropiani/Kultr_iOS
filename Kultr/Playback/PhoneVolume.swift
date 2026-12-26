import AVFoundation
import MediaPlayer
import Observation
import UIKit

/**
 * This iPhone's volume, for the slider under Konnekt and for the devices that
 * control it from afar.
 *
 * iOS lets no app set it; only the slider Apple draws itself may
 * (`MPVolumeView`). So Kultr moves that one, unseen, and looks whether the
 * volume followed. Where it doesn't, or there is no such slider (the
 * simulator, a loudspeaker that keeps its volume to itself), the slider is
 * Kultr's own volume, on top of the iPhone's.
 */
@MainActor
@Observable
final class PhoneVolume {
    private enum Way {
        /** Not tried yet. */
        case unknown
        case system
        case own
    }

    private(set) var percent = 100.0
    /** Whether this is the volume the buttons on the side change as well. */
    var isSystem: Bool { way != .own }

    private var way = Way.unknown
    /** Kultr's own is used only because iOS left the slider alone while Kultr was out of sight. */
    @ObservationIgnored private var tryAgain = false
    @ObservationIgnored private unowned let graph: AppGraph
    @ObservationIgnored private let view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 200, height: 40))
    @ObservationIgnored private var observer: NSKeyValueObservation?
    @ObservationIgnored private var check: Task<Void, Never>?
    /** What the slider was last moved to: the volume follows a moment later, step by step. */
    @ObservationIgnored private var heldUntil = Date.distantPast
    @ObservationIgnored private var removal: Task<Void, Never>?

    init(graph: AppGraph) { self.graph = graph }

    private var slider: UISlider? { view.subviews.lazy.compactMap { $0 as? UISlider }.first }

    /** Called once the rest of the graph exists. */
    func start() {
        if slider == nil { way = .own }
        read()
        observer = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.read() } }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.read() }
        }
    }

    private func read() {
        let now = way == .own ? graph.player.volume : Double(AVAudioSession.sharedInstance().outputVolume) * 100
        guard now != percent, Date() > heldUntil else { return }
        percent = now
        graph.devices.playerChanged()
    }

    func set(_ wanted: Double) {
        let wanted = min(100, max(0, wanted))
        percent = wanted
        heldUntil = Date().addingTimeInterval(1)
        if tryAgain, UIApplication.shared.applicationState == .active {
            tryAgain = false
            way = .unknown
        }
        if way == .own {
            graph.player.setVolume(wanted)
        } else {
            move(to: wanted)
        }
        graph.devices.playerChanged()
        check?.cancel()
        check = after(1.05) { [weak self] in self?.look(wanted) }
    }

    private func move(to wanted: Double) {
        attach()
        guard let slider else { return }
        slider.setValue(Float(wanted / 100), animated: false)
        slider.sendActions(for: .valueChanged)
    }

    /**
     * It has to be in a window, and there it also keeps iOS from showing its
     * own volume bar for this. It stays as long as someone is at the slider.
     */
    private func attach() {
        removal?.cancel()
        removal = after(3) { [weak self] in self?.view.removeFromSuperview() }
        guard view.window == nil else { return }
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first
        view.alpha = 0.011
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        view.frame.origin = CGPoint(x: -160, y: -20)
        window?.insertSubview(view, at: 0)
    }

    /** Whether the volume followed. iOS only says so while Kultr plays. */
    private func look(_ wanted: Double) {
        if way != .own, graph.player.ownState.isPlaying {
            let now = Double(AVAudioSession.sharedInstance().outputVolume) * 100
            // The iPhone has sixteen steps.
            let hidden = UIApplication.shared.applicationState != .active
            if abs(now - wanted) < 7 {
                if way == .unknown { PlaybackLog.note("The volume follows Kultr's slider") }
                way = .system
                if graph.player.volume < 100 { graph.player.setVolume(100) }
            } else if way == .unknown || hidden {
                PlaybackLog.note("The volume stayed at \(Int(now)) instead of \(Int(wanted)): Kultr's own is used \(hidden ? "until Kultr is open again" : "from now on")")
                way = .own
                tryAgain = hidden
                graph.player.setVolume(wanted)
            }
        }
        heldUntil = .distantPast
        read()
    }
}
