import Foundation

/**
 * Where a song's file is on the server, from Navidrome's own (non-Subsonic)
 * API, which tells admins the real path. Subsonic only gives a made-up one.
 */
struct NavidromeFiles {
    let serverUrl: String
    let username: String
    let password: String
    let session: URLSession

    struct Location {
        /** The path Navidrome uses, and the library folder it is in (when Navidrome says). */
        var path: String
        var libraryPath: String?
        var size: Int64?

        /** The path from the root of the server's disk, when it can be told. */
        var absolute: String? {
            if path.hasPrefix("/") { return path }
            guard let libraryPath, !libraryPath.isEmpty else { return nil }
            return RemotePath.join(libraryPath, path)
        }
    }

    private func url(_ path: String) -> URL? {
        var base = serverUrl
        while base.hasSuffix("/") { base.removeLast() }
        return URL(string: base + path)
    }

    /** Signs in to Navidrome's own API; returns the token and whether the account is an admin. */
    func login() async throws -> (token: String, admin: Bool) {
        guard let url = url("/auth/login") else { throw EditError("The server address doesn't look right.") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["username": username, "password": password])
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["token"] as? String
        else {
            throw EditError("Navidrome didn't let Kultr ask where the file is. Editing needs a Navidrome admin account.")
        }
        return (token, json["isAdmin"] as? Bool ?? false)
    }

    private func get(_ path: String, token: String) async throws -> [String: Any]? {
        guard let url = url(path) else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "X-ND-Authorization")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        return try JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func number(_ value: Any?) -> Int64? {
        if let value = value as? NSNumber { return value.int64Value }
        if let value = value as? String { return Int64(value) }
        return nil
    }

    func location(songId: String, token: String) async throws -> Location? {
        guard let encoded = songId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let song = try await get("/api/song/\(encoded)", token: token),
              let path = song["path"] as? String, !path.isEmpty
        else { return nil }
        var location = Location(path: path, libraryPath: song["libraryPath"] as? String, size: Self.number(song["size"]))
        if location.absolute == nil, let library = song["libraryId"].flatMap({ Self.number($0) }) ?? (song["libraryId"] as? String).flatMap({ Int64($0) }),
           let found = try? await get("/api/library/\(library)", token: token) {
            location.libraryPath = found["path"] as? String
        }
        return location
    }
}

/**
 * Finds a song's file on the file connection: the path Navidrome gave,
 * as it is, below the music folder that was set, or with leading folders
 * taken away until a file of the same size turns up there.
 */
enum ServerPathFinder {
    /** The places to look, best first. */
    static func candidates(_ location: NavidromeFiles.Location, connection: FileConnection) -> [String] {
        var result: [String] = []
        func add(_ path: String) {
            let clean = path.replacingOccurrences(of: "//", with: "/")
            if !clean.isEmpty, !result.contains(clean) { result.append(clean) }
        }
        let absolute = location.absolute
        if let absolute, let server = connection.serverPrefix, let remote = connection.remotePrefix, absolute.hasPrefix(server) {
            add(remote + absolute.dropFirst(server.count))
        }
        let folder = connection.musicFolder.trimmingCharacters(in: .whitespaces)
        if !folder.isEmpty {
            if let libraryPath = location.libraryPath, location.path.hasPrefix(libraryPath) {
                add(RemotePath.join(folder, String(location.path.dropFirst(libraryPath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))))
            } else if !location.path.hasPrefix("/") {
                add(RemotePath.join(folder, location.path))
            }
        }
        let full = absolute ?? location.path
        if full.hasPrefix("/") { add(full) }
        // Without leading folders, down to "artist/album/file".
        let parts = full.split(separator: "/").map(String.init)
        if parts.count > 1 {
            for drop in 0..<(parts.count - 1) {
                let rest = parts[drop...].joined(separator: "/")
                add(rest)
                if !folder.isEmpty { add(RemotePath.join(folder, rest)) }
            }
        }
        return result
    }

    /** The part of both paths before what they share at the end, to use for the next songs. */
    static func learn(serverPath: String, remotePath: String) -> (server: String, remote: String)? {
        let server = serverPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let remote = remotePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var shared = 0
        while shared < min(server.count, remote.count), server[server.count - 1 - shared] == remote[remote.count - 1 - shared] {
            shared += 1
        }
        guard shared >= 1 else { return nil }
        func prefix(_ parts: [String], _ path: String) -> String {
            let joined = parts.dropLast(shared).joined(separator: "/")
            if joined.isEmpty { return path.hasPrefix("/") ? "/" : "" }
            return joined + "/"
        }
        return (prefix(server, serverPath), prefix(remote, remotePath))
    }

    /** The path of the song's file on the connection, or nil when no file there is the same size. */
    static func find(_ location: NavidromeFiles.Location, on files: RemoteFiles, connection: FileConnection, expectedSize: Int64?) async throws -> String? {
        let size = location.size ?? expectedSize
        for candidate in candidates(location, connection: connection).prefix(24) {
            guard let found = try await files.size(of: candidate) else { continue }
            if size == nil || found == size { return candidate }
        }
        return nil
    }
}
