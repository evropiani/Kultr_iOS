import Foundation

/**
 * How devices signed in to one Navidrome account find each other: a private,
 * empty playlist in that account whose comment names the group's room and
 * the key for asking to be let in. It never holds the group's secret, which
 * only a linked device can hand over. Kultr doesn't show it among the
 * playlists (`SubsonicClient.getPlaylists` leaves it out).
 */
struct ServerLink: Equatable {
    static let mark = "kultr-link:"
    static let playlistName = "Kultr devices"

    var playlistId: String
    var room: String
    var key: Data
    var created: String

    init?(_ playlist: Playlist, account: String) {
        // A Navidrome admin is shown everyone's playlists, this one's included.
        if let owner = playlist.owner, !owner.isEmpty, owner.lowercased() != account.lowercased() { return nil }
        let parts = (playlist.comment ?? "").split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, parts[0] + ":" == Self.mark, parts[1] == "1", parts[2].count == 43, parts[3].count == 43,
              ConnectCrypto.bytes(base64url: parts[2]) != nil, let key = ConnectCrypto.bytes(base64url: parts[3])
        else { return nil }
        playlistId = playlist.id
        room = parts[2]
        self.key = key
        created = playlist.created ?? ""
    }

    static func comment(room: String, key: Data) -> String { "\(mark)1:\(room):\(ConnectCrypto.base64url(key))" }

    /** The account's links, oldest first; the first one counts. */
    static func all(in playlists: [Playlist], account: String) -> [ServerLink] {
        playlists.compactMap { ServerLink($0, account: account) }.sorted { ($0.created, $0.playlistId) < ($1.created, $1.playlistId) }
    }
}

extension SubsonicClient {
    func findLinks() async throws -> [ServerLink] {
        ServerLink.all(in: try await getEveryPlaylist(), account: credentials.username)
    }

    func writeLink(room: String, key: Data, playlistId: String? = nil) async throws {
        var id = playlistId
        if id == nil { id = try await createPlaylist(name: ServerLink.playlistName)?.id }
        // Older servers don't say what they made.
        if id == nil {
            id = try await getEveryPlaylist().first { $0.name == ServerLink.playlistName && ($0.comment ?? "").isEmpty }?.id
        }
        guard let id else { throw URLError(.cannotCreateFile) }
        try await updatePlaylist(id, comment: ServerLink.comment(room: room, key: key), isPublic: false)
    }
}
