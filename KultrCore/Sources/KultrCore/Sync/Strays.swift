import Foundation

/*
 * Downloads without a song in the library.
 *
 * Navidrome gives a song a new id when its file moved or its tags changed in
 * a way it doesn't recognise, and drops the ones whose files are gone. The
 * library follows with the next sync; the download stays, because deleting
 * someone's file for them is not Kultr's call.
 */

/** A download whose song the library no longer has. */
struct StrayDownload: Hashable, Identifiable {
    /** What Kultr still knows of it, as a song that can be played. */
    let song: Song
    let size: Int64
    /** The same song in the library, under a new id. */
    let newer: Song?

    var id: String { song.id }
}

private func plain(_ text: String?) -> String {
    (text ?? "").precomposedStringWithCompatibilityMapping.lowercased()
        .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
}

/** The same song in the [library] under another id, for each of these downloads that has one, by the download's id. */
func newerCopies(of downloads: [Song], in library: [Song]) -> [String: Song] {
    let wanted = Set(downloads.map { plain($0.title) }).subtracting([""])
    if wanted.isEmpty { return [:] }
    var byTitle: [String: [Song]] = [:]
    for song in library {
        let title = plain(song.title)
        if wanted.contains(title) { byTitle[title, default: []].append(song) }
    }
    var found: [String: Song] = [:]
    for download in downloads {
        let artist = plain(download.artist)
        // Without an artist a title says too little: "Intro" is on a hundred albums.
        if artist.isEmpty { continue }
        let same = (byTitle[plain(download.title)] ?? []).filter { plain($0.artist) == artist && $0.id != download.id }
        found[download.id] = same.first { plain($0.album) == plain(download.album) } ?? same.first
    }
    return found
}

extension SubsonicClient {
    /**
     * Asks the server about songs the library doesn't have, in case only the
     * library is behind, and gives back the ones it has. A song's own entry
     * isn't enough to go by: Navidrome keeps it for files that are gone, only
     * the album leaves it out.
     */
    func findAgain(_ ids: [String]) async -> [Song] {
        var found: [Song] = []
        var albums: [String: [Song]] = [:]
        for id in ids {
            if Task.isCancelled { break }
            do {
                guard let albumId = try await getSong(id)?.albumId else { continue }
                if albums[albumId] == nil { albums[albumId] = try await getAlbum(albumId)?.song ?? [] }
                if let song = albums[albumId]?.first(where: { $0.id == id }) { found.append(song) }
            } catch is SubsonicError {
                // "Not found" is the answer that was expected.
            } catch {
                // Without a server there is nothing more to ask.
                break
            }
        }
        return found
    }
}
