import CryptoKit
import Foundation
import Observation

/** A visit as it is kept: enough to get back to it after Kultr was closed for a moment. */
struct SavedVisit: Codable {
    let id: String
    /** What the room and its key are made from, as with a group. */
    let secret: String
    var peer: KnownDevice
    /** When the two last had each other. */
    var at: Date
    /** One of the two said that it goes to sleep. */
    var asleep = false
    /** Share links made on the server for it, by library. */
    var links: [String: [String]] = [:]
}

/** As the list shows it. */
struct VisitShown: Identifiable, Equatable {
    let id: String
    let peer: KnownDevice
    let here: Bool
    let asleep: Bool
}

/** Another device that isn't the person's own, connected for a while. */
@MainActor
final class Visit {
    var kept: SavedVisit
    /** This device in the visit's room, once it is there. */
    var seat: Seat?
    var line: MessengerLine?
    /** The other device's connection, or nil while it is away. */
    var connection: String?
    var timer: Task<Void, Never>?
    fileprivate(set) var music: VisitMusic!
    /** It gets music straight from this iPhone. */
    fileprivate(set) var serving = false
    fileprivate(set) var over = false

    var id: String { kept.id }
    var peer: KnownDevice { kept.peer }

    init(_ kept: SavedVisit) { self.kept = kept }
}

/**
 * Visits: a device that isn't the person's own, connected with a code for a
 * while. It may be in another network and signed in to nothing; either of the
 * two can play its music on the other.
 *
 * A visit ends when one of them says so, or when they have lost each other
 * for a minute. Then nothing is left of it, and the next one takes a new code.
 */
@MainActor
@Observable
final class Visits {
    private struct Kept: Codable {
        var visits: [SavedVisit] = []
        /** Share links on a server that couldn't be deleted yet, by library. */
        var oldLinks: [String: [String]] = [:]
    }

    enum How {
        /** The person did it, or the other device did. */
        case here, there
        case lost
        /** The same device came with a new code. */
        case replaced
    }

    private static let saveKey = "devices.visits"
    private static let most = 5
    /** How long the two may lose each other: a lift, or a change of networks. */
    private static let awaySeconds = 60.0
    /** A phone that said it goes to sleep may stay away for a night. */
    private static let asleepSeconds = 12 * 3600.0
    private static let codeSeconds = 600.0
    private static let knockSeconds = 3.0
    private static let nobodySeconds = 20.0

    // For the screens.
    private(set) var shown: [VisitShown] = []
    /** The code this device shows for another one. */
    private(set) var code: String?
    /** A code was typed in, and the device that shows it hasn't answered yet. */
    private(set) var knocking = false

    @ObservationIgnored private unowned let center: DeviceCenter
    @ObservationIgnored private unowned let graph: AppGraph
    @ObservationIgnored private var open: [String: Visit] = [:]
    @ObservationIgnored private var oldLinks: [String: [String]] = [:]
    @ObservationIgnored private var tidying = false
    @ObservationIgnored private var codeLine: MessengerLine?
    @ObservationIgnored private var codeTimer: Task<Void, Never>?
    @ObservationIgnored private var knocks = 0
    @ObservationIgnored private(set) lazy var covers = VisitCovers { [weak self] visit, song in
        var message = ConnectMessage("art")
        message.id = song
        return self?.center.ask(visit, message) ?? false
    }

    var all: [Visit] { Array(open.values) }
    subscript(id: String?) -> Visit? { id.flatMap { open[$0] } }

    init(center: DeviceCenter, graph: AppGraph) {
        self.center = center
        self.graph = graph
        // What an earlier Kultr left behind when iOS closed it.
        try? FileManager.default.removeItem(at: VisitMusic.folder)
        // So a Kultr that was closed knows how long ago the two had each other.
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.all.contains(where: { $0.connection != nil }) else { return }
                self.changed()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    private func changed() {
        for visit in all where visit.connection != nil { visit.kept.at = Date() }
        if open.isEmpty && oldLinks.isEmpty {
            Keychain.delete(Self.saveKey)
        } else if let data = try? JSONEncoder().encode(Kept(visits: all.map(\.kept), oldLinks: oldLinks)) {
            _ = Keychain.set(String(decoding: data, as: UTF8.self), for: Self.saveKey)
        }
        let now = all.map { VisitShown(id: $0.id, peer: $0.peer, here: $0.connection != nil, asleep: $0.kept.asleep) }
            .sorted { ($0.peer.name.lowercased(), $0.id) < ($1.peer.name.lowercased(), $1.id) }
        if now != shown { shown = now }
    }

    private func start(_ from: SavedVisit) {
        let visit = Visit(from)
        visit.music = VisitMusic(
            graph: graph, visit: visit,
            signal: { [weak self, weak visit] message in
                if let visit { self?.center.signal(visit, message) }
            },
            made: { [weak self, weak visit] library, share in
                if let visit, !visit.over {
                    visit.kept.links[library, default: []].append(share)
                } else {
                    // The visit ended while the server was at it.
                    self?.leaveLinks([library: [share]])
                }
                self?.changed()
            },
            serving: { [weak self, weak visit] on in
                visit?.serving = on
                self?.center.neededChanged()
            }
        )
        open[visit.id] = visit
        center.join(visit)
    }

    /** After Kultr was opened again: back to the visits that can't have ended meanwhile. */
    func resume() {
        let kept = Keychain.get(Self.saveKey).flatMap { try? JSONDecoder().decode(Kept.self, from: Data($0.utf8)) } ?? Kept()
        oldLinks = kept.oldLinks
        for entry in kept.visits {
            // The other end has given up on this one by now.
            if Date().timeIntervalSince(entry.at) > (entry.asleep ? Self.asleepSeconds : Self.awaySeconds * 1.5) {
                leaveLinks(entry.links)
            } else {
                start(entry)
            }
        }
        changed()
    }

    /** The other device is there. */
    func here(_ visit: Visit, _ connection: String, name: String, os: String) {
        visit.timer?.cancel()
        visit.timer = nil
        visit.connection = connection
        visit.kept.peer = KnownDevice(id: visit.peer.id, name: name, os: os)
        visit.kept.asleep = false
        changed()
    }

    /** The other device says it goes to sleep. */
    func naps(_ visit: Visit) { visit.kept.asleep = true }

    /** The two have lost each other: a dropout for now, and the end of the visit if it lasts. */
    func lost(_ visit: Visit) {
        if visit.over { return }
        if visit.connection != nil { visit.kept.at = Date() }
        visit.connection = nil
        changed()
        // Asleep, nothing is heard of the other device, which says nothing about it.
        if visit.timer != nil || center.asleep { return }
        visit.timer = after(visit.kept.asleep ? Self.asleepSeconds : Self.awaySeconds) { [weak self] in self?.end(visit, .lost) }
    }

    func end(_ visit: Visit, _ how: How) {
        if visit.over { return }
        if how == .here { center.say(ConnectMessage("bye"), as: visit.seat) }
        visit.over = true
        visit.timer?.cancel()
        open[visit.id] = nil
        center.leave(visit)
        visit.music.close()
        covers.drop(visit.id)
        // What was said last may still be on its way.
        let line = visit.line
        _ = after(0.5) { line?.close() }
        leaveLinks(visit.kept.links)
        changed()
        switch how {
        case .there: graph.messages.show("\(visit.peer.name) disconnected.")
        case .lost: graph.messages.show("The connection to \(visit.peer.name) was lost. Connect again with a new code.", .warning, long: true)
        case .here, .replaced: break
        }
    }

    func endAll() { for visit in all { end(visit, .here) } }

    /** Its share links on the server have no use any more. */
    private func leaveLinks(_ links: [String: [String]]) {
        if links.isEmpty { return }
        oldLinks.merge(links) { $0 + $1 }
        tidy()
    }

    /** Takes back the share links of visits that are over, as far as the server in use made them. */
    func tidy() {
        guard let library = graph.auth.active?.id, let client = graph.auth.client, let old = oldLinks[library], !old.isEmpty, !tidying else { return }
        tidying = true
        Task {
            let left = await VisitMusic.takeBack(client, old)
            tidying = false
            // More may have come meanwhile.
            let now = left + (oldLinks[library] ?? []).dropFirst(old.count)
            oldLinks[library] = now.isEmpty ? nil : now
            changed()
            if left.isEmpty { tidy() }
        }
    }

    // ------------------------------------------------- in the background --

    /** The iPhone goes to sleep, and the visits go on. */
    func sleep() {
        let lines = all.compactMap(\.line) + [codeLine].compactMap { $0 }
        for visit in all {
            center.say(ConnectMessage("nap"), as: visit.seat)
            visit.timer?.cancel()
            visit.timer = nil
            if visit.connection != nil { visit.kept.at = Date() }
            visit.connection = nil
            visit.kept.asleep = true
        }
        if !open.isEmpty { changed() }
        // The goodbye is still on its way out.
        _ = after(0.4) { [weak self] in
            if self?.center.asleep == true { lines.forEach { $0.pause() } }
        }
    }

    func wake() {
        for visit in all {
            if visit.connection == nil, Date().timeIntervalSince(visit.kept.at) > Self.asleepSeconds {
                end(visit, .lost)
                continue
            }
            // The other device may have gone to sleep meanwhile as well: until it says hello, the night counts.
            visit.line?.resume()
        }
        codeLine?.resume()
    }

    func networkChanged() { for visit in all { visit.line?.resume() } }

    // --------------------------------------------------------- the code --

    private func begin(_ secret: Data, _ peer: KnownDevice) {
        // The same device with a new code: the old visit is this one now.
        for visit in all where visit.peer.id == peer.id { end(visit, .replaced) }
        start(SavedVisit(id: String(ConnectCrypto.room(of: secret).prefix(10)), secret: ConnectCrypto.base64url(secret), peer: peer, at: Date()))
        changed()
        graph.messages.success("Connected with \(peer.name).")
    }

    /** Whoever says `knock` or `welcome`. */
    private func peer(_ message: ConnectMessage) -> KnownDevice {
        KnownDevice(id: message.id ?? "", name: String((message.name ?? "").prefix(DeviceCenter.nameLength)), os: message.os ?? "")
    }

    private func isFull() -> Bool {
        if open.count < Self.most { return false }
        graph.messages.show("Up to five shared devices can be connected. Disconnect one first.", .warning)
        return true
    }

    /** Shows a code that connects one other device, whoever's it is. */
    func showCode() {
        hideCode()
        if isFull() { return }
        let code = ConnectCrypto.newCode(.visit)
        self.code = code
        Task {
            // On its own: this takes a moment on purpose.
            let link = await Task.detached { ConnectCrypto.link(ofCode: code, .visit) }.value
            guard self.code == code else { return }
            let keys = P256.KeyAgreement.PrivateKey()
            let lock = ConnectLock.link(room: link.room, key: link.key)
            let pub = ConnectCrypto.publicText(keys)
            /** Who was let in, and the answer it got. */
            var guest: (pub: String, welcome: String)?
            codeLine = MessengerLine(room: link.room, events: .init(
                open: { _ in },
                message: { [weak self, weak center] from, sealed in
                    guard let self, let center, let knock = lock.read(sealed), knock.k == "knock", knock.id != center.deviceId, let theirs = knock.pub else { return }
                    // Kept until its last answer is out, also when the code is off the screen already.
                    let line = self.answering[link.room]
                    if let guest {
                        // It didn't hear the answer. Anybody else is too late: a code is for one device.
                        if guest.pub == theirs { line?.send(guest.welcome, to: from) }
                        return
                    }
                    var welcome = center.introduction("welcome", pub: pub)
                    welcome.s = ConnectCrypto.newSession()
                    welcome.n = 1
                    welcome.to = theirs
                    guard let secret = try? ConnectCrypto.visitSecret(keys, theirs: theirs, guest: theirs, host: pub, door: link.key),
                          let sealed = try? lock.seal(welcome)
                    else { return }
                    guest = (theirs, sealed)
                    line?.send(sealed, to: from)
                    if self.code == code { self.hideCode() }
                    self.begin(secret, self.peer(knock))
                }
            ))
            answering[link.room] = codeLine
            if center.asleep { codeLine?.pause() }
            codeTimer = after(Self.codeSeconds) { [weak self] in self?.hideCode() }
        }
    }

    /** The lines of codes, by room, for as long as an answer may have to be said again. */
    @ObservationIgnored private var answering: [String: MessengerLine] = [:]

    func hideCode() {
        codeTimer?.cancel()
        if let old = codeLine {
            codeLine = nil
            _ = after(15) { [weak self] in
                old.close()
                self?.answering[old.room] = nil
            }
        }
        if code != nil { code = nil }
    }

    /** Connects with the device that shows `code`. */
    func enterCode(_ code: String) {
        if isFull() { return }
        knocks += 1
        let mine = knocks
        // Typing in a code says it all: the switch goes on with it.
        if !center.enabled { center.setEnabled(true) }
        knocking = true
        Task {
            let link = await Task.detached { ConnectCrypto.link(ofCode: code, .visit) }.value
            let keys = P256.KeyAgreement.PrivateKey()
            let lock = ConnectLock.link(room: link.room, key: link.key)
            let pub = ConnectCrypto.publicText(keys)
            var message = center.introduction("knock", pub: pub)
            message.s = ConnectCrypto.newSession()
            var welcome: ConnectMessage?
            var line: MessengerLine?
            @MainActor func knock() {
                message.n += 1
                if let sealed = try? lock.seal(message) { line?.send(sealed) }
            }
            line = MessengerLine(room: link.room, events: .init(
                open: { _ in knock() },
                message: { _, sealed in
                    if let answer = lock.read(sealed), answer.k == "welcome", answer.to == pub { welcome = answer }
                },
                joined: { _ in knock() }
            ))
            let began = Date()
            var last = began
            while welcome == nil, mine == knocks, Date().timeIntervalSince(began) < Self.nobodySeconds {
                try? await Task.sleep(nanoseconds: 50_000_000)
                if Date().timeIntervalSince(last) >= Self.knockSeconds {
                    last = Date()
                    knock()
                }
            }
            line?.close()
            line = nil
            guard mine == knocks else { return }
            knocking = false
            guard let welcome, let theirs = welcome.pub,
                  let secret = try? ConnectCrypto.visitSecret(keys, theirs: theirs, guest: pub, host: theirs, door: link.key)
            else {
                graph.messages.show("No device answered to this code. Check it, and that the other device still shows it.", .warning, long: true)
                return
            }
            guard center.enabled else { return }
            begin(secret, peer(welcome))
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            center.lookAround()
        }
    }
}

/**
 * Covers of songs from the other device of a visit. They are asked for
 * through the visit's room, small, one after the other, and once per album.
 */
@MainActor
final class VisitCovers {
    private struct Key: Hashable {
        let visit: String
        let song: String
    }

    /** How large they are, at most, in pixels. */
    static let side = 320
    private static let pause = 0.5
    private static let answerSeconds = 6.0

    private let ask: (_ visit: String, _ song: String) -> Bool
    /** What is here; nil while there is none. */
    private var known: [Key: Data?] = [:]
    private var last: Task<Data?, Never>?
    private var asked: (key: Key, done: (Data?) -> Void)?
    private var askedAt = Date.distantPast

    init(ask: @escaping (_ visit: String, _ song: String) -> Bool) { self.ask = ask }

    func get(_ visit: String, _ song: String) async -> Data? {
        let key = Key(visit: visit, song: song)
        if let here = known[key] { return here }
        let before = last
        let mine = Task { () -> Data? in
            _ = await before?.value
            return await self.fetch(key)
        }
        last = mine
        // Scrolled past before its turn came: nobody needs it.
        return await withTaskCancellationHandler { await mine.value } onCancel: { mine.cancel() }
    }

    private func fetch(_ key: Key) async -> Data? {
        if let here = known[key] { return here }
        if Task.isCancelled { return nil }
        // The messenger lets three messages a second through for long; the rest is for the player.
        let wait = askedAt.addingTimeInterval(Self.pause).timeIntervalSinceNow
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        // The device is away: asked for again when it is drawn the next time.
        guard !Task.isCancelled, ask(key.visit, key.song) else { return nil }
        askedAt = Date()
        let picture: Data? = await withCheckedContinuation { continuation in
            let limit = after(Self.answerSeconds) { [weak self] in self?.heard(key.visit, key.song, nil) }
            asked = (key, { picture in
                limit.cancel()
                continuation.resume(returning: picture)
            })
        }
        known[key] = .some(picture)
        return picture
    }

    func heard(_ visit: String, _ song: String, _ picture: Data?) {
        guard let asked, asked.key == Key(visit: visit, song: song) else { return }
        self.asked = nil
        asked.done(picture)
    }

    func drop(_ visit: String) {
        known = known.filter { $0.key.visit != visit }
        if let asked, asked.key.visit == visit { heard(visit, asked.key.song, nil) }
    }
}
