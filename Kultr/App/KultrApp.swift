import AVFoundation
import SwiftUI
import UIKit

@main
struct KultrApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            RootView()
                // A Kultr Studio style someone shared: shown first, used only if you choose to.
                .onOpenURL { url in
                    guard let style = StudioStyle.read(url.absoluteString) else { return }
                    let graph = AppGraph.shared
                    let playerWasOpen = graph.ui.playerOpen
                    graph.actions.closePlayer()
                    Task { @MainActor in
                        // Its page can only come up once the player is down.
                        if playerWasOpen { try? await Task.sleep(nanoseconds: 700_000_000) }
                        graph.ui.incomingStyle = style
                    }
                }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Background tasks have to be registered before launch finishes.
        SyncManager.registerBackgroundTask()
        PlaybackLog.shared.start(application)
        _ = AppGraph.shared
        application.beginReceivingRemoteControlEvents()
        #if DEBUG
        ScreenshotDriver.start()
        #endif
        return true
    }
}
