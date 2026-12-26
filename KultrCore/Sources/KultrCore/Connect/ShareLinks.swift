import Foundation

/** What a share link on a Navidrome server is made of, and where another device finds that server. */
enum ShareLinks {
    /** A server that refuses says so in a text, often with "200 OK". */
    static func isMusic(_ type: String?) -> Bool {
        guard let type = type?.lowercased() else { return true }
        return !["json", "xml", "html", "text"].contains { type.contains($0) }
    }

    private struct Claims: Decodable {
        let id: String
    }

    /** The songs' own addresses in a share: Navidrome lists them as a playlist, and each says in its token which song it is. */
    static func addresses(in playlist: String, server: String) -> [String: String] {
        var found: [String: String] = [:]
        for line in playlist.split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            guard !line.contains(where: \.isWhitespace), let at = line.range(of: "/share/s/") else { continue }
            let token = String(line[at.upperBound...])
            let parts = token.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 3, token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }),
                  let claims = ConnectCrypto.bytes(base64url: String(parts[1])),
                  let id = try? JSONDecoder().decode(Claims.self, from: claims).id
            else { continue }
            found[id] = "\(publicBase(server, String(line[..<at.lowerBound])))/share/s/\(token)"
        }
        return found
    }

    /**
     * Where the other device finds the server: at the address the server
     * gives for sharing, unless that is one only this network knows (or plain
     * http where Kultr itself uses https), as with a proxy in front that
     * isn't set up for it. Then at the one Kultr uses.
     */
    static func publicBase(_ mine: String, _ given: String) -> String {
        let own = mine.hasSuffix("/") ? String(mine.dropLast()) : mine
        guard let here = address(mine), let there = address(given) else { return own }
        let same = here.host == there.host && here.port == there.port
        return same || isPrivate(there.host) || (here.https && !there.https) ? own : given
    }

    private static func address(_ text: String) -> (host: String, port: Int, https: Bool)? {
        guard let parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parts.host?.lowercased(), !host.isEmpty
        else { return nil }
        return (host, parts.port ?? (scheme == "https" ? 443 : 80), scheme == "https")
    }

    static func isPrivate(_ host: String) -> Bool {
        if host.contains(":") || !host.contains(".") { return true }
        if [".local", ".lan", ".home", ".internal"].contains(where: host.hasSuffix) { return true }
        let numbers = host.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard numbers.count == 4, let a = numbers[0], let b = numbers[1], numbers[2] != nil, numbers[3] != nil else { return false }
        return a == 127 || a == 10 || (a == 192 && b == 168) || (a == 169 && b == 254) || (a == 172 && (16...31).contains(b))
            || (a == 100 && (64...127).contains(b)) || a == 0
    }

    /** The server an address leads to, for remembering whether it can be reached. */
    static func server(of link: String) -> String? {
        address(link).map { "\($0.https ? "https" : "http")://\($0.host):\($0.port)" }
    }
}
