import AVFoundation
import SwiftUI
import UIKit

@main
struct KultrApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            RootView()
                // A Kultr Studio style someone shared, or a code for Konnekt: shown first, used only if you choose to.
                .onOpenURL { url in
                    // Whoever comes for something wants to see that.
                    AppGraph.shared.ui.opening = false
                    if let host = url.host()?.lowercased(), host == "konnekt" || host == "login" {
                        AppGraph.shared.devices.openCodeEntry(ConnectCrypto.readCode(url.absoluteString).map { ConnectCrypto.showCode($0.code) } ?? "")
                        return
                    }
                    guard let style = StudioStyle.read(url.absoluteString) else { return }
                    let graph = AppGraph.shared
                    guard graph.ui.playerOpen else {
                        // At once: iOS can hand over the link before it says the app is
                        // back, and `cameBack()` leaves the player closed for a style.
                        graph.ui.incomingStyle = style
                        return
                    }
                    graph.actions.closePlayer()
                    Task { @MainActor in
                        // Its page can only come up once the player is down.
                        try? await Task.sleep(nanoseconds: 700_000_000)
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
