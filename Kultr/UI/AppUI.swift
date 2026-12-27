import Foundation
import Observation
import SwiftUI
import UIKit

/** The sections of the Library, in the order its list shows them. */
enum LibraryTab: String, CaseIterable, Hashable {
    case playlists, crates, artists, albums, songs, genres, tags, favourites, downloads, radio

    var label: String { rawValue.capitalized }

    var icon: String {
        switch self {
        case .playlists: return "music.note.list"
        case .crates: return "shippingbox"
        case .tags: return "tag"
        case .artists: return "music.mic"
        case .albums: return "square.stack"
        case .songs: return "music.note"
        case .genres: return "guitars"
        case .favourites: return "heart"
        case .downloads: return "arrow.down.circle"
        case .radio: return "dot.radiowaves.left.and.right"
        }
    }
}

extension LibraryTab {
    /** The pages of the Library: without radio and downloads for the music on the phone. */
    @MainActor
    static var shown: [LibraryTab] {
        let graph = AppGraph.shared
        // Tags only once you have given something one.
        let tagged = graph.settings.current.annotations.values.contains { !$0.tags.isEmpty }
        return allCases.filter { tab in
            if tab == .tags && !tagged { return false }
            return !graph.isLocal || (tab != .radio && tab != .downloads)
        }
    }
}

enum DownloadsPage: String, CaseIterable, Hashable {
    case now, offline

    var label: String { self == .now ? "Downloading" : "On this phone" }
}

/** The tabs. Search is last: iOS 26 shows it as its own round button beside the bar. */
enum MainTab: String, CaseIterable, Hashable {
    case home, library, settings, search

    var label: String { rawValue.capitalized }

    var icon: String {
        switch self {
        case .home: return "house.fill"
        case .library: return "square.stack.fill"
        case .search: return "magnifyingglass"
        case .settings: return "gearshape.fill"
        }
    }
}

enum Route: Hashable {
    case library(LibraryTab)
    case album(String)
    case artist(String)
    case playlist(String)
    case genre(String)
    case sync
    case stats
    case recap
    case stations
    case crate(String)
    case tag(String)
    case planner(Int?)
    case downloads(DownloadsPage)
}

/** Where the sign-in screen should start when it is opened over the app. */
struct LoginRequest: Equatable {
    var url = ""
    var user = ""
    var label = ""
}

/** Navigation and the dialogs any screen can ask for; the root view shows them. */
@MainActor
@Observable
final class AppUI {
    var tab: MainTab = .home
    /** Each tab keeps its own stack of pages, like any iOS app. */
    var paths: [MainTab: [Route]] = [:]
    var playerOpen = false
    /** The K drawing itself, once on a fresh start. */
    var opening = false
    /** Who just signed in, while Kultr says welcome. */
    var greeting: String?
    /**
     * Hearts as you last set them, by id, until the library has caught up. A
     * heart shows this first, so tapping it again always undoes the last tap,
     * even on a copy of the track that was drawn before the first one.
     */
    var starOverrides: [String: Bool] = [:]

    func isStarred(_ id: String, _ stored: Bool) -> Bool { starOverrides[id] ?? stored }
    func isStarred(_ song: Song) -> Bool { isStarred(song.id, song.isStarred) }
    func isStarred(_ album: Album) -> Bool { isStarred(album.id, album.isStarred) }
    func isStarred(_ artist: Artist) -> Bool { isStarred(artist.id, artist.isStarred) }

    /** Whether the welcome has been seen. Anyone with a library from before it existed has seen enough already. */
    private(set) var welcomed = UserDefaults.standard.bool(forKey: "ui.welcomed")

    func finishWelcome() {
        UserDefaults.standard.set(true, forKey: "ui.welcomed")
        // Someone new has nothing to compare this version with.
        UserDefaults.standard.set(appVersion, forKey: Self.whatsNewKey)
        welcomed = true
    }

    private static let whatsNewKey = "ui.whatsNewSeen"

    /** The version that ran before this one, read before this launch writes over it. */
    private static let previousVersion: String? = {
        let previous = UserDefaults.standard.string(forKey: "ui.lastVersion")
        UserDefaults.standard.set(appVersion, forKey: "ui.lastVersion")
        return previous
    }()

    /**
     * The version whose news this person has seen: as recorded, or the last
     * one that ran, or, for an update from a version that recorded neither,
     * 1.4.0 (or 1.3.9 when their settings date from before 1.4.0's look).
     */
    var whatsNewSeen: String? {
        if let seen = UserDefaults.standard.string(forKey: Self.whatsNewKey) { return seen }
        if let previous = Self.previousVersion, previous != appVersion { return previous }
        guard welcomed else { return nil }
        return UserDefaults.standard.bool(forKey: "ui.cameFromBeforeCream") ? "1.3.9" : "1.4.0"
    }

    /** What's new: open on the first start after an update, with everything since the version last seen. */
    var whatsNew = false

    /** Waits until the opening and the welcome are over: a page that opens now would come up over them. */
    func settled() async {
        while (opening || greeting != nil) && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    func checkWhatsNew() {
        _ = Self.previousVersion
        let seen = whatsNewSeen
        guard welcomed, seen != appVersion else { return }
        if WhatsNew.pages(since: seen).isEmpty {
            UserDefaults.standard.set(appVersion, forKey: Self.whatsNewKey)
        } else {
            whatsNew = true
        }
    }

    func finishWhatsNew() {
        UserDefaults.standard.set(appVersion, forKey: Self.whatsNewKey)
        whatsNew = false
    }

    /** What is typed in the search field, kept while you look at other tabs. */
    var searchQuery = ""
    var login: LoginRequest?
    var addToPlaylist: [Song]?
    var rate: Song?
    var sleepTimer = false
    /** What is being put in a crate, while the crate list is open. */
    var addToCrate: CrateItem?
    /** A Kultr Studio style opened from a link, waiting for a yes or no. */
    var incomingStyle: StudioStyle?
    /** The new version being looked at, on the update page. */
    var update: AppRelease?

    /** The pages open on top of the current tab's start page. */
    var path: [Route] {
        get { paths[tab] ?? [] }
        set { paths[tab] = newValue }
    }

    /** The Downloads page shows everything the floating download strip would. */
    var onDownloadsPage: Bool {
        if case .downloads = path.last { return true }
        return false
    }
}

/**
 * Everything a screen can ask the app to do: navigate, play, change the
 * library. Screens reach it as `graph.actions`.
 */
@MainActor
final class AppActions {
    private unowned let graph: AppGraph

    init(graph: AppGraph) {
        self.graph = graph
    }

    private var ui: AppUI { graph.ui }
    private var player: PlayerController { graph.player }
    private var messages: UiMessages { graph.messages }

    // --------------------------------------------------------- navigation --

    func navigate(_ route: Route) {
        if ui.playerOpen { closePlayer() }
        // Search is for finding things; what it finds opens there too.
        if ui.path.last == route { return }
        ui.path.append(route)
    }

    func back() {
        if !ui.path.isEmpty { ui.path.removeLast() }
    }

    func openPlayer() {
        withAnimation(.easeOut(duration: 0.32)) { ui.playerOpen = true }
    }

    func closePlayer() {
        withAnimation(.easeIn(duration: 0.26)) { ui.playerOpen = false }
    }

    /**
     * Back in Kultr while music plays: the full player, so a tap on the song
     * on the Lock Screen or in the Dynamic Island lands there. iOS opens the
     * app for such a tap but doesn't say so, hence on every return. Anything
     * open on top (a dialog, a song being edited, a shared style that was just
     * opened) stays as it is.
     */
    func cameBack() {
        guard graph.settings.settings.playerOnReturn, !ui.playerOpen, ui.incomingStyle == nil, !graph.devices.sheetOpen,
              graph.player.state.isActive, graph.devices.controlling == nil
        else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard scenes.flatMap(\.windows).allSatisfy({ $0.rootViewController?.presentedViewController == nil }) else { return }
        var still = Transaction()
        still.disablesAnimations = true
        ui.opening = false
        withTransaction(still) { ui.playerOpen = true }
    }

    /** Switch tabs; choosing the tab you are on goes back to its start page. */
    func selectTab(_ tab: MainTab) {
        if ui.tab == tab {
            ui.paths[tab] = []
        } else {
            ui.tab = tab
        }
    }

    func openAlbum(_ id: String?) {
        if let id, !id.isEmpty { navigate(.album(id)) }
    }

    func openArtist(_ id: String?) {
        if let id, !id.isEmpty { navigate(.artist(id)) }
    }

    func openPlaylist(_ id: String) { navigate(.playlist(id)) }
    func openGenre(_ name: String) { navigate(.genre(name)) }
    func openLibrary(_ tab: LibraryTab) { navigate(.library(tab)) }
    func openCrate(_ id: String) { navigate(.crate(id)) }
    func openTag(_ tag: String) { navigate(.tag(tag)) }

    func addToCrate(_ item: CrateItem) {
        if case .songs(let songs) = item, songs.isEmpty { return }
        ui.addToCrate = item
    }
    func openDownloads(_ page: DownloadsPage = .now) { navigate(.downloads(page)) }

    // ------------------------------------------------------------ playing --

    func play(_ songs: [Song], _ startIndex: Int = 0) {
        player.play(songs, startIndex: startIndex, shuffle: false)
    }

    /** Play from [index] of a (possibly huge) list without sending the whole library to the player. */
    func playWindow(_ songs: [Song], _ index: Int) {
        let from = max(0, index - 200)
        let to = min(songs.count, index + 800)
        play(Array(songs[from..<to]), index - from)
    }

    func shuffle(_ songs: [Song]) {
        if songs.isEmpty { return }
        player.play(songs.shuffled(), startIndex: 0, shuffle: true)
    }

    func playNext(_ songs: [Song]) { player.playNext(songs) }
    func enqueue(_ songs: [Song]) { player.enqueue(songs) }

    func addToPlaylist(_ songs: [Song]) {
        if !songs.isEmpty { ui.addToPlaylist = songs }
    }

    func rate(_ song: Song) {
        ui.rate = song
    }

    // ------------------------------------------------------------ library --

    private func report(_ error: String?, _ success: String? = nil) {
        if let error {
            messages.error(error)
        } else if let success {
            messages.show(success, .success)
        }
    }

    /** Hearts change the moment they are tapped; if the server says no, they go back. */
    private func star(_ ids: [String], _ starred: Bool, _ send: @escaping () async -> String?, success: String?) {
        let before = ids.map { ui.starOverrides[$0] }
        for id in ids { ui.starOverrides[id] = starred }
        Haptics.tap()
        Task {
            let error = await send()
            if error != nil {
                for (id, old) in zip(ids, before) where ui.starOverrides[id] == starred { ui.starOverrides[id] = old }
            }
            report(error, success)
        }
    }

    func setFavourite(_ song: Song, _ starred: Bool) {
        star([song.id], starred, { await self.graph.library.setStarred(song, starred) }, success: starred ? "Added to favourites" : nil)
    }

    func setFavourite(_ songs: [Song], _ starred: Bool) {
        star(
            songs.map { $0.id },
            starred,
            { await self.graph.library.setStarred(songs, starred) },
            success: starred ? "Added \(songs.count) to favourites" : "Removed \(songs.count) from favourites"
        )
    }

    func setAlbumFavourite(_ album: Album, _ starred: Bool) {
        star([album.id], starred, { await self.graph.library.setAlbumStarred(album, starred) }, success: starred ? "Added “\(album.name)” to favourites" : nil)
    }

    func setArtistFavourite(_ artist: Artist, _ starred: Bool) {
        star([artist.id], starred, { await self.graph.library.setArtistStarred(artist, starred) }, success: starred ? "Added “\(artist.name)” to favourites" : nil)
    }

    func setRating(_ song: Song, _ rating: Int) {
        Task { report(await graph.library.setRating(song, rating), rating > 0 ? "Rated \(rating) ★" : "Rating cleared") }
    }

    func download(_ songs: [Song], _ label: String? = nil) {
        Task { await graph.offline.download(songs, label: label) }
    }

    func removeDownloads(_ songs: [Song]) {
        Task {
            let removed = await graph.offline.remove(songs.map { $0.id })
            messages.show(removed > 0 ? "Removed \(removed) download\(removed == 1 ? "" : "s")." : "Nothing to remove.")
        }
    }

    /** Start a flowing set from [seed] (or a random track), continued by InjeKt. */
    func startInjektSet(_ seed: Song? = nil) {
        Task {
            var start = seed
            if start == nil { start = await graph.library.randomSongs(1).first }
            guard let start else {
                messages.show("Sync your library first.")
                return
            }
            let rest = await AutoQueue(graph: graph).build(seed: start, recent: [], count: 24)
            play([start] + rest, 0)
            openPlayer()
        }
    }

    // ------------------------------------------------------------ helpers --

    /** An artist's tracks from the mirror, or album by album from the server when not synced. */
    func artistSongs(_ artist: Artist) async -> [Song] {
        let local = await graph.library.songsOfArtistNow(artist.id)
        if !local.isEmpty { return local }
        guard let client = graph.auth.client else { return [] }
        let remote: Artist? = try? await client.getArtist(artist.id)
        let albums = remote?.album ?? []
        var songs: [Song] = []
        for album in albums { songs += await graph.library.songsOfAlbumNow(album.id) }
        return songs
    }

    /** A playlist's tracks from the mirror, or from the server when its contents are not synced. */
    func playlistSongs(_ playlist: Playlist) async -> [Song] {
        let local = await graph.library.playlist(playlist.id)?.songs ?? []
        if !local.isEmpty { return local }
        guard let client = graph.auth.client else { return [] }
        let remote: Playlist? = try? await client.getPlaylist(playlist.id)
        return remote?.entry ?? []
    }
}
