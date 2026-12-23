import Foundation

/**
 * Where in [current] (the playlist as the server has it now) the entry at
 * [index] of [shown] is, both as song ids. A playlist can hold a song several
 * times, so it is the same copy of it, counted from the start. Nil when it is
 * gone already.
 */
func playlistIndex(shown: [String], index: Int, current: [String]) -> Int? {
    guard shown.indices.contains(index) else { return nil }
    let id = shown[index]
    let copy = shown[..<index].filter { $0 == id }.count
    return current.indices.filter { current[$0] == id }.dropFirst(copy).first
}

extension SubsonicClient {
    /**
     * Removes the entry at [index] of the playlist as it is [shown]. Subsonic
     * removes by position, and the playlist may have changed on another device
     * since it was read, or hold songs this phone doesn't know, so the position
     * is looked up in the server's own list.
     */
    func removeFromPlaylist(_ playlistId: String, shown: [String], index: Int) async throws {
        let current = try await getPlaylist(playlistId)?.entry ?? []
        guard let place = playlistIndex(shown: shown, index: index, current: current.map { $0.id }) else { return }
        try await updatePlaylist(playlistId, songIndexToRemove: [place])
    }
}
