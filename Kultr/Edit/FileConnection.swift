import Foundation

/**
 * How Kultr reaches the music files of a server, to save edited songs there:
 * SFTP or WebDAV, with a login of its own (a seedbox's, say). Kept per
 * server on this iPhone only: never in a settings export, and the password
 * lives in the Keychain.
 */
struct FileConnection: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case sftp, webdav

        var id: String { rawValue }
        var label: String { self == .sftp ? "SFTP" : "WebDAV" }
    }

    var kind: Kind = .sftp
    /** SFTP: the host name. WebDAV: the whole address of the folder it starts at. */
    var host = ""
    var port = 22
    var username = ""
    /** Where the music folder is, as this connection sees it. Empty: Kultr finds it. */
    var musicFolder = ""
    /** Learned on the first save: the start of Navidrome's path and what it is on the connection. */
    var serverPrefix: String?
    var remotePrefix: String?
    /** The SFTP server's key, trusted on the first connection and checked on every later one. */
    var hostKey: String?

    var isComplete: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty && !username.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /** Whether [other] has the same settings, leaving out what Kultr learned by itself. */
    func sameSettings(as other: FileConnection?) -> Bool {
        guard let other else { return false }
        return kind == other.kind && host == other.host && port == other.port && username == other.username && musicFolder == other.musicFolder
    }

    /** "user@host" for showing in Settings. */
    var summary: String {
        guard isComplete else { return "Not set up" }
        if kind == .webdav { return "\(username) · \(URL(string: host)?.host ?? host)" }
        return "\(username)@\(host)\(port == 22 ? "" : ":\(port)")"
    }
}

/** A connection's place to keep things: UserDefaults for the settings, the Keychain for the password. */
@MainActor
enum FileConnectionStore {
    private static let key = "editing.connections"

    private static func all() -> [String: FileConnection] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([String: FileConnection].self, from: data)) ?? [:]
    }

    static func connection(for profileId: String) -> FileConnection? { all()[profileId] }

    static func save(_ connection: FileConnection?, for profileId: String) {
        var list = all()
        list[profileId] = connection
        if let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: key) }
    }

    private static func account(_ profileId: String) -> String { "files|\(profileId)" }

    static func password(for profileId: String) -> String? { Keychain.get(account(profileId)) }

    @discardableResult
    static func setPassword(_ password: String, for profileId: String) -> Bool {
        Keychain.set(password, for: account(profileId))
    }

    static func forget(_ profileId: String) {
        save(nil, for: profileId)
        Keychain.delete(account(profileId))
    }
}
