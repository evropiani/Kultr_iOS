import Citadel
import Foundation
import NIOCore
import NIOSSH

/** A place music files can be written: a server over SFTP or WebDAV, or a folder on this iPhone. */
protocol RemoteFiles: AnyObject {
    /** The size of the file at [path], or nil when there is none. */
    func size(of path: String) async throws -> Int64?
    /** The names in a folder, and whether each is a folder itself. */
    func list(_ path: String) async throws -> [(name: String, isFolder: Bool)]
    /** Puts [local] at [path] in place of what is there, safely: a copy goes up first, and is swapped in at the end. */
    func replace(_ path: String, with local: URL, progress: @escaping @Sendable (Double) -> Void) async throws
    func close() async
}

enum RemotePath {
    static func parent(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        let parent = String(path[..<slash])
        return parent.isEmpty && path.hasPrefix("/") ? "/" : parent
    }

    static func name(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return path }
        return String(path[path.index(after: slash)...])
    }

    static func join(_ folder: String, _ name: String) -> String {
        if folder.isEmpty { return name }
        return folder.hasSuffix("/") ? folder + name : folder + "/" + name
    }

    /** A hidden name next to [path] for the copy being uploaded (Navidrome skips names starting with a dot). */
    static func sibling(_ path: String, _ suffix: String) -> String {
        join(parent(path), ".\(name(path)).\(suffix)")
    }
}

// --------------------------------------------------------------------- SFTP --

/** Trusts the server's key the first time and refuses a different one later. */
private final class HostKeyCheck: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    let expected: String?
    private let lock = NSLock()
    private var _seen: String?

    init(expected: String?) { self.expected = expected }

    var seen: String? {
        lock.lock(); defer { lock.unlock() }
        return _seen
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let key = String(openSSHPublicKey: hostKey)
        lock.lock()
        _seen = key
        lock.unlock()
        if let expected, !expected.isEmpty, expected != key {
            validationCompletePromise.fail(EditError("The server's key has changed since Kultr last connected. If you didn't change the server, someone may be in between. Forget the key in Settings → Song editing to trust the new one."))
        } else {
            validationCompletePromise.succeed(())
        }
    }
}

private struct SendableFile: @unchecked Sendable {
    let file: SFTPFile
}

final class SFTPFiles: RemoteFiles {
    private struct Line {
        let client: SSHClient
        let sftp: SFTPClient
        let key: String?

        func close() async {
            try? await sftp.close()
            try? await client.close()
        }
    }

    private var line: Line
    private var sftp: SFTPClient { line.sftp }
    /** The server's key as it was presented, to remember after the first connection. */
    let hostKey: String?
    private let dial: (String?) async throws -> Line

    private init(line: Line, dial: @escaping (String?) async throws -> Line) {
        self.line = line
        self.dial = dial
        hostKey = line.key
    }

    static func connect(host: String, port: Int, username: String, password: String, trustedKey: String?) async throws -> SFTPFiles {
        let dial = { (key: String?) async throws -> Line in
            try await open(host: host, port: port, username: username, password: password, trustedKey: key)
        }
        return SFTPFiles(line: try await dial(trustedKey), dial: dial)
    }

    private static func open(host: String, port: Int, username: String, password: String, trustedKey: String?) async throws -> Line {
        let check = HostKeyCheck(expected: trustedKey)
        do {
            let client = try await SSHClient.connect(
                host: host.trimmingCharacters(in: .whitespaces),
                port: port,
                authenticationMethod: .passwordBased(username: username, password: password),
                hostKeyValidator: .custom(check),
                reconnect: .never,
                connectTimeout: .seconds(20)
            )
            let sftp = try await client.openSFTP()
            return Line(client: client, sftp: sftp, key: check.seen)
        } catch let error as EditError {
            throw error
        } catch {
            throw EditError("Couldn't sign in to \(host) over SFTP: \(Self.describe(error)). Check the address, port, user name and password.")
        }
    }

    /** What the server answered when it said no. Citadel mostly throws the answer as it is, seldom wrapped. */
    private static func answer(_ error: Error) -> SFTPMessage.Status? {
        if let status = error as? SFTPMessage.Status { return status }
        if case SFTPError.errorStatus(let status) = error { return status }
        return nil
    }

    static func describe(_ error: Error) -> String {
        if let status = answer(error) { return status.message.isEmpty ? "\(status.errorCode)" : status.message }
        let text = String(describing: error)
        return text.count > 120 ? String(text.prefix(120)) + "…" : text
    }

    func size(of path: String) async throws -> Int64? {
        guard let attributes = try? await sftp.getAttributes(at: path) else { return nil }
        return attributes.size.map { Int64($0) }
    }

    func list(_ path: String) async throws -> [(name: String, isFolder: Bool)] {
        let names = try await sftp.listDirectory(atPath: path.isEmpty ? "." : path)
        let components: [SFTPPathComponent] = names.flatMap { $0.components }
        return components.compactMap { component -> (name: String, isFolder: Bool)? in
            let name = component.filename
            guard name != ".", name != ".." else { return nil }
            // POSIX file type bits: 0o040000 is a directory.
            var folder: Bool = component.longname.hasPrefix("d")
            if let permissions = component.attributes.permissions {
                folder = (permissions & 0o170000) == 0o040000
            }
            return (name: name, isFolder: folder)
        }
    }

    func replace(_ path: String, with local: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let data = try Data(contentsOf: local, options: .mappedIfSafe)
        let upload = RemotePath.sibling(path, "kultr-upload")
        let old = RemotePath.sibling(path, "kultr-old")
        try? await sftp.remove(at: upload)
        do {
            let file = try await sftp.openFile(filePath: upload, flags: [.write, .create, .truncate])
            let box = SendableFile(file: file)
            let total = data.count
            let chunk = 32_000
            var sent = 0
            try await withThrowingTaskGroup(of: Int.self) { group in
                var offset = 0
                var inFlight = 0
                while offset < total {
                    if inFlight >= 16, let done = try await group.next() {
                        inFlight -= 1
                        sent += done
                        progress(Double(sent) / Double(max(1, total)))
                    }
                    let end = min(total, offset + chunk)
                    let buffer = ByteBuffer(bytes: data[offset..<end])
                    let at = UInt64(offset)
                    let count = end - offset
                    group.addTask {
                        try await box.file.write(buffer, at: at)
                        return count
                    }
                    offset = end
                    inFlight += 1
                }
                while let done = try await group.next() {
                    sent += done
                    progress(Double(sent) / Double(max(1, total)))
                }
            }
            try await file.close()
            guard let uploaded = try await size(of: upload), uploaded == Int64(total) else {
                throw EditError("The upload didn't arrive whole. Nothing was changed.")
            }
        } catch {
            try? await sftp.remove(at: upload)
            if let error = error as? EditError { throw error }
            throw EditError("Uploading failed: \(Self.describe(error)). Nothing was changed.")
        }
        // From here on it isn't broken off halfway, not even when the editor is closed.
        let swap = FileSwap(files: self, target: path, upload: upload, old: old, bytes: Int64(data.count))
        switch await Task(operation: { await swap.run() }).value {
        case .done: return
        case .unchanged:
            let why = swap.why.map(Self.describe) ?? ""
            throw EditError("The file on the server couldn't be replaced: \(why). Is it writable for this user? Nothing was changed.")
        case .unsure: throw SwapUnsureError()
        }
    }

    func close() async { await line.close() }
}

extension SFTPFiles: SwapFiles {
    func exactSize(_ path: String) async throws -> Int64? {
        do {
            return Int64(try await sftp.getAttributes(at: path).size ?? 0)
        } catch where Self.answer(error)?.errorCode == .noSuchFile {
            return nil
        }
    }

    func rename(_ from: String, to: String) async throws { try await sftp.rename(at: from, to: to) }

    func remove(_ path: String) async throws { try await sftp.remove(at: path) }

    /** Opens the connection again, to the same server with the same key. */
    func reconnect() async throws {
        await line.close()
        line = try await dial(hostKey)
    }
}

// ------------------------------------------------------------------- WebDAV --

final class WebDAVFiles: RemoteFiles {
    private let base: URL
    private let authorization: String
    private let session: URLSession

    init(address: String, username: String, password: String) throws {
        var text = address.trimmingCharacters(in: .whitespaces)
        if !text.contains("://") { text = "https://" + text }
        if !text.hasSuffix("/") { text += "/" }
        guard let url = URL(string: text), url.scheme == "https" || url.scheme == "http" else {
            throw EditError("That WebDAV address doesn't look right. It should start with https://.")
        }
        base = url
        authorization = "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        session = URLSession(configuration: config)
    }

    private func url(_ path: String) -> URL {
        var url = base
        for part in path.split(separator: "/") where !part.isEmpty { url.appendPathComponent(String(part)) }
        return url
    }

    private func request(_ method: String, _ path: String, headers: [String: String] = [:]) -> URLRequest {
        var request = URLRequest(url: url(path))
        request.httpMethod = method
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        return request
    }

    private func check(_ response: URLResponse, _ what: String) throws -> Int {
        guard let http = response as? HTTPURLResponse else { throw EditError("The WebDAV server didn't answer.") }
        if http.statusCode == 401 || http.statusCode == 403 { throw EditError("The WebDAV server didn't accept the user name and password.") }
        return http.statusCode
    }

    private func propfind(_ path: String, depth: Int) async throws -> [DAVEntry]? {
        var request = request("PROPFIND", path, headers: ["Depth": String(depth), "Content-Type": "application/xml"])
        request.httpBody = Data("<?xml version=\"1.0\"?><d:propfind xmlns:d=\"DAV:\"><d:prop><d:getcontentlength/><d:resourcetype/></d:prop></d:propfind>".utf8)
        let (data, response) = try await session.data(for: request)
        let status = try check(response, "list")
        if status == 404 { return nil }
        guard status == 207 || status == 200 else { throw EditError("The WebDAV server answered \(status).") }
        return DAVParser.parse(data)
    }

    func size(of path: String) async throws -> Int64? {
        guard let entries = try await propfind(path, depth: 0), let entry = entries.first, !entry.isFolder else { return nil }
        return entry.length
    }

    func list(_ path: String) async throws -> [(name: String, isFolder: Bool)] {
        guard let entries = try await propfind(path, depth: 1) else { return [] }
        let own = url(path).path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return entries.compactMap { entry -> (name: String, isFolder: Bool)? in
            let decoded = (entry.href.removingPercentEncoding ?? entry.href)
            let itemPath = (URL(string: decoded, relativeTo: base)?.path ?? decoded).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard itemPath != own, !itemPath.isEmpty else { return nil }
            return (name: RemotePath.name(itemPath), isFolder: entry.isFolder)
        }
    }

    func replace(_ path: String, with local: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let upload = RemotePath.sibling(path, "kultr-upload")
        let put = request("PUT", upload, headers: ["Content-Type": "application/octet-stream"])
        let delegate = UploadProgress(progress)
        do {
            let (_, response) = try await session.upload(for: put, fromFile: local, delegate: delegate)
            let status = try check(response, "upload")
            guard (200..<300).contains(status) else { throw EditError("Uploading failed (the server answered \(status)). Nothing was changed.") }
        } catch {
            _ = try? await session.data(for: request("DELETE", upload))
            if error is EditError { throw error }
            throw EditError("Uploading failed: \(SFTPFiles.describe(error)). Nothing was changed.")
        }
        try await Task(operation: { try await self.swapIn(upload, path) }).value
    }

    /**
     * WebDAV replaces in one step, but its answer can get lost, and some
     * servers take the old file away first. So look before saying anything.
     */
    private func swapIn(_ upload: String, _ path: String) async throws {
        let move = request("MOVE", upload, headers: ["Destination": url(path).absoluteString, "Overwrite": "T"])
        /** Nil when it went through, otherwise what the server said. */
        func refused() async throws -> String? {
            let (_, response) = try await session.data(for: move)
            let status = try check(response, "move")
            return (200..<300).contains(status) ? nil : "the server answered \(status)"
        }
        let why: String
        do {
            guard let answer = try await refused() else { return }
            why = answer
        } catch {
            why = (error as? URLError)?.localizedDescription.trimmingCharacters(in: CharacterSet(charactersIn: ".")) ?? SFTPFiles.describe(error)
        }
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(nanoseconds: UInt64(attempt) * 1_500_000_000) }
            var changed: Bool?
            do {
                let there = try await size(of: path) != nil
                let waiting = try await size(of: upload) != nil
                if there {
                    changed = !waiting
                } else if waiting, try await refused() == nil {
                    // The old file is gone and the new one still waited: that finished the job.
                    changed = true
                }
            } catch {
                continue
            }
            guard let changed else { continue }
            if changed { return }
            _ = try? await session.data(for: request("DELETE", upload))
            throw EditError("The file on the server couldn't be replaced: \(why). Nothing was changed.")
        }
        throw SwapUnsureError()
    }

    func close() async {
        session.finishTasksAndInvalidate()
    }
}

private final class UploadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let report: @Sendable (Double) -> Void
    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        if totalBytesExpectedToSend > 0 { report(Double(totalBytesSent) / Double(totalBytesExpectedToSend)) }
    }
}

struct DAVEntry {
    var href = ""
    var length: Int64?
    var isFolder = false
}

/** Reads a WebDAV multistatus answer: each item's address, size and whether it is a folder. */
final class DAVParser: NSObject, XMLParserDelegate {
    private var entries: [DAVEntry] = []
    private var current: DAVEntry?
    private var text = ""

    static func parse(_ data: Data) -> [DAVEntry] {
        let delegate = DAVParser()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = delegate
        parser.parse()
        return delegate.entries
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        switch elementName.lowercased() {
        case "response": current = DAVEntry()
        case "collection": current?.isFolder = true
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch elementName.lowercased() {
        case "href": if current?.href.isEmpty == true { current?.href = value }
        case "getcontentlength": current?.length = Int64(value)
        case "response":
            if let current { entries.append(current) }
            current = nil
        default: break
        }
        text = ""
    }
}

// -------------------------------------------------------------------- local --

/** A file on this iPhone (the library of music on the phone), replaced in place. */
final class LocalFiles: RemoteFiles {
    func size(of path: String) async throws -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value
    }

    func list(_ path: String) async throws -> [(name: String, isFolder: Bool)] { [] }

    func replace(_ path: String, with local: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let target = URL(fileURLWithPath: path)
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        var thrown: Error?
        coordinator.coordinate(writingItemAt: target, options: .forReplacing, error: &coordinationError) { url in
            do {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: local, backupItemName: nil, options: [])
            } catch {
                thrown = error
            }
        }
        if let error = coordinationError ?? thrown {
            throw EditError("The file couldn't be written: \(error.localizedDescription)")
        }
        progress(1)
    }

    func close() async {}
}
