import Foundation

/**
 * Whether the file at [path] ("folder id|path inside it") may lie in one of
 * the places a scan couldn't look into this time: a whole folder ("id|"), a
 * folder in it, or one file (still in iCloud).
 */
func mayBeHidden(_ path: String, in closed: Set<String>) -> Bool {
    if closed.isEmpty { return false }
    if closed.contains(path) { return true }
    guard let bar = path.firstIndex(of: "|") else { return false }
    if closed.contains(String(path[...bar])) { return true }
    return path.indices.contains { path[$0] == "/" && closed.contains(String(path[..<$0])) }
}

extension LocalCatalog {
    /**
     * This catalogue with [kept], the songs a scan couldn't look at this time,
     * as they were before: a folder that can't be read for once isn't empty,
     * and its songs' favourites, ratings and play counts exist nowhere else.
     * [album] and [artist] give what was known about those with no other songs.
     */
    func keeping(_ kept: [Song], album: (String) -> Album?, artist: (String) -> Artist?) -> LocalCatalog {
        if kept.isEmpty { return self }
        let all = songs + kept
        let byAlbum = Dictionary(grouping: all) { $0.albumId ?? "" }
        var touched: [String] = []
        for song in kept where !touched.contains(song.albumId ?? "") { touched.append(song.albumId ?? "") }
        let here = Set(albums.map { $0.id })
        let everyAlbum = (albums + touched.filter { !here.contains($0) }.compactMap(album)).map { entry -> Album in
            guard touched.contains(entry.id) else { return entry }
            let own = byAlbum[entry.id] ?? []
            var copy = entry
            copy.songCount = own.count
            copy.duration = own.reduce(0) { $0 + ($1.duration ?? 0) }
            return copy
        }

        let albumsPerArtist = Dictionary(grouping: everyAlbum) { $0.artistId ?? "" }.mapValues { $0.count }
        var known = Set(artists.map { $0.id })
        var everyArtist = artists
        for id in everyAlbum.compactMap({ $0.artistId }) where known.insert(id).inserted {
            if let before = artist(id) { everyArtist.append(before) }
        }
        everyArtist = everyArtist.map { entry in
            var copy = entry
            copy.albumCount = albumsPerArtist[entry.id] ?? entry.albumCount
            return copy
        }

        let everyGenre = Dictionary(grouping: all.filter { $0.genre != nil }) { $0.genre ?? "" }
            .map { Genre(value: $0.key, songCount: $0.value.count, albumCount: Set($0.value.compactMap { $0.albumId }).count) }
            .sorted { ($0.songCount ?? 0, $1.value) > ($1.songCount ?? 0, $0.value) }
        return LocalCatalog(songs: all, albums: everyAlbum, artists: everyArtist, genres: everyGenre)
    }
}
