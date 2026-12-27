import Foundation

/**
 * What the devices tell each other. The full description, shared with Kultr
 * on the web and for Android, is docs/KONNEKT.md in the Kultr
 * repository.
 */
enum ConnectProtocol {
    static let version = 1

    /** Songs that travel at once: what was played last and what is up next. */
    static let window = 500
    private static let before = 50

    /** The part of a long queue around the current track. */
    static func windowOf(total: Int, index: Int) -> Range<Int> {
        if total <= window { return 0..<total }
        let from = max(0, min(index - before, total - window))
        return from..<(from + window)
    }

    /** Where the song with `id` is now: at `index` if it still is, else the nearest one with that id. */
    static func place(of id: String, near index: Int, in queue: [String]) -> Int? {
        if queue.indices.contains(index), queue[index] == id { return index }
        return queue.indices.filter { queue[$0] == id }.min { abs($0 - index) < abs($1 - index) }
    }

    /**
     * Finds the songs in this device's library. With `sameLibrary` (both
     * signed in to one Navidrome account) an id is enough, even for a song
     * the copy here hasn't heard of yet. Otherwise ids mean nothing by
     * themselves: the song has to have the same title, or is looked for by
     * title and artist. Nil where this device doesn't have it.
     */
    static func findSongs(_ refs: [SongRef], sameLibrary: Bool, byId: [String: Song], everything: () async -> [Song]) async -> [Song?] {
        var byName: [String: [Song]]?
        var found: [Song?] = []
        for ref in refs {
            let own = byId[ref.id]
            if ref.st != nil {
                found.append(ref.song)
            } else if Visiting.isVisiting(ref.id) {
                // Somebody else's, playing on a device of one's own: only that one has it.
                found.append(nil)
            } else if let own, sameLibrary || plain(own.title) == plain(ref.t) {
                found.append(own)
            } else if sameLibrary {
                found.append(ref.song)
            } else {
                if byName == nil { byName = Dictionary(grouping: await everything()) { name($0.title, $0.artist) } }
                // The same song can be on several albums: the same album first, then the closest length.
                func apart(_ song: Song) -> Double {
                    (plain(song.album) == plain(ref.al) ? 0 : 1000) + abs(Double(song.duration ?? 0) - (ref.d ?? 0))
                }
                found.append(byName?[name(ref.t, ref.a)]?.min { apart($0) < apart($1) })
            }
        }
        return found
    }

    private static func plain(_ text: String?) -> String {
        (text ?? "").precomposedStringWithCompatibilityMapping.lowercased()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func name(_ title: String?, _ artist: String?) -> String { "\(plain(title))\n\(plain(artist))" }
}

/** A song as it travels: enough to find it in the other device's library, or to play it without. */
struct SongRef: Codable, Equatable {
    var id: String
    /** Title, artist, album, seconds. */
    var t: String
    var a: String?
    var al: String?
    var d: Double?
    /** Cover, album and artist ids, and the file's format. */
    var c: String?
    var ai: String?
    var ri: String?
    var sf: String?
    /** Internet radio: the stream's own address. */
    var st: String?
    /** Added by Karousel. */
    var k: Bool?
    /** On a visit: the song's address for the time of the visit, after the order's `b`. */
    var u: String?
    /** On a visit: this song belongs to the device that hears this, not to the one that says it. */
    var v: Bool?

    init(_ song: Song, karousel: Bool = false) {
        id = song.id
        t = song.title
        a = song.artist
        al = song.album
        d = song.duration.map(Double.init)
        c = song.coverArt
        ai = song.albumId
        ri = song.artistId
        sf = song.suffix
        st = song.kultrStreamUrl
        k = karousel ? true : nil
    }

    init(id: String, t: String, a: String? = nil, al: String? = nil, d: Double? = nil, st: String? = nil) {
        self.id = id
        self.t = t
        self.a = a
        self.al = al
        self.d = d
        self.st = st
    }

    /**
     * A song of this device, or one it got from the visit `visit`, as that
     * visit's other device knows it. Its own cover and artist pages mean
     * nothing there; the album does, for asking for its cover only once.
     */
    init(_ song: Song, onVisit visit: String, karousel: Bool = false) {
        self.init(song, karousel: karousel)
        c = nil
        ri = nil
        if let from = song.kultrVisit, from.visit == visit {
            id = from.id
            v = true
        } else if Self.soundsLikeAlac(song) {
            sf = "alac"
        }
    }

    /** Apple Lossless hides in the same files as AAC, and few devices play it. Nobody makes AAC with a bitrate like that. */
    private static func soundsLikeAlac(_ song: Song) -> Bool {
        ["m4a", "mp4"].contains((song.suffix ?? "").lowercased()) && (song.bitRate ?? 0) > 500
    }

    var isFine: Bool {
        guard let st = st?.lowercased() else { return true }
        return st.hasPrefix("https://") || st.hasPrefix("http://")
    }

    /**
     * What came along with an order on `visit`, as a song to be played from
     * there. `base` is what the addresses in that order begin with, `cover`
     * the song whose cover stands for the whole album.
     */
    func visitor(_ visit: String, base: String?, cover: String? = nil) -> Song {
        let link = u.map { (base ?? "") + $0 }.flatMap { Visiting.isShared($0) ? $0 : nil }
        var song = Song(
            id: "\(Visiting.prefix)\(visit):\(id)", title: t, album: al, artist: a,
            coverArt: st == nil ? "\(Visiting.cover)\(visit):\(cover ?? id)" : nil,
            suffix: sf, duration: d.map { Int($0.rounded()) }, kultrStreamUrl: st
        )
        song.kultrVisit = Visiting(visit: visit, id: id, album: ai, link: link)
        return song
    }

    /** A song made from what travelled, for a library that doesn't have it (yet). */
    var song: Song {
        Song(
            id: id, title: t, album: al, artist: a, albumId: ai, artistId: ri, coverArt: c, suffix: sf,
            duration: d.map { Int($0.rounded()) }, kultrStreamUrl: st
        )
    }

    /** The same with only its name, for a song that isn't in this library: covers and pages wouldn't open. */
    var stranger: Song {
        Song(id: id, title: t, album: al, artist: a, duration: d.map { Int($0.rounded()) }, kultrStreamUrl: st)
    }
}

/** Where a song comes from that belongs to the other device of a visit. */
struct Visiting: Codable, Hashable {
    var visit: String
    /** Its id over there. */
    var id: String
    var album: String?
    /** An address on its server that works without a login. */
    var link: String?

    /** Songs that belong to the other device of a visit have ids of their own here, so none is taken for one of this library. */
    static let prefix = "konnekt:"
    /** And so do their covers: `konnekt-cover:<visit>:<song>`. */
    static let cover = "konnekt-cover:"

    static func isVisiting(_ id: String) -> Bool { id.hasPrefix(prefix) }

    /** The visit and the song a cover's id stands for, or nil when it isn't a visitor's. */
    static func cover(of id: String?) -> (visit: String, song: String)? {
        guard let id, id.hasPrefix(cover) else { return nil }
        let parts = id.dropFirst(cover.count).split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
    }

    /** The only addresses taken from somebody else: songs in a share link of Navidrome. */
    static func isShared(_ link: String) -> Bool {
        link.range(of: #"^https?://[^/?#\s]+(?:/[^?#\s]*)?/share/s/[\w-]+\.[\w-]+\.[\w-]+$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /** The id by which the other device of `visit` (nil: a device of one's own) knows `song`. */
    static func wireId(_ song: Song, _ visit: String?) -> String {
        guard let visit, let from = song.kultrVisit, from.visit == visit else { return song.id }
        return from.id
    }
}

/** Songs ready to travel; `base` is what the addresses in them begin with, on a visit. */
struct Packed {
    var refs: [SongRef]
    var base: String?
}

/** What a signed-in device hands to a new one: everything it needs to sign in to the same server. */
struct PassedLogin: Codable, Equatable {
    /** The server's address, with http or https. */
    var url: String
    var user: String
    var pass: String
    /** `plain` when the server takes no tokens. */
    var auth: String?
    /** What the person calls the server. */
    var name: String?

    /** The login that was in a box, or nil when that isn't one. */
    static func read(_ data: Data) -> PassedLogin? {
        guard var login = try? JSONDecoder().decode(PassedLogin.self, from: data), !login.user.isEmpty,
              login.url.range(of: #"^https?://[^/\s]+"#, options: [.regularExpression, .caseInsensitive]) != nil
        else { return nil }
        login.auth = login.auth == "plain" ? "plain" : "token"
        login.name = login.name.flatMap { $0.isEmpty ? nil : String($0.prefix(100)) }
        return login
    }
}

/**
 * One message of any kind. Every message has its kind `k`, the sender's
 * session `s` and a number `n` that only goes up; the rest depends on the
 * kind, and `isComplete` says whether all of it is there.
 */
struct ConnectMessage: Codable, Equatable {
    var k: String
    var s = ""
    var n = 0

    // hello, ask
    var v: Int?
    /** The device; in an order, the song expected at `i`. */
    var id: String?
    var name: String?
    var os: String?
    /** The public key of this session, or of whoever made `box`. */
    var pub: String?
    /** `n`: found through the Navidrome account, so ids mean the same on both. */
    var lib: String?
    var ask: Bool?

    // state, queue
    /** `playing`, `paused`, `loading` or `idle`. */
    var p: String?
    var i: Int?
    var total: Int?
    /** Position and length in milliseconds. */
    var pos: Double?
    var dur: Double?
    /** 0 to 100, or absent when that device can't change it. */
    var vol: Double?
    var shuffle: Bool?
    var karousel: Bool?
    /** `off`, `all` or `one`. */
    var repeats: String?
    var src: String?
    var song: SongRef?
    /** Where in the whole queue `songs` begins. */
    var from: Int?
    var songs: [SongRef]?

    // watch
    var on: Bool?

    // cmd, done, moved, removed, allow, deny, login, used
    /** The session (cmd, done) or device (the others) it is meant for. */
    var to: String?
    var c: Int?
    var order: String?
    var dest: Int?
    var at: String?
    var play: Bool?
    var ok: Bool?
    var missing: Int?
    var why: String?
    var box: String?

    // on a visit: orders with songs; pic; rtc
    /** What the addresses in `songs` begin with. */
    var b: String?
    /** A small JPEG as base64url. */
    var d: String?
    /** What WebRTC wants the other end to know: an offer here, or the answer to it in `a`. `c` says which attempt it is. */
    var o: String?

    // ask, check, allow, deny
    /** Which question to be let in it is about. Absent from Kultr up to 2.4, which can't be let in any more. */
    var q: String?
    /** The 16 random bytes `q` was made from, shown together with `pub` once a linked device has answered. */
    var r: String?
    /** When the answer was given, and the answer: 32 bytes only the group's devices can work out. */
    var t: Int?
    var a: String?

    init(_ kind: String) { k = kind }

    private enum CodingKeys: String, CodingKey {
        case k, s, n, v, id, name, os, pub, lib, ask, p, i, total, pos, dur, vol, shuffle, karousel
        case repeats = "repeat"
        case src, song, from, songs, on, to, c
        case order = "do"
        case dest, at, play, ok, missing, why, box, b, d, o, q, r, t, a
    }

    /** Only linked devices can make a message, but a newer Kultr may say things this one doesn't know. */
    var isComplete: Bool {
        guard !s.isEmpty else { return false }
        let songsFit = songs.map { $0.count <= ConnectProtocol.window && $0.allSatisfy(\.isFine) } ?? false
        switch k {
        case "hello": return id != nil && name != nil && os != nil && pub != nil
        case "ask":
            guard id != nil, name != nil, os != nil else { return false }
            guard q != nil else { return pub != nil }
            return Self.isKey(q, 43) && (pub == nil || (Self.isKey(r, 22) && t != nil))
        case "check": return to != nil && Self.isKey(q, 43) && Self.isKey(a, 43) && t != nil
        case "state": return p != nil && repeats != nil && src != nil && i != nil && total != nil && pos != nil && dur != nil && song?.isFine != false
        case "queue": return from != nil && total != nil && i != nil && songsFit
        case "watch": return on != nil
        case "done": return to != nil && c != nil && ok != nil
        case "moved": return to != nil && pub != nil && box != nil
        case "allow": return to != nil && q != nil && pub != nil && box != nil
        case "removed": return to != nil
        case "deny": return to != nil && q != nil
        case "bye", "nap": return true
        case "art", "pic": return id != nil
        case "rtc": return to != nil && c != nil && (o != nil || a != nil)
        case "knock": return id != nil && name != nil && os != nil && Self.isKey(pub, 87)
        case "welcome": return to != nil && id != nil && name != nil && os != nil && Self.isKey(pub, 87)
        // Without a box: the person there said no.
        case "login": return to != nil
        case "used": return to != nil && ok != nil
        case "cmd":
            guard to != nil, c != nil, let order else { return false }
            switch order {
            case "seek": return pos != nil
            case "volume": return vol != nil
            case "jump", "remove": return i != nil && id != nil
            case "move": return i != nil && dest != nil && id != nil
            case "add": return at != nil && songsFit
            case "start": return i != nil && src != nil && songsFit
            case "load": return i != nil && pos != nil && src != nil && repeats != nil && songsFit
            default: return true
            }
        default: return false
        }
    }

    private static func isKey(_ text: String?, _ letters: Int) -> Bool {
        guard let text = text?.utf8, text.count == letters else { return false }
        return text.allSatisfy { (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || $0 == 0x2D || $0 == 0x5F }
    }

    // ---------------------------------------------------------- orders --

    /** An order without anything more to say: play, pause, next, previous, mix, shuffle, repeat, clear; and give, on a visit. */
    static func order(_ what: String) -> ConnectMessage {
        var message = ConnectMessage("cmd")
        message.order = what
        return message
    }

    static func seek(_ ms: Double) -> ConnectMessage {
        var message = order("seek")
        message.pos = ms.rounded()
        return message
    }

    static func volume(_ percent: Double) -> ConnectMessage {
        var message = order("volume")
        message.vol = percent.rounded()
        return message
    }

    /** Places in the queue come with the song's id: when it has moved since, that song is looked for. */
    static func jump(_ index: Int, id: String) -> ConnectMessage {
        var message = order("jump")
        message.i = index
        message.id = id
        return message
    }

    static func remove(_ index: Int, id: String) -> ConnectMessage {
        var message = jump(index, id: id)
        message.order = "remove"
        return message
    }

    static func move(_ index: Int, id: String, dest: Int) -> ConnectMessage {
        var message = jump(index, id: id)
        message.order = "move"
        message.dest = dest
        return message
    }

    static func add(_ songs: Packed, next: Bool) -> ConnectMessage {
        var message = order("add")
        message.songs = songs.refs
        message.b = songs.base
        message.at = next ? "next" : "end"
        return message
    }

    /** Play these as if picked on that device. */
    static func start(_ songs: Packed, index: Int, source: String) -> ConnectMessage {
        var message = order("start")
        message.songs = songs.refs
        message.b = songs.base
        message.i = index
        message.src = source
        return message
    }

    /** Take over a queue as it is, order, place and all. */
    static func load(_ songs: Packed, index: Int, positionMs: Int64, play: Bool, source: String, repeats: String) -> ConnectMessage {
        var message = start(songs, index: index, source: source)
        message.order = "load"
        message.pos = Double(positionMs)
        message.play = play
        message.repeats = repeats
        return message
    }
}
