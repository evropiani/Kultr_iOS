#if DEBUG
import Foundation
import SwiftUI
import WidgetKit

/**
 * For CI's simulator screenshots only (Debug builds). With KULTR_DEMO_SERVER
 * set in the environment, Kultr signs in to that server, syncs it once, opens
 * the screen named by KULTR_SCREEN and then drops a marker file in Documents
 * so the script knows when to take the picture. Release builds leave this out.
 */
@MainActor
enum ScreenshotDriver {
    static func start() {
        let env = ProcessInfo.processInfo.environment
        guard let server = env["KULTR_DEMO_SERVER"], !server.isEmpty else { return }
        let screen = env["KULTR_SCREEN"] ?? "home"
        let state = ScreenshotState.shared
        AppGraph.shared.ui.opening = screen == "opening"
        if screen == "opening" { state.openingAt = 0.62 }
        if screen.hasPrefix("signin") {
            state.signIn = (server, env["KULTR_DEMO_USER"] ?? "demo", screen.split(separator: "-").last.map { $0 == "signin" ? "server" : String($0) } ?? "server")
        }
        if screen.hasPrefix("tour") {
            state.showTour = true
            state.tourPage = Int(screen.dropFirst(4)) ?? 0
        }
        Task { @MainActor in
            let graph = AppGraph.shared
            let look: ThemeMode = env["KULTR_LOOK"] == "light" ? .light : .dark
            if graph.settings.settings.theme != look { graph.settings.update { $0.theme = look } }
            if screen == "welcome" || screen == "opening" || state.signIn != nil || state.showTour {
                // The very first launch: nothing signed in yet, so the welcome.
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                mark(screen, "ok")
                return
            }
            graph.ui.finishWelcome()
            if graph.auth.client == nil {
                let input = AuthRepository.LoginInput(
                    serverUrl: server,
                    username: env["KULTR_DEMO_USER"] ?? "demo",
                    password: env["KULTR_DEMO_PASS"] ?? "demo",
                    label: env["KULTR_DEMO_LABEL"] ?? "Navidrome demo",
                    authMode: .token
                )
                if let error = await graph.auth.login(input) {
                    mark(screen, "login failed: \(error)")
                    return
                }
            }
            if await graph.library.syncState().lastCheck == nil {
                _ = await graph.sync.runNow(.full, quiet: true)
            }
            if screen == "connect" {
                mark(screen, await playOnDevice(graph) ?? "ok")
                return
            }
            if screen == "join" {
                mark(screen, await beLinked(graph) ?? "ok")
                return
            }
            if screen == "visit" {
                graph.ui.finishWhatsNew()
                mark(screen, "ok")
                await takeOrders(graph)
                return
            }
            await open(screen, graph)
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            mark(screen, "ok")
        }
    }

    private static func open(_ screen: String, _ graph: AppGraph) async {
        let actions = graph.actions
        let library = graph.library
        switch screen {
        case "library": actions.selectTab(.library)
        case "albums":
            actions.selectTab(.library)
            actions.openLibrary(.albums)
        case "songs":
            actions.selectTab(.home)
            actions.openLibrary(.songs)
        case "search": actions.selectTab(.search)
        case "found":
            // Search with something typed: the field in the bar, results above it.
            actions.selectTab(.search)
            graph.ui.searchQuery = ProcessInfo.processInfo.environment["KULTR_SEARCH"] ?? "love"
        case "settings": actions.selectTab(.settings)
        case "stats": actions.navigate(.stats)
        case "recap":
            await seedListening()
            actions.navigate(.recap)
        case "whatsnew": graph.ui.whatsNew = true
        case "greeting":
            ScreenshotState.shared.holds = true
            graph.ui.greeting = "Mia"
        case "stations": actions.navigate(.stations)
        case "planner": actions.navigate(.planner(60))
        case "updatelog": ScreenshotState.shared.showUpdateLog = true
        case "studio":
            actions.selectTab(.settings)
            try? await Task.sleep(nanoseconds: 500_000_000)
            graph.ui.paths[.settings] = []
            graph.ui.incomingStyle = STUDIO_PRESETS.first { $0.name == "Console" }
        case "command":
            // A command typed into Search: its row sits above the results.
            actions.selectTab(.search)
            graph.ui.searchQuery = "shuffle \(ProcessInfo.processInfo.environment["KULTR_SEARCH"] ?? "love")"
        case "crates", "crate":
            // A crate of the newest albums, with a note and a tag on the first, so the pages have something in them.
            if graph.crates.all.isEmpty {
                var crate = Crate(name: "Late nights")
                let newest = await library.recentlyAdded(4)
                for album in newest { crate.toggle(album: album.id) }
                graph.crates.save(crate)
                if let first = newest.first {
                    graph.crates.setAnnotation(Annotation.albumKey(first.id), Annotation(note: "Track 4 is the one. Best loud.", tags: ["late night", "headphones"]))
                }
            }
            if screen == "crate", let crate = graph.crates.all.first {
                actions.openCrate(crate.id)
            } else {
                actions.selectTab(.library)
                actions.openLibrary(.crates)
            }
        case "playlist":
            // The shortest playlist with songs in it, so its suggestions show without scrolling.
            let playlists = await library.playlists().filter { ($0.songCount ?? 0) > 0 }
            if let playlist = playlists.min(by: { ($0.songCount ?? 0) < ($1.songCount ?? 0) }) {
                ScreenshotState.shared.suggestAnyway = true
                actions.openPlaylist(playlist.id)
            }
        case "sync": actions.navigate(.sync)
        case "downloads": actions.openDownloads(.now)
        case "album":
            if let album = await library.recentlyAdded(1).first { actions.openAlbum(album.id) }
        case "artist":
            let artists = await library.artists()
            if let artist = artists.first(where: { ($0.albumCount ?? 0) > 1 }) ?? artists.first {
                actions.openArtist(artist.id)
            }
        case "widget":
            // The widget's faces, drawn by the app, with what is playing.
            if let album = await library.recentlyAdded(3).last {
                actions.play(await library.songsOfAlbumNow(album.id))
                try? await Task.sleep(nanoseconds: 4_000_000_000)
            }
            ScreenshotState.shared.showWidgets = true
        case "widget-large":
            // The large and extra-large faces, with the album's other songs up next.
            if let album = await library.recentlyAdded(3).last {
                actions.play(await library.songsOfAlbumNow(album.id))
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
            ScreenshotState.shared.showLargeWidgets = true
        case "player", "mini":
            if let album = await library.recentlyAdded(3).last {
                let songs = await library.songsOfAlbumNow(album.id)
                actions.play(songs)
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if screen != "mini" { actions.openPlayer() }
            }
        default:
            actions.selectTab(.home)
        }
    }

    /**
     * Konnekt, both ways, with the pretend laptop in .github/e2e/peer.mjs:
     * lets it in, is controlled by it, then controls it and takes the music
     * back. Says what went wrong, or nil. The laptop checks what it hears.
     */
    private static func playOnDevice(_ graph: AppGraph) async -> String? {
        let devices = graph.devices
        let player = graph.player
        devices.setEnabled(true)
        guard await wait(30, { devices.phase == .ready }) else { return "not connected: \(devices.phase)" }
        guard await wait(60, { !devices.requests.isEmpty }), let request = devices.requests.first else { return "nobody asked" }
        await picture("ask")
        devices.answer(request.q, allow: true)
        guard await wait(20, { devices.devices.contains { $0.id == request.device } }) else { return "the laptop didn't come in" }

        // Being controlled: the laptop turns the volume down, and up again when it is done.
        guard await wait(120, { graph.volume.percent == 40 }), await wait(60, { graph.volume.percent == 100 }) else { return "the laptop didn't finish" }
        guard player.ownState.isPlaying, player.ownState.queue.count == 5 else { return "not playing what the laptop asked for" }

        // Controlling.
        devices.sheetOpen = true
        await picture("sheet")
        devices.sheetOpen = false
        devices.playOn(request.device)
        guard await wait(20, { devices.controlling == request.device && player.state.isPlaying }) else { return "the music didn't move" }
        guard !player.ownState.isActive else { return "still playing here as well" }
        guard player.state.queue.map(\.song.id) == ["s1", "s2", "s3", "s5", "s4"], player.state.index == 2 else {
            return "wrong queue: \(player.state.queue.map(\.song.id)) at \(player.state.index)"
        }
        graph.actions.openPlayer()
        await picture("player")
        player.pause()
        guard await wait(10, { !player.state.isActive }) else { return "didn't pause" }
        player.toggle()
        guard await wait(10, { player.state.isPlaying }) else { return "didn't play" }
        player.next()
        guard await wait(10, { player.state.index == 3 }) else { return "didn't skip" }
        player.seekTo(30_000)
        guard await wait(10, { player.positionMs() >= 30_000 && player.positionMs() < 40_000 }) else { return "didn't jump: \(player.positionMs())" }
        devices.setVolumeShown(55)
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        player.remove(4)
        guard await wait(10, { player.state.queue.count == 4 }) else { return "didn't remove a song" }
        graph.actions.closePlayer()
        player.play(await graph.library.songsOfAlbumNow("al2"), startIndex: 2)
        guard await wait(10, { player.state.current?.id == "s9" && player.state.queue.count == 6 }) else {
            return "didn't start other music: \(player.state.queue.map(\.song.id))"
        }
        await picture("mini")
        ScreenshotState.shared.showDevicesSettings = true
        await picture("settings")
        ScreenshotState.shared.showDevicesSettings = false

        // And back.
        devices.playHere()
        guard await wait(20, { devices.controlling == nil && player.state.isPlaying && player.state.current?.id == "s9" }) else {
            return "the music didn't come back"
        }
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        return nil
    }

    private static func wait(_ seconds: Double, _ check: () -> Bool) async -> Bool {
        for _ in 0..<Int(seconds * 10) {
            if check() { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return check()
    }

    /** Drops a marker and stays on this screen until the script has its picture. */
    private static func picture(_ name: String) async {
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        mark("connect-\(name)", "ok")
        _ = await wait(90) { !marked("connect-\(name)") }
    }

    /** Being linked by a device that is there already (.github/e2e/host.mjs), which also tries to cheat. */
    private static func beLinked(_ graph: AppGraph) async -> String? {
        let devices = graph.devices
        devices.setEnabled(true)
        devices.sheetOpen = true
        guard await wait(60, { devices.number != nil }), devices.phase == .asking else { return "no number: \(devices.phase)" }
        let number = devices.number
        await picture("asking")
        guard await wait(60, { devices.phase == .confirming }) else { return "not let in: \(devices.phase)" }
        guard devices.number == number else { return "the number changed" }
        await picture("confirm")
        guard devices.phase == .confirming, devices.devices.isEmpty else { return "linked without being asked" }
        devices.confirmLink(true)
        guard await wait(30, { devices.phase == .ready && devices.devices.first?.name == "Desk" }) else { return "not linked: \(devices.phase)" }
        await picture("linked")
        return nil
    }

    /**
     * Shared devices: .github/e2e/visit.mjs checks both sides, and this only
     * does what it is told, by files named kultr-order-<number>.
     */
    private static func takeOrders(_ graph: AppGraph) async {
        guard let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        var number = 1
        while !Task.isCancelled {
            let file = folder.appendingPathComponent("kultr-order-\(number)")
            guard let text = try? String(contentsOf: file, encoding: .utf8) else {
                try? await Task.sleep(nanoseconds: 50_000_000)
                continue
            }
            try? FileManager.default.removeItem(at: file)
            let parts = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            let wrong = await obey(parts[0], parts.count > 1 ? parts[1] : "", graph)
            mark("answer-\(number)", wrong ?? look(graph))
            number += 1
        }
    }

    /** One order. Says what went wrong, or nil. */
    private static func obey(_ order: String, _ with: String, _ graph: AppGraph) async -> String? {
        let devices = graph.devices
        switch order {
        case "look": break
        case "enter":
            guard let code = ConnectCrypto.readCode(with) else { return "not a code: \(with)" }
            if code.kind == .login {
                devices.openCodeEntry(ConnectCrypto.showCode(code.code))
            } else {
                devices.typedCode = nil
            }
            devices.enter(code)
        case "code": devices.showVisitCode()
        case "off": devices.setEnabled(false)
        case "sheet": if with == "open" { devices.sheetOpen = true } else { devices.closeSheet() }
        case "player": if with == "open" { graph.actions.openPlayer() } else { graph.actions.closePlayer() }
        case "pick", "disconnect":
            guard let visit = devices.visits.shown.first else { return "no shared device" }
            if order == "disconnect" {
                devices.disconnect(visit.id)
            } else {
                guard let device = devices.devices.first(where: { $0.visit == visit.id }) else { return "it isn't there" }
                devices.playOn(device.id)
            }
        case "here": devices.playHere()
        case "volume": devices.setVolumeShown(Double(with) ?? 0)
        case "play": graph.player.play(await graph.library.songsOfAlbumNow(with), startIndex: 0)
        case "next": graph.player.next()
        case "toggle": graph.player.toggle()
        case "signout": graph.auth.signOut()
        // On a phone that is signed out: the sign-in card with a code on it.
        case "signin": ScreenshotState.shared.signIn = ("", "", "code")
        case "signin-again":
            ScreenshotState.shared.signIn = ("", "", "server")
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            ScreenshotState.shared.signIn = ("", "", "code")
        // To a new device that shows one.
        case "yes", "no":
            guard devices.logins.found != nil, let login = graph.auth.ownLogin else { return "no new device" }
            if order == "no" {
                devices.closeSheet()
            } else {
                let given = await devices.logins.give(login)
                devices.closeSheet()
                if given != .signedIn { return "it didn't sign in: \(given)" }
            }
        default: return "no such order: \(order)"
        }
        return nil
    }

    /** What the iPhone does right now. */
    private static func look(_ graph: AppGraph) -> String {
        let devices = graph.devices
        let shown = graph.player.state
        let own = graph.player.ownState
        var out: [String: Any] = [
            "on": devices.enabled,
            "visits": devices.visits.all.map { ["name": $0.peer.name, "here": $0.connection != nil, "serving": $0.serving] as [String: Any] },
            "phone": Int(graph.volume.percent.rounded()),
            "system": graph.volume.isSystem,
            "playing": shown.isPlaying,
            "at": Int(graph.player.positionMs()),
            "own": ["playing": own.isPlaying ? "PLAYING" : own.isActive ? "LOADING" : "PAUSED", "id": own.current?.id ?? ""],
        ]
        if let typed = devices.typedCode { out["typed"] = typed }
        if let code = devices.visits.code ?? devices.logins.code { out["code"] = ConnectCrypto.showCode(code) }
        if let new = devices.logins.found { out["new"] = new.name }
        if let from = devices.logins.from { out["from"] = from }
        if let over = devices.logins.over { out["over"] = "\(over)" }
        if let name = graph.ui.greeting { out["greeting"] = name }
        out["server"] = graph.auth.active?.serverUrl ?? ""
        if let controlling = devices.controlling { out["controlling"] = controlling }
        if let volume = devices.volume { out["volume"] = volume }
        if let title = shown.current?.title { out["title"] = title }
        guard let data = try? JSONSerialization.data(withJSONObject: out) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    /**
     * Made-up plays on this phone, this month and last, so the recap has
     * something to show. Marked as sent, so none of it reaches the demo server.
     */
    private static func seedListening() async {
        let library = AppGraph.shared.library
        guard let db = library.db, db.recentHistory(1).isEmpty else { return }
        let songs = await library.randomSongs(30)
        let calendar = Calendar.current
        let now = Format.nowMs()
        guard let start = calendar.dateInterval(of: .month, for: Date())?.start else { return }
        let monthStart = Int64(start.timeIntervalSince1970 * 1000)
        let span = max(3_600_000, now - monthStart - 60_000)
        var plays: [(String, Int, Int64)] = []
        for (rank, song) in songs.enumerated() {
            for _ in 0..<max(1, 6 - rank / 4) { plays.append((song.id, song.duration ?? 200, 0)) }
        }
        for (i, play) in plays.enumerated() {
            let at = monthStart + span * Int64(i) / Int64(max(1, plays.count))
            _ = try? db.insertHistory(HistoryEntry(songId: play.0, playedAt: at, seconds: play.1, completed: true, source: "screenshot", submitted: true))
        }
        for (i, song) in songs.prefix(12).enumerated() {
            let at = monthStart - Int64(i + 1) * 86_400_000
            _ = try? db.insertHistory(HistoryEntry(songId: song.id, playedAt: at, seconds: song.duration ?? 200, completed: true, source: "screenshot", submitted: true))
        }
    }

    private static func markFile(_ screen: String) -> URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent("kultr-ready-\(screen)")
    }

    private static func mark(_ screen: String, _ note: String) {
        guard let file = markFile(screen) else { return }
        try? note.write(to: file, atomically: true, encoding: .utf8)
    }

    /** The script takes a marker away once it has its picture. */
    private static func marked(_ screen: String) -> Bool {
        markFile(screen).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }
}


@MainActor
@Observable
final class ScreenshotState {
    static let shared = ScreenshotState()
    var showWidgets = false
    var showLargeWidgets = false
    var showUpdateLog = false
    var showDevicesSettings = false
    /** How much of the opening's line is drawn, for a picture of it. */
    var openingAt: CGFloat?
    /** How far the sign-in card has got: `server`, `user`, `password` or `code`. */
    var signIn: (url: String, user: String, step: String)?
    var showTour = false
    var tourPage = 0
    /** Things that go by themselves stay for the picture. */
    var holds = false
    /** Suggestions under a playlist the demo account cannot change, so the screenshot shows them. */
    var suggestAnyway = false
}

/** The large widget as an iPhone shows it, and the extra-large one as an iPad would, scaled to fit. */
struct LargeWidgetPreviewScreen: View {
    var body: some View {
        let bridge = WidgetBridge.shared
        ZStack {
            Color(red: 0.16, green: 0.14, blue: 0.12)
                .ignoresSafeArea()
            VStack(spacing: 26) {
                face(.systemLarge, CGSize(width: 364, height: 382), bridge)
                face(.systemExtraLarge, CGSize(width: 715, height: 354), bridge)
                    .scaleEffect(364 / 715)
                    .frame(width: 364, height: 354 * 364 / 715)
            }
            .padding(.top, 30)
        }
    }

    private func face(_ family: WidgetFamily, _ size: CGSize, _ bridge: WidgetBridge) -> some View {
        NowPlayingWidgetView(family: family, snapshot: bridge.snapshot, artwork: bridge.artwork, queueArtwork: bridge.queueArtwork)
            .padding(16)
            .frame(width: size.width, height: size.height)
            .background { NowPlayingWidgetBackground() }
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
    }
}

/** The widget's faces as the home screen and lock screen would show them, for CI's screenshots. */
struct WidgetPreviewScreen: View {
    var body: some View {
        let bridge = WidgetBridge.shared
        ZStack {
            Color(red: 0.16, green: 0.14, blue: 0.12)
                .ignoresSafeArea()
            VStack(spacing: 22) {
                home(.systemMedium, width: 364, bridge)
                HStack(spacing: 24) {
                    home(.systemSmall, width: 170, bridge)
                    VStack(spacing: 14) {
                        NowPlayingWidgetView(family: .accessoryRectangular, snapshot: bridge.snapshot, artwork: nil)
                            .frame(width: 160, height: 72)
                        NowPlayingWidgetView(family: .accessoryCircular, snapshot: bridge.snapshot, artwork: nil)
                            .frame(width: 72, height: 72)
                    }
                    .foregroundStyle(.white)
                    .frame(width: 170)
                }
                home(.systemSmall, width: 170, nil)
            }
            .padding(.top, 40)
        }
    }

    private func home(_ family: WidgetFamily, width: CGFloat, _ bridge: WidgetBridge?) -> some View {
        NowPlayingWidgetView(family: family, snapshot: bridge?.snapshot, artwork: bridge?.artwork)
            .padding(14)
            .frame(width: width, height: 170)
            .background { NowPlayingWidgetBackground() }
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
    }
}
#endif
