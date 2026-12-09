import Foundation
import Observation

/** A song's file as it was before an edit, kept on this iPhone for a week so the edit can be undone. */
struct EditBackup: Codable, Identifiable, Hashable {
    var id: String
    var profileId: String
    var songId: String
    var title: String
    var artist: String?
    /** Where the file is: a path on the file connection, or on this iPhone for music on the phone. */
    var remotePath: String
    var local: Bool
    var fileName: String
    var date: Date
    var size: Int64
}

/** The originals of edited songs. Each is deleted after [keepDays] days. */
@MainActor
@Observable
final class EditBackups {
    static let keepDays = 7

    private(set) var items: [EditBackup] = []
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private var listURL: URL { directory.appendingPathComponent("backups.json") }

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        directory = base.appendingPathComponent("edit-backups", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Originals can be big; they stay out of iCloud backups.
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        if let data = try? Data(contentsOf: listURL), let saved = try? JSONDecoder().decode([EditBackup].self, from: data) {
            items = saved
        }
        purge()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(items) { try? data.write(to: listURL, options: .atomic) }
    }

    func fileURL(_ backup: EditBackup) -> URL { directory.appendingPathComponent(backup.fileName) }

    func expiry(_ backup: EditBackup) -> Date {
        backup.date.addingTimeInterval(TimeInterval(Self.keepDays * 24 * 3600))
    }

    /** Keeps a copy of [original] (a file that is about to be replaced). */
    @discardableResult
    func add(original: URL, song: Song, profileId: String, remotePath: String, local: Bool) throws -> EditBackup {
        let id = UUID().uuidString
        let ext = original.pathExtension.isEmpty ? "bin" : original.pathExtension
        let name = "\(id).\(ext)"
        let target = directory.appendingPathComponent(name)
        try FileManager.default.copyItem(at: original, to: target)
        let size = (try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? NSNumber)?.int64Value ?? 0
        let backup = EditBackup(
            id: id, profileId: profileId, songId: song.id, title: song.title, artist: song.artist,
            remotePath: remotePath, local: local, fileName: name, date: Date(), size: size
        )
        items.insert(backup, at: 0)
        persist()
        return backup
    }

    func remove(_ backup: EditBackup) {
        try? FileManager.default.removeItem(at: fileURL(backup))
        items.removeAll { $0.id == backup.id }
        persist()
    }

    /** Deletes the copies older than a week (and files the list no longer knows). */
    func purge() {
        let now = Date()
        for backup in items where expiry(backup) < now { try? FileManager.default.removeItem(at: fileURL(backup)) }
        items.removeAll { expiry($0) < now }
        let known = Set(items.map { $0.fileName } + ["backups.json"])
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for file in files where !known.contains(file) { try? FileManager.default.removeItem(at: directory.appendingPathComponent(file)) }
        persist()
    }

    var totalBytes: Int64 { items.reduce(0) { $0 + $1.size } }
}
