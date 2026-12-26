import Foundation
import Observation

struct PlaylistDetail: Hashable {
    let playlist: Playlist
    let songs: [Song]
    let entryIds: [String]
}

struct SearchResults: Hashable {
    var artists: [Artist] = []
    var albums: [Album] = []
    var songs: [Song] = []

    var isEmpty: Bool { artists.isEmpty && albums.isEmpty && songs.isEmpty }
}

struct NotConnectedError: LocalizedError {
    var errorDescription: String? { "You are not connected to a server." }
}

/**
 * Everything the screens read from the local mirror, and every change the
 * person makes to their library (favourites, ratings, playlists), which goes
 * to the server first and is then reflected locally.
 *
 * Screens reload when one of the version counters moves.
 */
@MainActor
@Observable
final class LibraryRepository {
    /** Bumped when songs, albums, artists, playlists, genres or the sync state change. */
    private(set) var version = 0
    private(set) var historyVersion = 0
    private(set) var downloadsVersion = 0
    private(set) var analysisVersion = 0

    @ObservationIgnored private unowned let graph: AppGraph
    @ObservationIgnored private(set) var db: LibraryDatabase?
    @ObservationIgnored private var databases: [String: LibraryDatabase] = [:]
    @ObservationIgnored private let coalescer = ChangeCoalescer()

    init(graph: AppGraph) {
        self.graph = graph
        coalescer.onFlush = { [weak self] changes in self?.apply(changes) }
    }

    nonisolated static var directory: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Kultr", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /** Open (or reuse) the database for a profile. */
    func databaseFor(_ profileId: String) -> LibraryDatabase? {
        if let open = databases[profileId] { return open }
        let url = Self.directory.appendingPathComponent(LibraryDatabase.fileName(profileId: profileId))
        guard let database = try? LibraryDatabase(path: url.path) else { return nil }
        url.excludeFromBackup()
        let coalescer = self.coalescer
        database.onChange = { changes in coalescer.note(changes) }
        databases[profileId] = database
        return database
    }

    /** Switch to the active profile's library. */
    func activate(_ profileId: String?) {
        db = profileId.flatMap { databaseFor($0) }
        version += 1
        historyVersion += 1
        downloadsVersion += 1
        analysisVersion += 1
    }

    /** Close and delete everything stored for a server that has been forgotten. */
    func deleteDataFor(_ profileId: String) {
        databases.removeValue(forKey: profileId)?.close()
        let base = Self.directory.appendingPathComponent(LibraryDatabase.fileName(profileId: profileId))
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: base.path + suffix)
        }
    }

    private func apply(_ changes: Set<LibraryChange>) {
        if changes.contains(.library) { version += 1 }
        if changes.contains(.history) { historyVersion += 1 }
        if changes.contains(.downloads) { downloadsVersion += 1 }
        if changes.contains(.analysis) { analysisVersion += 1 }
    }

    private func client() throws -> SubsonicClient {
        guard let client = graph.auth.client else { throw NotConnectedError() }
        return client
    }

    /** Run [body] against the database off the main thread. */
    func read<T: Sendable>(_ empty: T, _ body: @escaping @Sendable (LibraryDatabase) -> T) async -> T {
        guard let db else { return empty }
        return await Task.detached(priority: .userInitiated) { body(db) }.value
    }

    // ---------------------------------------------------------------- reads --

    func counts() async -> LibraryCounts { await read(LibraryCounts()) { $0.counts() } }
    func syncState() async -> SyncState { await read(SyncState()) { $0.syncState() } }
    func albums() async -> [Album] { await read([]) { $0.albums() } }
    func artists() async -> [Artist] { await read([]) { $0.artists() } }
    func songs() async -> [Song] { await read([]) { $0.songs() } }
    func playlists() async -> [Playlist] { await read([]) { $0.playlists().map { $0.playlist } } }
    func genres() async -> [Genre] { await read([]) { $0.genres() } }
    func song(_ id: String) async -> Song? { await read(nil) { $0.song(id) } }
    func album(_ id: String) async -> Album? { await read(nil) { $0.album(id) } }
    func artist(_ id: String) async -> Artist? { await read(nil) { $0.artist(id) } }
    func songsOfAlbum(_ id: String) async -> [Song] { await read([]) { $0.songsOfAlbum(id) } }
    func albumsOfArtist(_ id: String) async -> [Album] { await read([]) { $0.albumsOfArtist(id) } }
    func songsOfArtist(_ id: String) async -> [Song] { await read([]) { $0.songsOfArtist(id) } }
    func songsOfGenre(_ genre: String) async -> [Song] { await read([]) { $0.songsOfGenre(genre) } }
    func albumsOfGenre(_ genre: String) async -> [Album] { await read([]) { $0.albumsOfGenre(genre) } }
    func starredSongs() async -> [Song] { await read([]) { $0.starredSongs() } }
    func starredAlbums() async -> [Album] { await read([]) { $0.starredAlbums() } }
    func starredArtists() async -> [Artist] { await read([]) { $0.starredArtists() } }
    func recentlyAdded(_ limit: Int) async -> [Album] { await read([]) { $0.recentlyAdded(limit) } }
    func mostPlayedSongs(_ limit: Int) async -> [Song] { await read([]) { $0.mostPlayedSongs(limit) } }
    func mostPlayedAlbums(_ limit: Int) async -> [Album] { await read([]) { $0.mostPlayedAlbums(limit) } }
    /** Albums you love and haven't played for a year. */
    func forgottenAlbums(_ limit: Int) async -> [Album] {
        let yearAgo = Format.nowMs() - 365 * 86_400_000
        return await read([]) { $0.forgottenAlbums(before: yearAgo, limit) }
    }
    func mostPlayedArtists(_ limit: Int) async -> [Artist] { await read([]) { $0.mostPlayedArtists(limit) } }
    func history(_ limit: Int) async -> [HistoryEntry] { await read([]) { $0.recentHistory(limit) } }
    func randomAlbums(_ count: Int) async -> [Album] { await read([]) { $0.randomAlbums(count) } }
    func randomArtists(_ count: Int) async -> [Artist] { await read([]) { $0.randomArtists(count) } }
    func allSongs() async -> [Song] { await read([]) { $0.allSongs() } }

    /** Playlists with their tracks resolved from the mirror, in playlist order. */
    func playlist(_ id: String) async -> PlaylistDetail? {
        await read(nil) { db in
            guard let row = db.playlist(id) else { return nil }
            return PlaylistDetail(playlist: row.playlist, songs: Self.inOrder(db, row.entryIds), entryIds: row.entryIds)
        }
    }

    /** Playlists ranked by how much their tracks get played. */
    func playlistsByPlays() async -> [Playlist] {
        await read([]) { db in
            let plays = Dictionary(db.mostPlayedSongs(5000).map { ($0.id, $0.playCount ?? 0) }, uniquingKeysWith: { a, _ in a })
            return db.playlists()
                .map { row in (row.playlist, row.entryIds.reduce(Int64(0)) { $0 + (plays[$1] ?? 0) }) }
                .filter { $0.1 > 0 }
                .sorted { $0.1 > $1.1 }
                .map { $0.0 }
        }
    }

    nonisolated private static func inOrder(_ db: LibraryDatabase, _ ids: [String]) -> [Song] {
        if ids.isEmpty { return [] }
        let found = Dictionary(db.songs(ids: ids).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return ids.compactMap { found[$0] }
    }

    func songsByIds(_ ids: [String]) async -> [Song] {
        await read([]) { Self.inOrder($0, ids) }
    }

    func songsOfAlbumNow(_ albumId: String) async -> [Song] {
        let local = await songsOfAlbum(albumId)
        if !local.isEmpty { return local }
        return (try? await client().getAlbum(albumId)?.song) ?? []
    }

    func songsOfArtistNow(_ artistId: String) async -> [Song] {
        let songs = await read([]) { $0.songsOfArtist(artistId) }
        return songs.sorted { a, b in
            if (a.year ?? 0) != (b.year ?? 0) { return (a.year ?? 0) > (b.year ?? 0) }
            if (a.album ?? "") != (b.album ?? "") { return (a.album ?? "") < (b.album ?? "") }
            if (a.discNumber ?? 1) != (b.discNumber ?? 1) { return (a.discNumber ?? 1) < (b.discNumber ?? 1) }
            return (a.track ?? 0) < (b.track ?? 0)
        }
    }


    /** The library's songs by any of these artists, by id or by name. */
    func songsByArtists(ids: [String], names: [String]) async -> [Song] {
        await read([]) { $0.songsByArtists(ids: ids, names: names) }
    }

    /** Songs played on this phone since [millis]. */
    func songIdsPlayedSince(_ millis: Int64) async -> [String] {
        await read([]) { $0.songIdsPlayedSince(millis) }
    }

    func randomSongs(_ count: Int, genre: String? = nil) async -> [Song] {
        let local = await read([Song]()) { db in
            genre.map { db.randomSongsOfGenre($0, count) } ?? db.randomSongs(count)
        }
        if !local.isEmpty { return local }
        return (try? await client().getRandomSongs(size: count, genre: genre)) ?? []
    }

    /** Tracks played most recently, newest first, without repeats. */
    /**
     * Tracks played most recently, newest first, one entry each. Two sources,
     * merged: each track's last-played time as the server keeps it (plays from
     * every device, and it survives a fresh install), and this phone's own
     * history (exact, and all a server without last-played times offers).
     * Whichever is later wins for each track.
     */
    func recentlyPlayed(_ limit: Int) async -> [Song] {
        let ids: [String] = await read([]) { db in
            var latest: [String: Int64] = [:]
            for song in db.recentlyPlayedSongs(limit * 2) {
                if let at = Format.isoMs(song.played) { latest[song.id] = at }
            }
            for entry in db.recentHistory(limit * 4) where (latest[entry.songId] ?? 0) < entry.playedAt {
                latest[entry.songId] = entry.playedAt
            }
            return latest.sorted { $0.value > $1.value }.prefix(limit).map { $0.key }
        }
        return await songsByIds(ids)
    }

    func artistPlays(_ limit: Int) async -> [ArtistPlays] { await read([]) { $0.artistPlays(limit) } }

    /** All plays the server has counted, across the library. */
    func totalPlays() async -> Int64 { await read(0) { $0.totalPlays() } }

    /** Plays on this phone still waiting to reach the server. */
    func pendingPlays() async -> Int { await read(0) { $0.pendingPlays() } }

    func search(_ query: String, limit: Int = 60) async -> SearchResults {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return SearchResults() }
        let pattern = "%\(q)%"
        let prefix = "\(q)%"
        return await read(SearchResults()) { db in
            SearchResults(
                artists: db.searchArtists(pattern, prefix, 20),
                albums: db.searchAlbums(pattern, prefix, 30),
                songs: db.searchSongs(pattern, prefix, limit)
            )
        }
    }

    /** The server's own search, for libraries that have not been synced (yet). */
    func searchServer(_ query: String) async throws -> SearchResults {
        // The phone's own music is all in the library.
        if local { return await search(query) }
        let result = try await client().search3(query, artistCount: 20, albumCount: 30, songCount: 60)
        return SearchResults(artists: result.artist, albums: result.album, songs: result.song)
    }

    // ------------------------------------------------------- server extras --

    func artistInfo(_ id: String) async -> ArtistInfo? { try? await client().getArtistInfo2(id) }
    func topSongs(_ artistName: String) async -> [Song] { (try? await client().getTopSongs(artistName, count: 20)) ?? [] }
    func similarSongs(_ songId: String, count: Int = 50) async -> [Song] { (try? await client().getSimilarSongs2(songId, count: count)) ?? [] }

    func albumNotes(_ id: String) async -> String? {
        guard let notes = try? await client().getAlbumInfo2(id)?.notes,
              !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return notes
    }

    func radioStations() async throws -> [RadioStation] { try await client().getInternetRadioStations() }

    func lyrics(_ song: Song) async throws -> LyricsDoc? {
        let c = try client()
        // Older servers do not implement the OpenSubsonic extension.
        let structured = (try? await c.getLyricsBySongId(song.id)) ?? []
        var plain: Lyrics?
        if !structured.contains(where: { !($0.line ?? []).isEmpty }) {
            plain = try? await c.getLyrics(artist: song.artist, title: song.title)
        }
        return LyricsParser.choose(structured, plain: plain)
    }

    // ------------------------------------------------------------- actions --

    private func nowIso() -> String {
        ISO8601DateFormatter().string(from: Date())
    }

    /** Run a change; returns an error message, or nil. */
    private func attempt(_ body: () async throws -> Void) async -> String? {
        do {
            try await body()
            return nil
        } catch {
            return describeError(error)
        }
    }

    /** Music on the phone: favourites, ratings and playlists live in its database alone. */
    private var local: Bool { graph.isLocal }

    func setStarred(_ song: Song, _ starred: Bool) async -> String? {
        await attempt {
            if !local {
                let c = try client()
                if starred { try await c.star(id: song.id) } else { try await c.unstar(id: song.id) }
            }
            try db?.setSongStarred(song.id, starred ? nowIso() : nil)
        }
    }

    func setStarred(_ songs: [Song], _ starred: Bool) async -> String? {
        await attempt {
            for chunk in songs.chunked(100) {
                if !local {
                    let c = try client()
                    for song in chunk {
                        if starred { try await c.star(id: song.id) } else { try await c.unstar(id: song.id) }
                    }
                }
                try db?.setSongsStarred(chunk.map { $0.id }, starred ? nowIso() : nil)
            }
        }
    }

    func setAlbumStarred(_ album: Album, _ starred: Bool) async -> String? {
        await attempt {
            if !local {
                let c = try client()
                if starred { try await c.star(albumId: album.id) } else { try await c.unstar(albumId: album.id) }
            }
            try db?.setAlbumStarred(album.id, starred ? nowIso() : nil)
        }
    }

    func setArtistStarred(_ artist: Artist, _ starred: Bool) async -> String? {
        await attempt {
            if !local {
                let c = try client()
                if starred { try await c.star(artistId: artist.id) } else { try await c.unstar(artistId: artist.id) }
            }
            try db?.setArtistStarred(artist.id, starred ? nowIso() : nil)
        }
    }

    func setRating(_ song: Song, _ rating: Int) async -> String? {
        await attempt {
            if !local { try await client().setRating(song.id, rating: rating) }
            try db?.setSongRating(song.id, rating)
        }
    }

    func createPlaylist(_ name: String, _ songs: [Song]) async -> String? {
        await attempt {
            if local {
                guard let db else { return }
                let now = nowIso()
                var playlist = Playlist(id: Self.localPlaylistPrefix + UUID().uuidString, name: name.trimmingCharacters(in: .whitespaces))
                playlist.created = now
                playlist.changed = now
                playlist.isPublic = false
                try saveLocalPlaylist(db, playlist, position: (db.playlists().map { $0.position }.max() ?? -1) + 1, ids: songs.map { $0.id })
                return
            }
            try await client().createPlaylist(name: name.trimmingCharacters(in: .whitespaces), songIds: songs.map { $0.id })
            try await refreshPlaylistsNow()
        }
    }

    /**
     * Makes playlist [id] hold exactly [songs] (at most 5,000), or a new
     * playlist called [name] when there is no such playlist any more. The
     * songs go up 200 at a time, so no request gets too long.
     */
    func fillPlaylist(_ id: String?, name: String, _ songs: [Song]) async -> (id: String?, error: String?) {
        let ids = Array(songs.filter { !$0.isForeign }.map(\.id).prefix(5000))
        var playlistId = id
        let error = await attempt {
            if local {
                guard let db else { return }
                if let id, db.playlist(id) != nil {
                    try editLocalPlaylist(id) { _ in ids }
                } else {
                    let now = nowIso()
                    var playlist = Playlist(id: Self.localPlaylistPrefix + UUID().uuidString, name: name)
                    playlist.created = now
                    playlist.changed = now
                    playlist.isPublic = false
                    try saveLocalPlaylist(db, playlist, position: (db.playlists().map { $0.position }.max() ?? -1) + 1, ids: ids)
                    playlistId = playlist.id
                }
                return
            }
            let c = try client()
            let chunks = ids.chunked(200)
            let first = chunks.first ?? []
            var exists = false
            if let id {
                // Only a server that says it is gone makes a new one: with a bad connection there would soon be two.
                do {
                    exists = try await c.getPlaylist(id) != nil
                } catch let error as SubsonicError where error.code == SubsonicError.notFound {
                    exists = false
                }
            }
            if let id, exists {
                try await c.replacePlaylist(id, songIds: first)
                if let current = db?.playlist(id)?.playlist, current.name != name {
                    try await c.updatePlaylist(id, name: name)
                }
            } else {
                playlistId = try await c.createPlaylist(name: name, songIds: first)?.id
            }
            guard let target = playlistId else { return }
            for chunk in chunks.dropFirst() {
                try await c.updatePlaylist(target, songIdToAdd: chunk)
            }
            try await refreshPlaylistNow(target)
        }
        return (playlistId, error)
    }

    func addToPlaylist(_ playlistId: String, _ songs: [Song]) async -> String? {
        await attempt {
            if local {
                try editLocalPlaylist(playlistId) { $0 + songs.map { $0.id } }
                return
            }
            for chunk in songs.chunked(200) {
                try await client().updatePlaylist(playlistId, songIdToAdd: chunk.map { $0.id })
            }
            try await refreshPlaylistNow(playlistId)
        }
    }

    /** Takes the song at [index] of [shown], the playlist as it is on screen, out of it. */
    func removeFromPlaylist(_ playlistId: String, shown: [Song], index: Int) async -> String? {
        let ids = shown.map { $0.id }
        return await attempt {
            if local {
                try editLocalPlaylist(playlistId) { current in
                    guard let place = playlistIndex(shown: ids, index: index, current: current) else { return current }
                    return Array(current[..<place] + current[(place + 1)...])
                }
                return
            }
            try await client().removeFromPlaylist(playlistId, shown: ids, index: index)
            try await refreshPlaylistNow(playlistId)
        }
    }

    func renamePlaylist(_ playlistId: String, _ name: String) async -> String? {
        await attempt {
            if local {
                guard let db, let row = db.playlist(playlistId) else { return }
                var playlist = row.playlist
                playlist.name = name.trimmingCharacters(in: .whitespaces)
                try saveLocalPlaylist(db, playlist, position: row.position, ids: row.entryIds)
                return
            }
            try await client().updatePlaylist(playlistId, name: name.trimmingCharacters(in: .whitespaces))
            try await refreshPlaylistNow(playlistId)
        }
    }

    func deletePlaylist(_ playlistId: String) async -> String? {
        await attempt {
            if local {
                try db?.deletePlaylist(playlistId)
                return
            }
            try await client().deletePlaylist(playlistId)
            try await refreshPlaylistsNow()
        }
    }

    /** Re-read the playlist list (and every playlist's tracks) from the server. */
    func refreshPlaylists() async -> String? {
        if local { return nil }
        return await attempt { try await refreshPlaylistsNow() }
    }

    func refreshPlaylist(_ playlistId: String) async -> String? {
        if local { return nil }
        return await attempt { try await refreshPlaylistNow(playlistId) }
    }

    /** Playlists made in the phone's own library. */
    private static let localPlaylistPrefix = "local-playlist:"

    /** Change a playlist in the phone's own library: [edit] gets its track ids and returns the new ones. */
    private func editLocalPlaylist(_ playlistId: String, _ edit: ([String]) -> [String]) throws {
        guard let db, let row = db.playlist(playlistId) else { return }
        try saveLocalPlaylist(db, row.playlist, position: row.position, ids: edit(row.entryIds))
    }

    private func saveLocalPlaylist(_ db: LibraryDatabase, _ playlist: Playlist, position: Int, ids: [String]) throws {
        let byId = Dictionary(db.songs(ids: ids).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let songs = ids.compactMap { byId[$0] }
        var updated = playlist
        updated.songCount = ids.count
        updated.duration = songs.reduce(0) { $0 + ($1.duration ?? 0) }
        updated.coverArt = songs.lazy.compactMap { $0.coverArt }.first
        updated.changed = nowIso()
        updated.entry = nil
        try db.upsertPlaylist(updated, position: position, entryIds: ids)
    }

    private func refreshPlaylistsNow() async throws {
        guard let db else { return }
        let c = try client()
        var playlists: [Playlist] = []
        for summary in try await c.getPlaylists() {
            if var full = try? await c.getPlaylist(summary.id) {
                full.entry = full.entry ?? []
                playlists.append(full)
            } else {
                // Its songs couldn't be read: the ones stored for it stay (see replacePlaylists).
                var bare = summary
                bare.entry = nil
                playlists.append(bare)
            }
        }
        for playlist in playlists {
            if let entries = playlist.entry, !entries.isEmpty { try db.upsertSongs(entries) }
        }
        try db.replacePlaylists(playlists)
    }

    private func refreshPlaylistNow(_ playlistId: String) async throws {
        guard let db else { return }
        guard let fresh = try await client().getPlaylist(playlistId) else { return }
        let position = db.playlists().firstIndex(where: { $0.playlist.id == playlistId }) ?? Int.max / 2
        if let entries = fresh.entry {
            for chunk in entries.chunked(SQL_CHUNK) { try db.upsertSongs(chunk) }
        }
        try db.upsertPlaylist(fresh, position: position, entryIds: fresh.entry?.map { $0.id } ?? [])
    }

    func clearHistory() async {
        try? db?.clearHistory()
    }

    /** Clear the synced library, analysis and history; downloads stay. */
    func clearLibraryData() async {
        guard let db else { return }
        try? db.clearLibrary()
        try? db.clearAnalysis()
        try? db.clearHistory()
        try? db.putMeta("syncState", "{}")
    }
}

/**
 * Collects database change notifications from any thread and delivers them
 * on the main thread at most four times a second — a sync writes thousands
 * of rows, and every screen does not need to reload for each one.
 */
final class ChangeCoalescer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Set<LibraryChange>()
    private var scheduled = false
    @MainActor var onFlush: ((Set<LibraryChange>) -> Void)?

    func note(_ changes: Set<LibraryChange>) {
        lock.lock()
        pending.formUnion(changes)
        let schedule = !scheduled
        scheduled = true
        lock.unlock()
        guard schedule else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [self] in
            lock.lock()
            let batch = pending
            pending = []
            scheduled = false
            lock.unlock()
            MainActor.assumeIsolated { onFlush?(batch) }
        }
    }
}

extension URL {
    /** Keeps a file or folder out of iCloud and computer backups: it can all be fetched again. */
    func excludeFromBackup() {
        var url = self
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}
