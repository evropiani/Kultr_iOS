import CryptoKit
import XCTest
@testable import KultrCore

/** Konnekt: the locks, against the values every Kultr has to arrive at, and what the devices say to each other. */
final class ConnectTests: XCTestCase {
    /** tests/connect-vectors.json in the Kultr repository, made by an implementation of its own. */
    private static let vectorsText = """
    {
        "room": "uLhHQJYDqcttC-nj8tUO4vIr59vZIFkiaQy0-VNGhVE",
        "message": {
            "k": "watch",
            "s": "session",
            "n": 1,
            "on": true
        },
        "sealed": "gq_Kz6U7FVrxQAAcX_L8VV-g0zcKnklW4fFOyftYD9WipASWzfnSoRHnmjetJspN76Jg0qCxufuQ52SxeK-hnzSzwelYi1JI",
        "linkSealed": "lq_Kz6U7FVrxQAAcXUo8i1K-DO3YRKIt0EwuisNpjuv4wSKXsw0gKpyENkWFYgGgxYqGBlPl2i3vVMHnxkqqFTAGUB3XWZfM",
        "askerPub": "BNXpapSLlivzZYDp4atw52-qEFDEb1TQ_hThrWeK3B0_geV8Z4TVngYgpnYEXx2cHsKUnQhCxtZfrgK4gutHvqE",
        "giverPub": "BE4vkm59Jj8SnKOKrVvOFSkSx_zvUeS7wcuzoy2MMG4Ir7ZMQfPT-0r--RSXJo5q2TcFvnDJD25Ug8unkE8zQKE",
        "r": "9Je4WrvLezOlU9cOWHEV5A",
        "question": "vF-s2fGF8XBC8Tpy-GS4iTRTqJXMvuCmuFnSImIFAgc",
        "step": 2966666,
        "answer": "8tlDDP3HAuAwaj0LVgUi_OQWDTtED1FcEPkzQAN9WSE",
        "number": "749310",
        "boxed": {
            "s": "group secret",
            "p": "link key"
        },
        "box": "q_Kz6U7FVrxQAAcXhvttnTvPNUzvDs3Fnl9aFe6uW5ZvAkdeFQNe0u1Kr7hlgRTjb039zahGdS0-VQY34UHu",
        "code": "K7QM2XPD9FTA",
        "codeRoom": "M13Iy4atA5XbWi6ihHktn5SOdvOx9qQQjYe7ne3wdoI",
        "codeLinkKey": "9W5s49vD3_Mn3IBdmKLg0gB_BNVHmTq4xb5pupU2t2U",
        "visitCode": "K7QM2XPD",
        "visitRoom": "eYEEQsYoqOeeZxcJYpPRSTXPTjQV2zMEJQKZq8YuwGY",
        "visitLinkKey": "q1PwSI9haHCQtz80X3LnLxKwlgh6bOYnkIdjWFfBB7c",
        "hostPub": "BBByDbh039Q3lp2Gj8RliAC_UGfslyPAHa-BxU1GvaH8rouvklYegjz6E_xsfqdC5q0y7GT9xHLiVwi9N6IoSYQ",
        "visitSecret": "7hqOURSOVlLnOsfbv9OCyfDfgpcoZZkgHeUmiyd9sKg",
        "loginCode": "K7QM2XPD9F",
        "loginRoom": "54ktU0XPTtQDDYH5OATR4lSRcpLxW6_7-5l2URC9oBo",
        "loginLinkKey": "XhCIf4kR-1fP6eAETLtA7zkBi9YBLXplVl_iwhcAmRI",
        "loginSecret": "C0yifyB7OVJyybdTC-yuu8x-6v7EagQ22G0uAKPAxio",
        "login": {"url": "https://music.example.com", "user": "mia", "pass": "pässwort", "auth": "token", "name": "Home"},
        "loginBox": "q_Kz6U7FVrxQAAcXACveQsjr0sHyrk0u781JmXbKsGwhyfkyohL5wHQcSapu4KAJVFyqb7aelfI7RoAgD85jLKWwcDtqszN5Vuzkd6EFmnJs0KC1Iio0Wo1N0KwmuFYgIhXvTJpXJWjFaZIwgoHqBCUBr-J9O79CNW-DbQ"
    }
    """

    private struct Vectors: Decodable {
        struct Handover: Decodable, Equatable { let s: String; let p: String }
        let room, sealed, linkSealed, askerPub, giverPub, r, question, answer, number, box, code, codeRoom, codeLinkKey: String
        let visitCode, visitRoom, visitLinkKey, hostPub, visitSecret: String
        let loginCode, loginRoom, loginLinkKey, loginSecret, loginBox: String
        let login: PassedLogin
        let step: Int
        let message: ConnectMessage
        let boxed: Handover
    }

    private var vectors: Vectors { get throws { try JSONDecoder().decode(Vectors.self, from: Data(Self.vectorsText.utf8)) } }

    /** The bytes the vectors are made from: nothing secret, just the same everywhere. */
    private func seed(_ name: String) -> Data { Data(SHA256.hash(data: Data("kultr test \(name)".utf8))) }

    /** As the other apps write it, letter by letter. */
    private let messageText = Data(#"{"k":"watch","s":"session","n":1,"on":true}"#.utf8)

    func testLocksAreTheSameEverywhere() throws {
        let v = try vectors
        XCTAssertEqual(ConnectCrypto.room(of: seed("group")), v.room)
        let group = ConnectLock.group(secret: seed("group"))
        let link = ConnectLock.link(room: v.room, key: seed("link"))
        let nonce = Data(seed("nonce").prefix(12))
        XCTAssertEqual(try group.seal(messageText, nonce: nonce), v.sealed)
        XCTAssertEqual(try link.seal(messageText, nonce: nonce), v.linkSealed)
        XCTAssertEqual(group.read(v.sealed), v.message)
        XCTAssertEqual(link.read(v.linkSealed), v.message)
        XCTAssertNil(group.open(v.linkSealed))
        XCTAssertNil(link.open(v.sealed))
        XCTAssertNil(ConnectLock.group(secret: seed("other")).open(v.sealed))
        XCTAssertNil(group.open(String(v.sealed.dropLast(2)) + (v.sealed.hasSuffix("AA") ? "BB" : "AA")))
        XCTAssertEqual(group.read(try group.seal(v.message)), v.message)
    }

    func testBoxesOpenOnlyForTheirDevice() throws {
        let v = try vectors
        let asker = try P256.KeyAgreement.PrivateKey(rawRepresentation: seed("asker"))
        XCTAssertEqual(ConnectCrypto.publicText(asker), v.askerPub)
        let opened = try ConnectCrypto.open(box: v.box, giver: v.giverPub, for: "device-1", with: asker)
        XCTAssertEqual(try JSONDecoder().decode(Vectors.Handover.self, from: opened), v.boxed)
        XCTAssertThrowsError(try ConnectCrypto.open(box: v.box, giver: v.giverPub, for: "device-2", with: asker))
        let made = try ConnectCrypto.box(for: "a", asker: v.askerPub, Data("hello".utf8))
        XCTAssertEqual(try ConnectCrypto.open(box: made.box, giver: made.pub, for: "a", with: asker), Data("hello".utf8))
    }

    func testNumbersNobodyCanChoose() throws {
        let v = try vectors
        let r = try XCTUnwrap(ConnectCrypto.bytes(base64url: v.r))
        XCTAssertEqual(ConnectCrypto.commitment(v.askerPub, r), v.question)
        let answer = ConnectCrypto.checkAnswer(seed("group"), v.question, step: v.step)
        XCTAssertEqual(ConnectCrypto.base64url(answer), v.answer)
        XCTAssertEqual(ConnectCrypto.checkNumber(v.question, r, answer), v.number)
        XCTAssertEqual(ConnectCrypto.showNumber(v.number), "749 310")
        // Another group, another time and another key give something else.
        XCTAssertNotEqual(ConnectCrypto.checkAnswer(seed("other"), v.question, step: v.step), answer)
        XCTAssertNotEqual(ConnectCrypto.checkAnswer(seed("group"), v.question, step: v.step + 1), answer)
        XCTAssertNotEqual(ConnectCrypto.commitment(v.giverPub, r), v.question)
    }

    func testTheDoorIsntRushed() {
        var keeper = Doorkeeper()
        let start = Date(timeIntervalSince1970: Double(Doorkeeper.step(at: Date(timeIntervalSince1970: 1_780_000_000))) * 600)
        for i in 0..<Doorkeeper.questions { XCTAssertTrue(keeper.hears("q\(i)", now: start.addingTimeInterval(Double(i) / 1000))) }
        XCTAssertFalse(keeper.hears("one more", now: start + 1))
        XCTAssertTrue(keeper.hears("q3", now: start + 1), "asking the same again is free")
        XCTAssertTrue(keeper.hears("one more", now: start + 600.5), "after a while there is room again")
        let step = Doorkeeper.step(at: start)
        XCTAssertTrue(Doorkeeper.timely(step, now: start + 600) && Doorkeeper.timely(step, now: start - 0.001))
        XCTAssertFalse(Doorkeeper.timely(step, now: start + 1200) || Doorkeeper.timely(step, now: start - 600.001))
        XCTAssertFalse(Doorkeeper.timely(.max) || Doorkeeper.timely(.min))
    }

    func testQuestionsAtTheDoorAreWhole() throws {
        func fits(_ text: String) throws -> Bool { try JSONDecoder().decode(ConnectMessage.self, from: Data(text.utf8)).isComplete }
        let v = try vectors
        let ask = #""k":"ask","s":"x","n":1,"id":"d","name":"Phone","os":"ios""#
        XCTAssertTrue(try fits(#"{\#(ask),"q":"\#(v.question)"}"#))
        XCTAssertTrue(try fits(#"{\#(ask),"q":"\#(v.question)","pub":"\#(v.askerPub)","r":"\#(v.r)","t":2966666}"#))
        XCTAssertFalse(try fits(#"{\#(ask),"q":"\#(v.question)","pub":"\#(v.askerPub)"}"#))
        XCTAssertFalse(try fits(#"{\#(ask),"q":"short"}"#))
        XCTAssertFalse(try fits(#"{\#(ask)}"#))
        XCTAssertTrue(try fits(#"{\#(ask),"pub":"\#(v.askerPub)"}"#), "an old Kultr, to say that it is one")
        XCTAssertTrue(try fits(#"{"k":"check","s":"x","n":1,"to":"d","q":"\#(v.question)","t":1,"a":"\#(v.answer)"}"#))
        XCTAssertFalse(try fits(#"{"k":"check","s":"x","n":1,"to":"d","q":"\#(v.question)","t":1,"a":"\#(v.answer)="}"#))
        XCTAssertFalse(try fits(#"{"k":"deny","s":"x","n":1,"to":"d"}"#))
    }

    func testCodes() throws {
        let v = try vectors
        let link = ConnectCrypto.link(ofCode: v.code)
        XCTAssertEqual(link.room, v.codeRoom)
        XCTAssertEqual(ConnectCrypto.base64url(link.key), v.codeLinkKey)
        let code = ConnectCrypto.newCode()
        XCTAssertEqual(ConnectCrypto.readCode(" \(ConnectCrypto.showCode(code).lowercased()) "), TypedCode(kind: .link, code: code))
        XCTAssertEqual(ConnectCrypto.showCode("K7QM2XPD9FTA"), "K7QM-2XPD-9FTA")
        XCTAssertNil(ConnectCrypto.readCode("K7QM-2XPD-9FT"))
        XCTAssertNil(ConnectCrypto.readCode("K7QM-2XPD-9FT0"))
        XCTAssertEqual(ConnectCrypto.codeAlphabet.count, 32)
    }

    func testVisitCodes() throws {
        let v = try vectors
        let door = ConnectCrypto.link(ofCode: v.visitCode, .visit)
        XCTAssertEqual(door.room, v.visitRoom)
        XCTAssertEqual(ConnectCrypto.base64url(door.key), v.visitLinkKey)
        let guest = try P256.KeyAgreement.PrivateKey(rawRepresentation: seed("asker"))
        let host = try P256.KeyAgreement.PrivateKey(rawRepresentation: seed("host"))
        XCTAssertEqual(ConnectCrypto.publicText(host), v.hostPub)
        for (mine, theirs) in [(guest, v.hostPub), (host, v.askerPub)] {
            let secret = try ConnectCrypto.visitSecret(mine, theirs: theirs, guest: v.askerPub, host: v.hostPub, door: door.key)
            XCTAssertEqual(ConnectCrypto.base64url(secret), v.visitSecret)
        }
        XCTAssertThrowsError(try ConnectCrypto.visitSecret(guest, theirs: "nonsense", guest: v.askerPub, host: v.hostPub, door: door.key))

        let code = ConnectCrypto.newCode(.visit)
        for way in [ConnectCrypto.showCode(code).lowercased(), ConnectCrypto.address(ofCode: code), "kultr://konnekt/\(code)", " KULTR://KONNEKT/\(code.lowercased())?x=1"] {
            XCTAssertEqual(ConnectCrypto.readCode(way), TypedCode(kind: .visit, code: code), way)
        }
        XCTAssertNil(ConnectCrypto.readCode("https://evropiani.com/"))
        XCTAssertNil(ConnectCrypto.readCode(""))
    }

    func testPassingALoginOn() throws {
        let v = try vectors
        let door = ConnectCrypto.link(ofCode: v.loginCode, .login)
        XCTAssertEqual(door.room, v.loginRoom)
        XCTAssertEqual(ConnectCrypto.base64url(door.key), v.loginLinkKey)
        let giver = try P256.KeyAgreement.PrivateKey(rawRepresentation: seed("asker"))
        let taker = try P256.KeyAgreement.PrivateKey(rawRepresentation: seed("host"))
        for (mine, theirs) in [(giver, v.hostPub), (taker, v.askerPub)] {
            let secret = try ConnectCrypto.loginSecret(mine, theirs: theirs, giver: v.askerPub, taker: v.hostPub, door: door.key)
            XCTAssertEqual(ConnectCrypto.base64url(secret), v.loginSecret)
            XCTAssertEqual(ConnectCrypto.open(login: v.loginBox, secret: secret, room: door.room).flatMap(PassedLogin.read), v.login)
            XCTAssertNil(ConnectCrypto.open(login: v.loginBox, secret: secret, room: v.visitRoom))
            let mineBox = try ConnectCrypto.seal(login: JSONEncoder().encode(v.login), secret: secret, room: door.room)
            XCTAssertEqual(ConnectCrypto.open(login: mineBox, secret: secret, room: door.room).flatMap(PassedLogin.read), v.login)
        }
        XCTAssertNil(ConnectCrypto.open(login: v.loginBox, secret: seed("other"), room: door.room))

        let code = ConnectCrypto.newCode(.login)
        XCTAssertEqual(ConnectCrypto.showCode("ABCDE23456"), "ABCDE-23456")
        for way in [ConnectCrypto.showCode(code).lowercased(), ConnectCrypto.address(ofLoginCode: code)] {
            XCTAssertEqual(ConnectCrypto.readCode(way), TypedCode(kind: .login, code: code), way)
        }
        for bad in [#"{"url":"javascript:1","user":"a","pass":"b"}"#, #"{"url":"https://x","user":"","pass":"b"}"#, #"{"url":"https://x","user":"a"}"#] {
            XCTAssertNil(PassedLogin.read(Data(bad.utf8)), bad)
        }
        XCTAssertEqual(PassedLogin.read(Data(#"{"url":"https://x","user":"a","pass":"","auth":"odd"}"#.utf8))?.auth, "token")
    }

    func testSongsOnAVisit() throws {
        let song = Song(id: "5", title: "T", album: "B", artist: "A", albumId: "al", coverArt: "cover", suffix: "m4a", duration: 100, bitRate: 900)
        var lent = SongRef(song, onVisit: "V")
        XCTAssertEqual([lent.sf, lent.ai, lent.c], ["alac", "al", nil])
        lent.u = "aa.bb.cc"
        let guest = lent.visitor("V", base: "https://music.example/nd/share/s/")
        XCTAssertEqual(guest.id, "konnekt:V:5")
        XCTAssertEqual(guest.kultrVisit?.link, "https://music.example/nd/share/s/aa.bb.cc")
        XCTAssertTrue(guest.isForeign && !guest.isRadio)
        // It survives being saved with the queue.
        XCTAssertEqual(try JSONDecoder().decode(Song.self, from: JSONEncoder().encode(guest)), guest)
        // No other address than a shared song's.
        for u in ["https://music.example/admin", "javascript:1", "ftp://x/share/s/a.b.c", "https://x/share/s/a.b.c?a=b", "https://x/share/s/a.b.c#share/s/a.b.c"] {
            lent.u = u
            XCTAssertNil(lent.visitor("V", base: nil).kultrVisit?.link, u)
        }
        // They go back as what they are, and mean nothing to anybody else.
        XCTAssertEqual(SongRef(guest, onVisit: "V").id, "5")
        XCTAssertEqual(SongRef(guest, onVisit: "V").v, true)
        XCTAssertEqual(SongRef(guest, onVisit: "W").id, "konnekt:V:5")
        XCTAssertNil(SongRef(guest, onVisit: "W").v)
        XCTAssertEqual(Visiting.wireId(guest, "V"), "5")
        XCTAssertEqual(Visiting.wireId(guest, nil), "konnekt:V:5")
        let cover = try XCTUnwrap(Visiting.cover(of: guest.coverArt))
        XCTAssertEqual([cover.visit, cover.song], ["V", "5"])
        XCTAssertNil(Visiting.cover(of: "cover"))
        XCTAssertNil(Visiting.cover(of: nil))
        let bad = #"{"k":"cmd","s":"a","n":1,"to":"b","c":1,"do":"start","i":0,"src":"","songs":[{"id":"1","t":"T","st":"file:///etc/passwd"}]}"#
        XCTAssertFalse(try JSONDecoder().decode(ConnectMessage.self, from: Data(bad.utf8)).isComplete)
    }

    func testAddressesInAShare() {
        let claims = ConnectCrypto.base64url(Data(#"{"id":"song-1"}"#.utf8))
        let list = "#EXTM3U\n#EXTINF:1,A - B\r\nhttp://localhost:4533/share/s/aa.\(claims).cc\r\nhttps://elsewhere.example/other\n"
        XCTAssertEqual(ShareLinks.addresses(in: list, server: "https://music.example/nd"), ["song-1": "https://music.example/nd/share/s/aa.\(claims).cc"])
        XCTAssertEqual(ShareLinks.publicBase("https://music.example", "https://share.example"), "https://share.example")
        XCTAssertEqual(ShareLinks.publicBase("https://music.example/", "http://share.example"), "https://music.example")
        for host in ["10.0.0.5", "nas", "nas.local", "172.20.1.1", "::1", "100.64.0.1", "localhost"] { XCTAssertTrue(ShareLinks.isPrivate(host), host) }
        for host in ["172.32.1.1", "10.example.com", "music.example", "100.128.0.1"] { XCTAssertFalse(ShareLinks.isPrivate(host), host) }
        XCTAssertTrue(ShareLinks.isMusic("audio/flac") && ShareLinks.isMusic(nil))
        XCTAssertFalse(ShareLinks.isMusic("application/json; charset=utf-8") || ShareLinks.isMusic("text/html"))
        XCTAssertEqual(ShareLinks.server(of: "https://Music.example/share/s/a.b.c"), "https://music.example:443")
    }

    func testSongsAreFoundInAnotherLibrary() async {
        let library = [
            Song(id: "1", title: "Clair de Lune", album: "Suite", artist: "Debussy", duration: 300),
            Song(id: "2", title: "Hurt", album: "American IV", artist: "Johnny Cash", duration: 218),
            Song(id: "3", title: "Hurt", album: "The Legend", artist: "Johnny Cash", duration: 216),
        ]
        let byId = Dictionary(uniqueKeysWithValues: library.map { ($0.id, $0) })
        func find(_ refs: [SongRef], same: Bool) async -> [String?] {
            await ConnectProtocol.findSongs(refs, sameLibrary: same, byId: byId) { library }.map { $0?.id }
        }
        var found = await find([SongRef(id: "2", t: "x"), SongRef(id: "9", t: "New")], same: true)
        XCTAssertEqual(found, ["2", "9"])
        found = await find([SongRef(id: "77", t: "clair  de lune", a: "DEBUSSY")], same: false)
        XCTAssertEqual(found, ["1"])
        found = await find([SongRef(id: "78", t: "Hurt", a: "Johnny Cash", al: "The Legend", d: 218)], same: false)
        XCTAssertEqual(found, ["3"])
        found = await find([SongRef(id: "78", t: "Hurt", a: "Johnny Cash", al: "Best of", d: 217.6)], same: false)
        XCTAssertEqual(found, ["2"])
        found = await find([SongRef(id: "2", t: "Clair de Lune", a: "Debussy")], same: false)
        XCTAssertEqual(found, ["1"])
        found = await find([SongRef(id: "2", t: "Something", a: "Else")], same: false)
        XCTAssertEqual(found, [nil])
        found = await find([SongRef(id: "konnekt:V:2", t: "Hurt", a: "Johnny Cash")], same: true)
        XCTAssertEqual(found, [nil], "somebody else's, on one of one's own devices")
        found = await find([SongRef(id: "r", t: "FM4", st: "https://example.org/fm4")], same: false)
        XCTAssertEqual(found, ["r"])
    }

    func testLongQueuesAndOrders() throws {
        XCTAssertEqual(ConnectProtocol.windowOf(total: 20, index: 3), 0..<20)
        XCTAssertEqual(ConnectProtocol.windowOf(total: 0, index: -1), 0..<0)
        XCTAssertEqual(ConnectProtocol.windowOf(total: 3000, index: 1500), 1450..<1950)
        XCTAssertEqual(ConnectProtocol.windowOf(total: 3000, index: 2999), 2500..<3000)
        XCTAssertEqual(ConnectProtocol.windowOf(total: 3000, index: 2), 0..<500)
        let queue = ["a", "b", "c", "b"]
        XCTAssertEqual(ConnectProtocol.place(of: "b", near: 1, in: queue), 1)
        XCTAssertEqual(ConnectProtocol.place(of: "c", near: 0, in: queue), 2)
        XCTAssertEqual(ConnectProtocol.place(of: "b", near: 3, in: queue), 3)
        XCTAssertNil(ConnectProtocol.place(of: "z", near: 0, in: queue))

        func read(_ text: String) -> ConnectMessage? {
            guard let message = try? JSONDecoder().decode(ConnectMessage.self, from: Data(text.utf8)), message.isComplete else { return nil }
            return message
        }
        XCTAssertEqual(read(#"{"s":"x","n":1,"k":"cmd","to":"y","c":1,"do":"seek","pos":5}"#)?.pos, 5)
        XCTAssertNotNil(read(#"{"s":"x","n":1,"k":"state","p":"idle","i":-1,"total":0,"pos":0,"dur":0,"shuffle":false,"karousel":false,"repeat":"off","src":"","song":null}"#))
        for bad in [
            "null", #""x""#, #"{"k":"state"}"#, #"{"s":"x","n":1,"k":"cmd","to":"y","c":1,"do":"seek"}"#,
            #"{"s":"x","n":1,"k":"queue","from":0,"total":1,"i":0,"songs":[{"id":1}]}"#, #"{"s":"x","n":1,"k":"later"}"#,
        ] {
            XCTAssertNil(read(bad), bad)
        }

        // What leaves here has the names the others know, and nothing that isn't there.
        var order = ConnectMessage.load(Packed(refs: [SongRef(id: "1", t: "T")]), index: 0, positionMs: 1_500, play: true, source: "Album", repeats: "all")
        order.s = "x"
        order.n = 1
        order.to = "y"
        order.c = 2
        let sent = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(order)) as? [String: Any])
        XCTAssertEqual(Set(sent.keys), ["k", "s", "n", "to", "c", "do", "songs", "i", "pos", "play", "src", "repeat"])
        XCTAssertEqual(sent["do"] as? String, "load")
        XCTAssertEqual(sent["pos"] as? Int, 1_500)
    }

    func testLinksInTheAccount() {
        let room = String(repeating: "r", count: 42) + "A"
        let key = Data(repeating: 7, count: 32)
        let comment = ServerLink.comment(room: room, key: key)
        let playlists = [
            Playlist(id: "3", name: "Kultr devices", comment: comment, owner: "Mia", created: "2026-12-21T10:00:00Z"),
            Playlist(id: "2", name: "Kultr devices", comment: comment, owner: "mia", created: "2026-12-20T10:00:00Z"),
            Playlist(id: "1", name: "Kultr devices", comment: comment, owner: "someone", created: "2026-12-01T10:00:00Z"),
            Playlist(id: "0", name: "Mix", comment: "kultr-link:nonsense", owner: "mia"),
        ]
        let links = ServerLink.all(in: playlists, account: "mia")
        XCTAssertEqual(links.map(\.playlistId), ["2", "3"])
        XCTAssertEqual(links.first?.room, room)
        XCTAssertEqual(links.first?.key, key)
    }
}
