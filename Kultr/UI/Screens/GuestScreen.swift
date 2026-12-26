import SwiftUI

/** What there is to see on an iPhone that has no music of its own and is connected with a code. */
struct GuestScreen: View {
    @Environment(\.kultr) private var theme
    let onSignIn: () -> Void

    var body: some View {
        let graph = AppGraph.shared
        let c = theme.colors
        let song = graph.player.state.current
        let connected = "Connected with " + graph.devices.visits.shown.map(\.peer.name).joined(separator: ", ")
        GeometryReader { screen in
            ScrollView {
                VStack(spacing: 0) {
                    if let song {
                        ArtworkFill(coverId: song.artworkId, radius: theme.radii.xl, pixels: 800)
                            .frame(maxWidth: 360)
                        VStack(spacing: 4) {
                            Text(song.title)
                                .font(KFont.headlineSmall.weight(.semibold))
                                .foregroundStyle(c.ink)
                            Text([song.artist, song.album].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(KFont.bodyLarge)
                                .foregroundStyle(c.ink2)
                            Text(connected)
                                .font(KFont.bodySmall)
                                .foregroundStyle(c.ink3)
                                .padding(.top, 4)
                        }
                        .padding(.top, 24)
                        buttons.padding(.top, 20)
                    } else {
                        Image(systemName: "laptopcomputer.and.iphone")
                            .font(.system(size: 52, weight: .medium))
                            .foregroundStyle(c.accent)
                        Text(connected)
                            .font(KFont.headlineSmall.weight(.semibold))
                            .foregroundStyle(c.ink)
                            .padding(.top, 20)
                        Text("Pick this device under Konnekt over there, and the music plays here. Keep Kultr open.")
                            .font(KFont.bodyLarge)
                            .foregroundStyle(c.ink2)
                            .frame(maxWidth: 420)
                            .padding(.top, 10)
                    }
                    HStack(spacing: 10) {
                        Pill("Konnekt", icon: "laptopcomputer.and.iphone", accent: true) { graph.devices.sheetOpen = true }
                        Pill("Sign in to a server", icon: "server.rack", action: onSignIn)
                    }
                    .padding(.top, 28)
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
                .padding(.vertical, 32)
                // In the middle, or scrolling where the text is large.
                .frame(maxWidth: .infinity, minHeight: screen.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background { ArtworkBackdrop(coverId: song?.artworkId) }
    }

    private var buttons: some View {
        let player = AppGraph.shared.player
        let playing = player.state.isActive
        return HStack(spacing: 28) {
            IconButton(icon: "backward.fill", size: 26, label: "Previous") { player.previous() }
            IconButton(icon: playing ? "pause.fill" : "play.fill", size: 40, label: playing ? "Pause" : "Play") {
                Haptics.tap()
                player.toggle()
            }
            IconButton(icon: "forward.fill", size: 26, label: "Next") { player.next() }
        }
    }
}
