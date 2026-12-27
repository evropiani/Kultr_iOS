import SwiftUI
import UIKit

/**
 * The root of the interface: the theme (tinted by what is playing), then the
 * sign-in screen without a server, or the tabs, the mini player and the
 * full-screen player on top.
 */
struct RootView: View {
    @Environment(\.colorScheme) private var systemScheme
    @State private var accent: UInt32 = 0xFF7A3D

    var body: some View {
        let settings = AppGraph.shared.settings.settings
        let dark: Bool = {
            switch settings.theme {
            case .dark: return true
            case .light: return false
            case .system: return systemScheme == .dark
            }
        }()
        let theme = KultrTheme(
            colors: .make(dark: dark, accent: accent, settings: settings),
            radii: .of(settings.corners),
            settings: settings
        )
        let coverId = AppGraph.shared.player.state.current?.artworkId
        let ui = AppGraph.shared.ui
        AppContent()
            .announcements(app: "Kultr", style: AnnouncementStyle(
                card: theme.colors.elevated, ink: theme.colors.ink, ink2: theme.colors.ink2,
                accent: theme.colors.accent, onAccent: theme.colors.onAccent, radius: theme.radii.lg
            ))
            .overlay {
                if let name = ui.greeting {
                    Greeting(name: name) { withAnimation(.easeInOut(duration: 0.35)) { ui.greeting = nil } }
                        .ignoresSafeArea(.keyboard)
                        .transition(.opacity)
                }
            }
            .overlay {
                if ui.opening { Opening { ui.opening = false } }
            }
            .environment(\.kultr, theme)
            .preferredColorScheme(settings.theme == .system ? nil : (dark ? .dark : .light))
            .tint(theme.colors.accent)
            .task(id: AccentKey(coverId: coverId, mode: settings.accentMode, accent: settings.accent, blend: settings.accentBlend)) {
                let next = await Self.resolveAccent(coverId: coverId, settings: settings)
                withAnimation(.easeInOut(duration: settings.reduceMotion ? 0 : 0.9)) { accent = next }
            }
    }

    private struct AccentKey: Hashable {
        let coverId: String?
        let mode: AccentMode
        let accent: String
        let blend: Int
    }

    /**
     * The accent the whole interface is tinted with: taken from the artwork of
     * what is playing (optionally blended with the chosen colour), or fixed.
     */
    @MainActor
    private static func resolveAccent(coverId: String?, settings: Settings) async -> UInt32 {
        let chosen = ArtworkColor.parseHex(settings.accent) ?? 0xFFFF_7A3D
        guard settings.accentMode == .artwork, let url = artworkUrl(coverId, 96),
              let sampled = await ImageLoader.shared.dominantColor(url)
        else { return chosen }
        let blend = min(100, max(0, settings.accentBlend))
        return blend == 0 ? sampled : ArtworkColor.mix(sampled, chosen, Double(blend) / 100)
    }
}

private struct AppContent: View {
    @Environment(\.kultr) private var theme
    /** Connected with somebody's code, and on the way to a library of their own. */
    @State private var leaving = false

    var body: some View {
        let auth = AppGraph.shared.auth
        let ui = AppGraph.shared.ui
        if ui.welcomed, let profile = auth.active {
            if auth.client == nil && !profile.isLocal {
                LoginScreen(prefillUrl: profile.serverUrl, prefillUser: profile.username, prefillLabel: profile.label, onCancel: { auth.signOut() })
            } else {
                ZStack {
                    MainUI()
                    if let request = ui.login {
                        LoginScreen(
                            title: request.url.isEmpty ? "Add a server" : "Sign in to Kultr",
                            prefillUrl: request.url,
                            prefillUser: request.user,
                            prefillLabel: request.label,
                            onCancel: { ui.login = nil },
                            onDone: { ui.login = nil }
                        )
                        .background { PlainBackdrop() }
                        .transition(.move(edge: .bottom))
                        .zIndex(10)
                    }
                }
            }
        } else {
            signedOut
        }
    }

    /** The first start, signed out of everything, or connected with somebody's code: that needs no library here. */
    private var signedOut: some View {
        let ui = AppGraph.shared.ui
        let visiting = !AppGraph.shared.devices.visits.shown.isEmpty
        return Group {
            if visiting && !leaving {
                GuestScreen { leaving = true }
            } else {
                WelcomeFlow(returning: ui.welcomed, onLeave: visiting ? { leaving = false } : nil) {
                    leaving = false
                    ui.finishWelcome()
                }
                .id(ui.welcomed)
            }
        }
        .animation(theme.ease, value: visiting && !leaving)
        .overlay(alignment: .top) { ToastLayer() }
        .animation(theme.ease, value: AppGraph.shared.messages.current)
        .modifier(KonnektSheet(active: true))
    }
}
