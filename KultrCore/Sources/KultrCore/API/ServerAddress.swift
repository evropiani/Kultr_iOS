import Foundation

/**
 * What somebody types as their server's address, and where that may lead.
 * The same in Kultr on the web and for Android.
 */
enum ServerAddress {
    /** Navidrome's own port, for an address without one. */
    private static let port = 4533

    /**
     * The addresses to try, best first. With a scheme there is only the one;
     * without, https comes first. Copied from the browser, the address of
     * Navidrome's own page leads to the server too.
     */
    static func candidates(_ typed: String) -> [String] {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if let end = text.firstIndex(where: { $0 == "?" || $0 == "#" }) { text = String(text[..<end]) }
        trimSlashes(&text)
        if text.hasSuffix("/app") {
            text.removeLast(4)
            trimSlashes(&text)
        }
        var scheme: String?
        if let found = text.range(of: "^https?://+", options: [.regularExpression, .caseInsensitive]) {
            scheme = text[found].lowercased().hasPrefix("https") ? "https" : "http"
            text.removeSubrange(found)
        }
        // No spaces, nothing that is another kind of address, and a host in front.
        let host = #"^([^\s/:@]+|\[[0-9a-f:.]+\])(:\d{1,5})?(/\S*)?$"#
        guard text.range(of: host, options: [.regularExpression, .caseInsensitive]) != nil else { return [] }
        if let scheme { return ["\(scheme)://\(text)"] }
        var all = ["https://\(text)", "http://\(text)"]
        let slash = text.firstIndex(of: "/") ?? text.endIndex
        if text[..<slash].range(of: #":\d+$"#, options: .regularExpression) == nil {
            all.append("http://\(text[..<slash]):\(port)\(text[slash...])")
        }
        return all
    }

    private static func trimSlashes(_ text: inout String) {
        while text.hasSuffix("/") { text.removeLast() }
    }

    /** An address as people say it: without the scheme, and the port only when it was given. */
    static func spoken(_ url: String) -> String {
        var text = url.replacingOccurrences(of: "^https?://", with: "", options: [.regularExpression, .caseInsensitive])
        trimSlashes(&text)
        return text
    }

    /** Whether what is said to `url` can be read on the way there. */
    static func isPlain(_ url: String) -> Bool { url.lowercased().hasPrefix("http://") }
}

/** A server that answered, before anybody signed in to it. */
struct FoundServer: Equatable {
    var url: String
    var type: String?
    var version: String?

    /** "Navidrome, version 0.58.0" */
    var about: String {
        let kind = type.flatMap { $0.isEmpty ? nil : $0.prefix(1).uppercased() + $0.dropFirst() }
        // "0.58.0 (9dbe0c18)" is for developers; people know the first part.
        let number = (version ?? "").split(whereSeparator: { $0.isWhitespace || $0 == "(" }).first.map(String.init)
        var text = kind ?? (number == nil ? "Server" : "Subsonic")
        if let number { text += ", version \(number)" }
        return ServerAddress.isPlain(url) ? "\(text) · not encrypted" : text
    }

    /** What a server says about itself while it refuses, or nil when this isn't a Subsonic server's answer. */
    static func read(_ data: Data, at url: String) -> FoundServer? {
        struct Answer: Decodable {
            struct Body: Decodable {
                let type: String?
                let serverVersion: String?
            }
            let body: Body
            enum CodingKeys: String, CodingKey { case body = "subsonic-response" }
        }
        guard let body = try? JSONDecoder().decode(Answer.self, from: data).body else { return nil }
        return FoundServer(url: url, type: body.type, version: body.serverVersion)
    }
}

/** Asks for a sign of life. Without a login every Subsonic server refuses, and says what it is while it does. */
struct ServerFinder {
    let session: URLSession
    let userAgent: String

    private static let patience = 8.0

    /** The server at what was typed. Every address it can mean is asked at once, and the best that answers counts. */
    func find(_ typed: String) async throws -> FoundServer {
        let said = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let addresses = ServerAddress.candidates(typed)
        if addresses.isEmpty { throw NetworkError(message: "“\(said)” isn’t an address. It looks like music.example.com or 192.168.1.10:4533.") }
        let asked = addresses.map { address in Task { try await ask(address, said: ServerAddress.spoken(said)) } }
        defer { asked.forEach { $0.cancel() } }
        var problem: Problem?
        for answer in asked {
            do {
                return try await answer.value
            } catch let error as Problem {
                // "Not a music server" says more than "nobody there".
                if problem == nil || (problem?.nobody == true && !error.nobody) { problem = error }
            }
        }
        throw NetworkError(message: problem?.text ?? "Unknown error")
    }

    private struct Problem: Error {
        var text: String
        var nobody: Bool
    }

    private func ask(_ url: String, said: String) async throws -> FoundServer {
        guard var parts = URLComponents(string: "\(url)/rest/ping") else { throw Problem(text: "“\(said)” isn’t an address.", nobody: false) }
        parts.queryItems = [URLQueryItem(name: "v", value: API_VERSION), URLQueryItem(name: "c", value: CLIENT_NAME), URLQueryItem(name: "f", value: "json")]
        guard let address = parts.url else { throw Problem(text: "“\(said)” isn’t an address.", nobody: false) }
        var request = URLRequest(url: address, timeoutInterval: Self.patience)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.data(for: request)
            if let found = FoundServer.read(data, at: url) { return found }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            throw Problem(text: status < 400 ? "Something answers at “\(said)”, but not a music server." : "Something answers at “\(said)”, but not a music server (error \(status)).", nobody: false)
        } catch let error as Problem {
            throw error
        } catch {
            throw Problem(text: Self.explain(error, said), nobody: true)
        }
    }

    private static func explain(_ error: Error, _ said: String) -> String {
        switch (error as? URLError)?.code {
        case .notConnectedToInternet: return describeError(error)
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
             .serverCertificateHasUnknownRoot, .clientCertificateRejected, .clientCertificateRequired:
            return describeError(error)
        default: return "There’s no server at “\(said)”. Check the spelling, and that you’re on the right network."
        }
    }
}
