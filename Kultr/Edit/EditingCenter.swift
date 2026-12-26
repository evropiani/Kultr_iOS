import Foundation
import Observation

/**
 * Song editing: who may edit, where the server's files are reached, and
 * saving an edited song there (the original kept on the iPhone for a week,
 * then Navidrome asked to scan).
 */
@MainActor
@Observable
final class EditingCenter {
    @ObservationIgnored private unowned let graph: AppGraph
    let backups = EditBackups()

    /** The song being edited, while its editor is open. */
    var song: Song?
    /** The album whose songs are being edited together. */
    var album: AlbumEdit?
    /** Settings → Song editing, opened from the editor when the file connection is missing. */
    var setupOpen = false

    /** Whether each server's account is an admin, as last seen (kept so it is known offline). */
    private(set) var admins: [String: Bool] = [:]
    /** Changes whenever a file connection is saved, so views redraw. */
    private(set) var connectionVersion = 0

    private static let adminsKey = "editing.admins"
    static let editableExtensions: Set<String> = ["mp3", "flac", "m4a", "m4b", "mp4", "aac", "alac", "wav", "wave", "aif", "aiff", "aifc"]

    init(graph: AppGraph) {
        self.graph = graph
        admins = (UserDefaults.standard.dictionary(forKey: Self.adminsKey) as? [String: Bool]) ?? [:]
    }

    func start() {
        graph.auth.observeActive { [weak self] _ in
            Task { await self?.refreshAdmin() }
        }
        Task { await refreshAdmin() }
    }

    /** Asks the server whether this account is an admin. */
    func refreshAdmin() async {
        guard let profile = graph.auth.active, !profile.isLocal, let client = graph.auth.client else { return }
        guard let user = try? await client.getUser() else { return }
        admins[profile.id] = user.adminRole == true
        UserDefaults.standard.set(admins, forKey: Self.adminsKey)
    }

    var isAdmin: Bool {
        guard let profile = graph.auth.active else { return false }
        return profile.isLocal || admins[profile.id] == true
    }

    /** Whether the Edit entries show for [song]: music on the phone, or any song for a server admin. */
    func canEdit(_ song: Song) -> Bool {
        if song.isForeign { return false }
        let ext = (song.suffix ?? URL(fileURLWithPath: song.path ?? "").pathExtension).lowercased()
        if !ext.isEmpty && !Self.editableExtensions.contains(ext) { return false }
        if LocalLibrary.isLocal(song) { return true }
        return !graph.isLocal && isAdmin
    }

    func canEditAlbum(_ songs: [Song]) -> Bool {
        !songs.isEmpty && songs.contains { canEdit($0) }
    }

    func edit(_ song: Song) {
        guard canEdit(song) else { return }
        self.song = song
    }

    func editAlbum(_ album: Album, songs: [Song]) {
        guard canEditAlbum(songs) else { return }
        self.album = AlbumEdit(album: album, songs: songs.filter { canEdit($0) })
    }

    // -------------------------------------------------------- connection --

    var connection: FileConnection? {
        _ = connectionVersion
        guard let profile = graph.auth.active, !profile.isLocal else { return nil }
        return FileConnectionStore.connection(for: profile.id)
    }

    /**
     * Saves the connection. What Kultr learned (the SFTP key, where the music
     * folder is) is kept while the server and folder stay the same.
     */
    func save(_ connection: FileConnection, password: String?) {
        guard let profile = graph.auth.active else { return }
        let old = FileConnectionStore.connection(for: profile.id)
        var copy = connection
        let sameServer = old.map { $0.kind == connection.kind && $0.host == connection.host && $0.port == connection.port } ?? false
        let sameFolder = sameServer && old?.username == connection.username && old?.musicFolder == connection.musicFolder
        copy.hostKey = sameServer ? old?.hostKey : nil
        copy.serverPrefix = sameFolder ? old?.serverPrefix : nil
        copy.remotePrefix = sameFolder ? old?.remotePrefix : nil
        FileConnectionStore.save(copy, for: profile.id)
        if let password, !password.isEmpty { FileConnectionStore.setPassword(password, for: profile.id) }
        connectionVersion += 1
    }

    func forgetConnection() {
        guard let profile = graph.auth.active else { return }
        FileConnectionStore.forget(profile.id)
        connectionVersion += 1
    }

    func forgetHostKey() {
        guard let profile = graph.auth.active, var connection = FileConnectionStore.connection(for: profile.id) else { return }
        connection.hostKey = nil
        FileConnectionStore.save(connection, for: profile.id)
        connectionVersion += 1
    }

    var hasPassword: Bool {
        _ = connectionVersion
        guard let profile = graph.auth.active else { return false }
        return FileConnectionStore.password(for: profile.id) != nil
    }

    /** Connects to the server's files; remembers the SFTP key the first time. */
    func openFiles() async throws -> (RemoteFiles, FileConnection) {
        guard let profile = graph.auth.active, var connection = FileConnectionStore.connection(for: profile.id), connection.isComplete else {
            throw EditError("Set up how Kultr reaches your server's music files first (Settings → Song editing).")
        }
        guard let password = FileConnectionStore.password(for: profile.id) else {
            throw EditError("The password for your server's files is missing. Enter it again in Settings → Song editing.")
        }
        switch connection.kind {
        case .sftp:
            let files = try await SFTPFiles.connect(host: connection.host, port: connection.port, username: connection.username, password: password, trustedKey: connection.hostKey)
            if connection.hostKey == nil, let key = files.hostKey {
                connection.hostKey = key
                FileConnectionStore.save(connection, for: profile.id)
                connectionVersion += 1
            }
            return (files, connection)
        case .webdav:
            return (try WebDAVFiles(address: connection.host, username: connection.username, password: password), connection)
        }
    }

    /** Signs in to the files and looks for a song there; says what was found, for the Test button. */
    func test() async -> String {
        do {
            let (files, _) = try await openFiles()
            defer { Task { await files.close() } }
            guard let sample = await graph.library.randomSongs(1).first else {
                return "Signed in. Sync your library to check that Kultr finds the songs too."
            }
            let path = try await locate(sample, on: files)
            return "Signed in, and found “\(sample.title)” at \(path)."
        } catch {
            return error.localizedDescription
        }
    }

    // ---------------------------------------------------------- the file --

    /** A copy of the song's original file on this iPhone, to edit. */
    func fetchOriginal(_ song: Song, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kultr-originals", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if LocalLibrary.isLocal(song) {
            guard let source = graph.local.fileURL(song) else { throw EditError("The file isn't in its folder any more.") }
            let target = folder.appendingPathComponent("\(UUID().uuidString).\(source.pathExtension)")
            try FileManager.default.copyItem(at: source, to: target)
            progress(1)
            return target
        }
        guard let client = graph.auth.client, let url = client.downloadUrl(song.id) else {
            throw EditError("Kultr isn't connected to the server.")
        }
        let delegate = OriginalDownload(progress)
        let (downloaded, response) = try await graph.auth.session.download(from: url, delegate: delegate)
        // A Subsonic server says no with status 200 and a message in JSON or XML.
        let type = (response.mimeType ?? "").lowercased()
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              !type.hasSuffix("json"), !type.hasSuffix("xml"), type != "text/html"
        else {
            throw EditError("The server didn't send the file. Downloads may be switched off for this account.")
        }
        let ext = (song.suffix ?? "").isEmpty ? (http.suggestedFilename.map { URL(fileURLWithPath: $0).pathExtension } ?? "mp3") : song.suffix!.lowercased()
        let target = folder.appendingPathComponent("\(UUID().uuidString).\(ext)")
        try FileManager.default.moveItem(at: downloaded, to: target)
        return target
    }

    /** Where the song's file is on the file connection; learns the folders the first time. */
    func locate(_ song: Song, on files: RemoteFiles) async throws -> String {
        guard let profile = graph.auth.active, let password = Keychain.get(profile.id), var connection = FileConnectionStore.connection(for: profile.id) else {
            throw EditError("Kultr isn't signed in to the server.")
        }
        let navidrome = NavidromeFiles(serverUrl: profile.serverUrl, username: profile.username, password: password, session: graph.auth.session)
        let (token, admin) = try await navidrome.login()
        guard admin else { throw EditError("Saving to the server needs a Navidrome admin account.") }
        let location = try await navidrome.location(songId: song.id, token: token)
            ?? NavidromeFiles.Location(path: song.path ?? "", libraryPath: nil, size: song.size)
        guard !location.path.isEmpty, let path = try await ServerPathFinder.find(location, on: files, connection: connection, expectedSize: song.size) else {
            throw EditError("Kultr couldn't find “\(song.title)” in your server's files (Navidrome has it at \(location.absolute ?? location.path)). Set the music folder in Settings → Song editing.")
        }
        if connection.serverPrefix == nil, let absolute = location.absolute, let learned = ServerPathFinder.learn(serverPath: absolute, remotePath: path) {
            connection.serverPrefix = learned.server
            connection.remotePrefix = learned.remote
            FileConnectionStore.save(connection, for: profile.id)
            connectionVersion += 1
        }
        return path
    }

    // ------------------------------------------------------------ saving --

    /**
     * Replaces the song's file with [edited]: [original] is kept as a backup
     * first. For a server song, Navidrome is asked to scan afterwards.
     */
    func save(_ song: Song, original: URL, edited: URL, files: RemoteFiles?, path: String?, announce: Bool = true, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let profile = graph.auth.active else { throw EditError("Kultr isn't signed in.") }
        if LocalLibrary.isLocal(song) {
            guard let target = graph.local.fileURL(song) else { throw EditError("The file isn't in its folder any more.") }
            try backups.add(original: original, song: song, profileId: profile.id, remotePath: target.path, local: true)
            try await LocalFiles().replace(target.path, with: edited, progress: progress)
            if announce { afterSave([song], local: true) }
            return
        }
        guard let files, let path else { throw EditError("Kultr isn't connected to your server's files.") }
        let backup = try backups.add(original: original, song: song, profileId: profile.id, remotePath: path, local: false)
        do {
            try await files.replace(path, with: edited, progress: progress)
        } catch let error as SwapUnsureError {
            // The original may be nowhere else now.
            throw error
        } catch {
            backups.remove(backup)
            throw error
        }
        if announce { afterSave([song], local: false) }
    }

    /**
     * Tells Navidrome (or the library on the phone) that files changed, and
     * drops stale copies: once for a whole album, not once per song.
     */
    func afterSave(_ songs: [Song], local: Bool) {
        songs.forEach(dropCachedAudio)
        if local {
            graph.sync.start(.check, quiet: true)
            return
        }
        let downloaded = songs.filter { graph.offline.downloadedIds.contains($0.id) }
        Task {
            if !downloaded.isEmpty { _ = await graph.offline.remove(downloaded.map(\.id)) }
            _ = try? await graph.auth.client?.startScan(fullScan: false)
            // Give Navidrome a moment to read the files, then bring the library up to date.
            try? await Task.sleep(for: .seconds(8))
            graph.sync.start(.check, quiet: true)
            var fresh: [Song] = []
            if let client = graph.auth.client {
                for song in downloaded {
                    if let again = try? await client.getSong(song.id) { fresh.append(again) }
                }
            }
            let label: String? = fresh.count == 1 ? fresh.first?.title : fresh.first?.album
            if !fresh.isEmpty { await graph.offline.download(fresh, label: label) }
        }
    }

    private func dropCachedAudio(_ song: Song) {
        guard let profile = graph.auth.active else { return }
        let cache = StreamCache.shared
        let suffix = (song.suffix ?? "mp3").lowercased()
        for bitrate in [0, 320, 256, 192, 128, 96] {
            for format in [nil, "mp3", "opus", "aac", "ogg"] as [String?] {
                let key = "song:\(profile.id):\(song.id):\(bitrate):\(format ?? "")"
                try? FileManager.default.removeItem(at: cache.location(for: key, fileExtension: format ?? suffix))
            }
        }
    }

    /** Puts a backup back where it came from, and forgets it. */
    func restore(_ backup: EditBackup) async throws {
        let file = backups.fileURL(backup)
        guard FileManager.default.fileExists(atPath: file.path) else { throw EditError("The backup file is gone.") }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(file.pathExtension)")
        try FileManager.default.copyItem(at: file, to: copy)
        let song = Song(id: backup.songId, title: backup.title)
        if backup.local {
            try await LocalFiles().replace(backup.remotePath, with: copy, progress: { _ in })
            backups.remove(backup)
            afterSave([song], local: true)
            return
        }
        guard backup.profileId == graph.auth.active?.id else {
            throw EditError("Switch to the server this song is on to put it back.")
        }
        let (files, _) = try await openFiles()
        defer { Task { await files.close() } }
        try await files.replace(backup.remotePath, with: copy, progress: { _ in })
        try? FileManager.default.removeItem(at: copy)
        backups.remove(backup)
        afterSave([song], local: false)
    }
}

/** The songs of one album being edited together. */
struct AlbumEdit: Identifiable {
    var id: String { album.id }
    var album: Album
    var songs: [Song]
}

private final class OriginalDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let report: @Sendable (Double) -> Void
    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 { report(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) }
    }
}
