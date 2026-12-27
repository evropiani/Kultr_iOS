import Foundation
import UIKit

/**
 * The app's object graph. Built once and reached through [AppGraph.shared]
 * from the player, background tasks and the interface.
 */
@MainActor
final class AppGraph {
    static let shared = AppGraph()

    let settings = SettingsStore()
    let messages = UiMessages()
    let network = NetworkMonitor()
    let auth = AuthRepository()
    let ui = AppUI()
    let local = LocalLibrary()
    let updates = UpdateChecker()
    let awake = StayAwake()
    // Lazy only so they can be handed `self`; all of them are created in init.
    private(set) lazy var library = LibraryRepository(graph: self)
    private(set) lazy var scrobbles = Scrobbles(graph: self)
    private(set) lazy var sync = SyncManager(graph: self)
    private(set) lazy var offline = OfflineManager(graph: self)
    private(set) lazy var analysis = AnalysisManager(graph: self)
    private(set) lazy var player = PlayerController(graph: self)
    private(set) lazy var actions = AppActions(graph: self)
    private(set) lazy var stations = StationLibrary(graph: self)
    private(set) lazy var crates = CrateLibrary(graph: self)
    private(set) lazy var editing = EditingCenter(graph: self)
    private(set) lazy var devices = DeviceCenter(graph: self)
    private(set) lazy var volume = PhoneVolume(graph: self)

    private init() {
        _ = (library, scrobbles, sync, offline, analysis, player, actions, stations, crates, editing, devices, volume)

        library.activate(auth.active?.id)
        auth.observeActive { [unowned self] profile in
            self.library.activate(profile?.id)
            self.offline.reload()
            // A different server has a different library: close every open page.
            self.ui.paths = [:]
        }
        if !auth.profiles.isEmpty && !ui.welcomed { ui.finishWelcome() }
        ui.opening = !settings.settings.reduceMotion && !UIAccessibility.isReduceMotionEnabled
        offline.start()
        player.start()
        sync.onAppStart()
        editing.start()
        devices.start()
        volume.start()
    }

    /** Close and delete everything stored for a server that has been forgotten. */
    func deleteDataFor(_ profileId: String) {
        library.deleteDataFor(profileId)
        offline.deleteDataFor(profileId)
        devices.forget(profileId)
        if profileId == LocalLibrary.profileId { local.forgetAll() }
    }

    /** Whether the library in use is the music on the phone, not a server. */
    var isLocal: Bool { auth.isLocal }

    func clearMediaCache() {
        StreamCache.shared.clear()
    }
}
