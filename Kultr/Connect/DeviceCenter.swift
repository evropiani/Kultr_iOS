import CryptoKit
import Foundation
import Observation
import UIKit

enum DevicePhase {
    case off
    case connecting
    /** Waiting for a linked device to let this one in. */
    case asking
    /** Let in, says a device: the person has to say whether that was them. */
    case confirming
    case denied
    /** The phone's own music, and no device linked yet. */
    case unlinked
    case offline
    case ready
}

/** Another Kultr, connected right now. */
struct LinkedDevice: Identifiable, Equatable {
    /** The device's own, or the visit's for one that isn't the person's. */
    let id: String
    var name: String
    /** `web`, `desktop`, `ios` or `android`. */
    var os: String
    /** Its connection at the messenger. */
    var connection: String
    var session: String
    var pub: String
    /** Signed in to the same Navidrome account, so ids mean the same there. */
    var sameLibrary: Bool
    var state: ConnectMessage?
    /** The visit it is here on, or nil for one of the person's own. */
    var visit: String?

    var isPlaying: Bool { state?.p == "playing" || state?.p == "loading" }
}

/** A device asking to be let in. */
struct JoinRequest: Identifiable, Equatable {
    /** Which question this is: a device that asks twice is two of them. */
    let q: String
    let device: String
    let name: String
    let os: String
    let number: String

    var id: String { q }
}

struct KnownDevice: Codable, Equatable, Identifiable {
    let id: String
    let name: String
    let os: String
}

/** What the linked devices share: the secret their messages are locked with, and the key for asking to be let in. */
private struct DeviceGroup: Codable, Equatable {
    var secret: String
    var link: String
    /** Found through the Navidrome account rather than with a code. */
    var account: Bool

    static func new(account: Bool) -> DeviceGroup {
        DeviceGroup(
            secret: ConnectCrypto.base64url(ConnectCrypto.randomBytes(32)),
            link: ConnectCrypto.base64url(ConnectCrypto.randomBytes(32)),
            account: account
        )
    }

    var secretBytes: Data { ConnectCrypto.bytes(base64url: secret) ?? Data() }
    var linkBytes: Data { ConnectCrypto.bytes(base64url: link) ?? Data() }
    var room: String { ConnectCrypto.room(of: secretBytes) }
}

/** What a new device gets in its box. */
private struct Handover: Codable {
    var s: String
    var p: String
}

/** How an order went on the other device. */
struct OrderResult {
    var ok = false
    /** Songs that device doesn't have. */
    var missing = 0
    /** `blocked`, `missing`, `unreachable` or `failed`. */
    var why: String?
}

/** This device in one room: a new one for every connection, because what was said to the last one is void. */
@MainActor
final class Seat {
    let line: MessengerLine
    let keys: P256.KeyAgreement.PrivateKey
    let lock: ConnectLock
    /** For being asked at the door, which only the group's room has. */
    let link: ConnectLock?
    let visit: Visit?
    let session = ConnectCrypto.newSession()
    var count = 0
    /** The last number heard from each session, so nothing counts twice. */
    var heard: [String: Int] = [:]
    /** Connections that show this device's queue and want to hear of changes. */
    var watchers: Set<String> = []

    init(line: MessengerLine, keys: P256.KeyAgreement.PrivateKey, lock: ConnectLock, link: ConnectLock?, visit: Visit?) {
        self.line = line
        self.keys = keys
        self.lock = lock
        self.link = link
        self.visit = visit
    }
}

/**
 * Konnekt: this Kultr, the others linked with it, and what they do for each
 * other. Every Kultr is both ends at once: it plays what another one asks
 * for, and can be the remote control for another.
 *
 * The person's own devices are a group and share one room. A device of
 * somebody else is a visit (Visits.swift) and has a room for the two of them.
 * What is said in either is the same; only the music travels differently
 * (VisitMusic.swift), because a visitor can't sign in to this library.
 *
 * How it works is in docs/KONNEKT.md in the Kultr repository. The secrets are
 * in the Keychain and never in a settings export.
 */
@MainActor
@Observable
final class DeviceCenter {
    private struct Saved: Codable {
        var id = ConnectCrypto.base64url(ConnectCrypto.randomBytes(12))
        var name = ""
        var enabled = false
        /** By library: the devices linked at some time, connected now or not. */
        var known: [String: [KnownDevice]] = [:]
    }

    /** Where asking happens: the group's own room, or the one a code opened. */
    private struct Door {
        let line: MessengerLine
        let lock: ConnectLock
        /** The device, its public key, and the connection it asked through. */
        let id: String
        let pub: String
        let from: String
    }

    /** This device's question to be let in, and what has come of it. */
    private final class Question {
        let lock: ConnectLock
        /** Found through the Navidrome account, or with a code. */
        let account: Bool
        let keys = P256.KeyAgreement.PrivateKey()
        let r = ConnectCrypto.randomBytes(16)
        let pub: String
        let q: String
        let session = ConnectCrypto.newSession()
        var count = 0
        /** The first answer. */
        var check: ConnectMessage?
        var checkedAt = Date.distantPast

        init(lock: ConnectLock, account: Bool) {
            self.lock = lock
            self.account = account
            pub = ConnectCrypto.publicText(keys)
            q = ConnectCrypto.commitment(pub, r)
        }
    }

    /** A song of the controlled device's queue as shown here. */
    private struct Shown {
        let song: Song
        /** Its id over there. */
        let id: String
        let karousel: Bool
        /** Whether this phone has it too. */
        let here: Bool
    }

    private static let saveKey = "devices.saved"
    private static let answerSeconds = 2.5
    private static let silentSeconds = 8.0
    private static let orderSeconds = 8.0
    /** Orders that start music wait for it to load. */
    private static let loadSeconds = 25.0
    private static let graceSeconds = 15.0
    private static let codeSeconds = 600.0
    static let nameLength = 60
    /** How long Kultr stays reachable in the background with nothing playing; iOS allows about 30. */
    private static let napSeconds = 20.0

    // --------------------------------------------------- for the screens --

    private(set) var enabled = false
    private(set) var name = ""
    private(set) var phase = DevicePhase.off
    /** What this device shows while it waits to be let in. */
    private(set) var number: String?
    /** Whether anyone is there to let it in. */
    private(set) var company = false
    /** Someone is there, but it doesn't answer: an older Kultr. */
    private(set) var unanswered = false
    private(set) var devices: [LinkedDevice] = []
    private(set) var known: [KnownDevice] = []
    private(set) var requests: [JoinRequest] = []
    private(set) var code: String?
    /** The device this Kultr is the remote control for. */
    private(set) var controlling: String?
    /** Its volume, 0 to 100, or nil when it can't be changed from here. */
    private(set) var volume: Double?
    /** The device the music is moving to right now. */
    private(set) var busy: String?
    var sheetOpen = false
    /** What is typed in for "Enter a code", or came with a QR code or a link; nil while that isn't open. */
    var typedCode: String?

    /** Opens the list with "Enter a code". A code from a link is only shown: anybody can make one. */
    func openCodeEntry(_ typed: String = "") {
        typedCode = typed
        sheetOpen = true
    }

    func closeSheet() {
        sheetOpen = false
        typedCode = nil
        // A new device that waits for a yes gets none.
        logins.leave()
    }

    // ------------------------------------------------------------ inside --

    @ObservationIgnored private unowned let graph: AppGraph
    /** Devices that aren't the person's own, connected with a code for a while. */
    @ObservationIgnored private(set) lazy var visits = Visits(center: self, graph: graph)
    /** Signing a new device in with a code, on either end. */
    @ObservationIgnored private(set) lazy var logins = LoginCodes(center: self)
    @ObservationIgnored private var saved = Saved()
    /** The switch as it was the last time anyone looked. */
    @ObservationIgnored private var on = false
    /** Goes up with every start and stop, so what was under way for an old one can tell. */
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var profile: ServerProfile?
    @ObservationIgnored private var line: MessengerLine?
    @ObservationIgnored private var me: Seat?
    @ObservationIgnored private var group: DeviceGroup?
    @ObservationIgnored private var retry: Task<Void, Never>?
    /** How often this device has looked around, and the last look each device answered. */
    @ObservationIgnored private var looks = 0
    @ObservationIgnored private var answered: [String: Int] = [:]
    /** Who waits to be let in, by question. */
    @ObservationIgnored private var doors: [String: Door] = [:]
    /** Questions that were refused aren't shown again. */
    @ObservationIgnored private var refused: Set<String> = []
    /** Counts the questions in the group's own room, across reconnects, and those asked with a code. */
    @ObservationIgnored private var keeper = Doorkeeper()
    @ObservationIgnored private var codeKeeper = Doorkeeper()
    @ObservationIgnored private var oldKultrAt = Date.distantPast
    @ObservationIgnored private var question: Question?
    @ObservationIgnored private var silent: Task<Void, Never>?
    /** A group this device was let into, until the person says that it was them, and the turn that was in. */
    @ObservationIgnored private var offered: (group: DeviceGroup, turn: Int)?
    @ObservationIgnored private var codeLine: MessengerLine?
    @ObservationIgnored private var codeTimer: Task<Void, Never>?

    @ObservationIgnored private var shared: (signature: ConnectMessage, pos: Double, at: Double)?
    @ObservationIgnored private var shareTimer: Task<Void, Never>?
    @ObservationIgnored private var queueTimer: Task<Void, Never>?
    @ObservationIgnored private var sharedQueue: [String] = []
    @ObservationIgnored private var sharedIndex = -1

    /** Being the remote control. */
    @ObservationIgnored private var shown: [Shown] = []
    @ObservationIgnored private var shownIndex = -1
    /** Where `shown` begins in that device's whole queue. */
    @ObservationIgnored private var shownFrom = 0
    @ObservationIgnored private var theirs: ConnectMessage?
    @ObservationIgnored private var clock: (pos: Double, at: Double, runs: Bool, dur: Double) = (0, 0, false, 0)
    /** Whether the controlled device has been told that its queue is on screen here. */
    @ObservationIgnored private var watching = false
    @ObservationIgnored private var queueCount = 0
    @ObservationIgnored private var grace: Task<Void, Never>?
    @ObservationIgnored private var orders: [Int: (ConnectMessage?) -> Void] = [:]
    @ObservationIgnored private var orderCount = 0
    @ObservationIgnored private var seekTimer: Task<Void, Never>?
    @ObservationIgnored private var volumeTimer: Task<Void, Never>?
    /** After moving the slider here, what that device said before it heard is ignored for a moment. */
    @ObservationIgnored private var volumeHeldUntil = 0.0

    @ObservationIgnored private var inBackground = false
    @ObservationIgnored private(set) var asleep = false
    @ObservationIgnored private var nap: Task<Void, Never>?
    @ObservationIgnored private var napTask: UIBackgroundTaskIdentifier = .invalid

    init(graph: AppGraph) {
        self.graph = graph
        if let data = UserDefaults.standard.data(forKey: Self.saveKey), let old = try? JSONDecoder().decode(Saved.self, from: data) {
            saved = old
        }
        enabled = saved.enabled
        name = saved.name.isEmpty ? Self.defaultName : saved.name
    }

    static var defaultName: String { UIDevice.current.name }

    var deviceId: String { saved.id }
    var controlled: LinkedDevice? { devices.first { $0.id == controlling } }
    /** The controlled device's name, also while it is out of reach for a moment. */
    var controlledName: String? {
        guard let controlling else { return nil }
        return controlled?.name ?? visits.shown.first { $0.id == controlling }?.peer.name ?? known.first { $0.id == controlling }?.name ?? "the other device"
    }

    /** This device in every room it is in right now, and in the one where `device` is. */
    private var rooms: [Seat] { [me].compactMap { $0 } + visits.all.compactMap(\.seat) }
    private func seat(with device: LinkedDevice) -> Seat? { device.visit == nil ? me : visits[device.visit]?.seat }
    private var isWatched: Bool { rooms.contains { !$0.watchers.isEmpty } }

    /** Called once the rest of the graph exists. */
    func start() {
        graph.auth.observeActive { [weak self] _ in self?.refreshConnection() }
        graph.network.observe { [weak self] in
            guard let self, self.graph.network.isOnline, !self.asleep else { return }
            self.line?.resume()
            self.visits.networkChanged()
        }
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.inBackground = true
                self?.napOrStay()
            }
        }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.inBackground = false
                self?.graph.awake.stop()
                self?.wake()
            }
        }
        // Clocks drift apart over a long track.
        let heartbeat = Timer(timeInterval: 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isWatched, self.graph.player.ownState.isPlaying else { return }
                self.shareState(always: true)
            }
        }
        RunLoop.main.add(heartbeat, forMode: .common)
        refreshConnection()
    }

    // ------------------------------------------------------------- saved --

    private func save() {
        guard let data = try? JSONEncoder().encode(saved) else { return }
        UserDefaults.standard.set(data, forKey: Self.saveKey)
    }

    private func groupKey(_ profileId: String) -> String { "devices:\(profileId)" }

    private func savedGroup(_ profileId: String) -> DeviceGroup? {
        guard let text = Keychain.get(groupKey(profileId)) else { return nil }
        return try? JSONDecoder().decode(DeviceGroup.self, from: Data(text.utf8))
    }

    private func saveGroup(_ group: DeviceGroup, _ profileId: String) {
        guard group != savedGroup(profileId), let data = try? JSONEncoder().encode(group) else { return }
        _ = Keychain.set(String(decoding: data, as: UTF8.self), for: groupKey(profileId))
    }

    /** A library that was removed takes its links along. */
    func forget(_ profileId: String) {
        Keychain.delete(groupKey(profileId))
        saved.known[profileId] = nil
        save()
    }

    // -------------------------------------------------------- connection --

    /** Starts, stops or starts over, to match the switch and the library in use. */
    private func refreshConnection() {
        if saved.enabled != on {
            on = saved.enabled
            if on { visits.resume() } else { visits.hideCode() }
        }
        if on { visits.tidy() }
        refreshGroup()
    }

    /** The person's own devices, which come with the library in use. */
    private func refreshGroup() {
        let active = graph.auth.active
        let usable = graph.auth.isLocal || graph.auth.client != nil
        let wanted = saved.enabled && usable ? active : nil
        if wanted?.id == profile?.id && (wanted != nil) == (phase != .off) { return }
        stop()
        profile = wanted
        guard wanted != nil else { return }
        phase = .connecting
        let mine = turn
        Task { await find(mine) }
    }

    private func stop() {
        turn += 1
        retry?.cancel()
        letGoOfOwn()
        hideCode()
        line?.close()
        line = nil
        me = nil
        group = nil
        offered = nil
        question = nil
        doors = [:]
        phase = .off
        number = nil
        company = false
        unanswered = false
        devices = visitors
        known = []
        requests = []
        busy = nil
    }

    private var visitors: [LinkedDevice] { devices.filter { $0.visit != nil } }

    /** The group changes, which a shared device being controlled has nothing to do with. */
    private func letGoOfOwn() {
        if visits[controlling] == nil { letGo() }
    }

    private func findAgain(in seconds: Double, _ mine: Int) {
        retry?.cancel()
        retry = after(seconds) { [weak self] in
            Task { await self?.find(mine) }
        }
    }

    /** Works out which group this device is in, or has to ask. */
    private func find(_ mine: Int) async {
        guard mine == turn, let here = profile else { return }
        let own = savedGroup(here.id)
        known = saved.known[here.id] ?? []
        // Linked with a code: the account has nothing to do with it.
        if let own, !own.account {
            meet(own)
            return
        }
        guard !here.isLocal, let client = graph.auth.client else {
            phase = .unlinked
            return
        }
        let links: [ServerLink]
        do {
            links = try await client.findLinks()
        } catch {
            guard mine == turn else { return }
            // The server is away: a device that is linked already doesn't need it.
            if let own {
                meet(own)
            } else {
                phase = .offline
                findAgain(in: 20, mine)
            }
            return
        }
        guard mine == turn else { return }
        if let link = links.first {
            if var own, own.room == link.room {
                own.link = ConnectCrypto.base64url(link.key)
                meet(own)
            } else {
                // Not linked, or the others moved on without this one.
                ask(room: link.room, key: link.key, account: true)
            }
        } else {
            // The first device of this account, or someone deleted the link.
            await found(client, own ?? .new(account: true), mine)
        }
    }

    private func found(_ client: SubsonicClient, _ made: DeviceGroup, _ mine: Int) async {
        let room = made.room
        do {
            try await client.writeLink(room: room, key: made.linkBytes)
            // Two devices can do this at the same moment; the older link counts.
            let links = try await client.findLinks()
            guard mine == turn else { return }
            if let first = links.first, first.room != room {
                if let extra = links.first(where: { $0.room == room }) { try await client.deletePlaylist(extra.playlistId) }
                if mine == turn { ask(room: first.room, key: first.key, account: true) }
                return
            }
        } catch {
            guard mine == turn else { return }
            phase = .offline
            findAgain(in: 60, mine)
            return
        }
        if mine == turn { meet(made) }
    }

    /** Joins the group's room as one of its devices. */
    private func meet(_ joined: DeviceGroup) {
        guard let profile else { return }
        group = joined
        saveGroup(joined, profile.id)
        let lock = ConnectLock.group(secret: joined.secretBytes)
        let link = ConnectLock.link(room: lock.room, key: joined.linkBytes)
        let keys = P256.KeyAgreement.PrivateKey()
        line?.close()
        me = nil
        doors = [:]
        phase = .connecting
        number = nil
        unanswered = false
        devices = visitors
        requests = []
        line = MessengerLine(room: lock.room, events: .init(
            open: { [weak self] _ in
                guard let self, let line = self.line else { return }
                let mine = Seat(line: line, keys: keys, lock: lock, link: link, visit: nil)
                self.me = mine
                self.phase = .ready
                self.lookAround()
                self.shareState(always: true, as: mine)
                if self.controlling != nil, self.visits[self.controlling] == nil {
                    self.watching = false
                    self.startGrace()
                }
            },
            message: { [weak self] from, sealed in
                if let self, let me = self.me { self.receive(from, sealed, me) }
            },
            left: { [weak self] in
                self?.me?.watchers.remove($0)
                self?.forgetRequests(of: $0)
                self?.gone($0, visit: nil)
            },
            down: { [weak self] in
                if self?.phase == .ready { self?.phase = .offline }
            }
        ))
        if asleep { line?.pause() }
    }

    /** Joins the room of a visit; the visit keeps itself up from here. */
    func join(_ visit: Visit) {
        let lock = ConnectLock.group(secret: ConnectCrypto.bytes(base64url: visit.kept.secret) ?? Data())
        let keys = P256.KeyAgreement.PrivateKey()
        visit.line = MessengerLine(room: lock.room, events: .init(
            open: { [weak self, weak visit] _ in
                guard let self, let visit, let line = visit.line else { return }
                let mine = Seat(line: line, keys: keys, lock: lock, link: nil, visit: visit)
                visit.seat = mine
                if self.controlling == visit.id { self.watching = false }
                self.greet(askBack: true, as: mine)
                self.shareState(always: true, as: mine)
                // Nobody there, or somebody whose phone froze and who won't answer.
                self.visits.lost(visit)
            },
            message: { [weak self, weak visit] from, sealed in
                if let self, let seat = visit?.seat { self.receive(from, sealed, seat) }
            },
            left: { [weak self, weak visit] in
                guard let self, let visit else { return }
                visit.seat?.watchers.remove($0)
                self.gone($0, visit: visit.id)
                if visit.connection == $0 { self.visits.lost(visit) }
            },
            down: { [weak self, weak visit] in
                guard let self, let visit else { return }
                if let device = self.visitor(visit.id) { self.gone(device.connection, visit: visit.id) }
                self.visits.lost(visit)
            }
        ))
        if asleep { visit.line?.pause() }
    }

    /** Leaves it for good: the visit is over, and its songs go with it. */
    func leave(_ visit: Visit) {
        if controlling == visit.id { letGo() }
        visit.seat = nil
        devices.removeAll { $0.visit == visit.id }
        if busy == visit.id { busy = nil }
        graph.player.dropVisit(visit.id)
        neededChanged()
    }

    /** Sends to everyone in a room, or to one connection there. */
    func say(_ message: ConnectMessage, to connection: String? = nil, as seat: Seat?) {
        guard let seat else { return }
        seat.count += 1
        var signed = message
        signed.s = seat.session
        signed.n = seat.count
        guard let sealed = try? seat.lock.seal(signed) else { return }
        seat.line.send(sealed, to: connection)
    }

    /** To one device, wherever it is. */
    private func say(_ message: ConnectMessage, to device: LinkedDevice) {
        say(message, to: device.connection, as: seat(with: device))
    }

    private func visitor(_ visit: String) -> LinkedDevice? { devices.first { $0.visit == visit } }

    /** To the other device of `visit`, about a direct connection. */
    func signal(_ visit: Visit, _ message: ConnectMessage) {
        guard let device = visitor(visit.id) else { return }
        var addressed = message
        addressed.to = device.session
        say(addressed, to: device)
    }

    /** False when that device isn't there right now. */
    func ask(_ visit: String, _ message: ConnectMessage) -> Bool {
        guard let device = visitor(visit) else { return false }
        say(message, to: device)
        return true
    }

    private func greet(askBack: Bool, to connection: String? = nil, as seat: Seat) {
        var hello = introduction("hello", pub: ConnectCrypto.publicText(seat.keys))
        hello.v = ConnectProtocol.version
        hello.lib = seat.visit == nil && group?.account == true ? "n" : ""
        if askBack { hello.ask = true }
        say(hello, to: connection, as: seat)
    }

    func introduction(_ kind: String, pub: String) -> ConnectMessage {
        var message = ConnectMessage(kind)
        message.id = saved.id
        message.name = name
        message.os = "ios"
        message.pub = pub
        return message
    }

    /** Asks who is there, and lets go of those who don't answer: a phone iOS froze still looks connected. */
    func lookAround() {
        let open = rooms.filter(\.line.isOpen)
        if open.isEmpty { return }
        let before = devices
        looks += 1
        let look = looks
        for seat in open { greet(askBack: true, as: seat) }
        _ = after(Self.answerSeconds) { [weak self] in
            guard let self else { return }
            for old in before where self.answered[old.id, default: 0] < look {
                if let device = self.devices.first(where: { $0.id == old.id }), device.session == old.session { self.gone(device.connection, visit: device.visit) }
            }
        }
    }

    private func receive(_ from: String, _ sealed: String, _ seat: Seat) {
        let visit = seat.visit
        if let link = seat.link, link.fits(sealed) {
            if let message = link.read(sealed) { heardAtTheDoor(from, message, line: seat.line, lock: link) }
            return
        }
        guard let message = seat.lock.read(sealed), message.n > seat.heard[message.s] ?? 0 else { return }
        seat.heard[message.s] = message.n

        if message.k == "hello" {
            guard message.id != saved.id else { return }
            heardHello(from, message, seat)
            if message.ask == true {
                greet(askBack: false, to: from, as: seat)
                shareState(always: true, to: from, as: seat)
            }
            return
        }
        guard let at = devices.firstIndex(where: { $0.connection == from && $0.session == message.s && $0.visit == visit?.id }) else { return }
        let device = devices[at]
        switch message.k {
        case "state":
            devices[at].state = message
            if controlling == device.id { heardState(message) }
            if visit != nil { neededChanged() }
        case "queue":
            if controlling == device.id { heardQueue(message, device) }
        case "watch":
            if message.on == true {
                seat.watchers.insert(from)
                shareQueue(to: from, as: seat)
                shareState(always: true, to: from, as: seat)
            } else {
                seat.watchers.remove(from)
            }
        case "cmd":
            if message.to == seat.session { Task { await obey(message, device) } }
        case "done":
            if message.to == seat.session, let c = message.c { orders.removeValue(forKey: c)?(message) }
        case "moved":
            if visit == nil, message.to == saved.id { moveOn(message, seat) }
        case "removed":
            if visit == nil, message.to == saved.id { wasRemoved() }
        case "bye":
            if let visit { visits.end(visit, .there) }
        case "nap":
            if let visit { visits.naps(visit) }
        case "art":
            if let visit, let id = message.id { sendCover(visit, id) }
        case "pic":
            if let visit, let id = message.id { visits.covers.heard(visit.id, id, message.d.flatMap(ConnectCrypto.bytes(base64url:))) }
        case "rtc":
            if let visit, message.to == seat.session { visit.music.heard(message) }
        default:
            break
        }
    }

    /** The other device wants a cover of one of this one's songs. */
    private func sendCover(_ visit: Visit, _ id: String) {
        let url = visit.music.offeredSong(id).flatMap { coverURL($0.artworkId, 400, client: graph.auth.client) }
        Task {
            var message = ConnectMessage("pic")
            message.id = id
            if let url, let image = await ImageLoader.shared.image(url, pixelSize: VisitCovers.side) {
                message.d = image.jpegData(compressionQuality: 0.8).map(ConnectCrypto.base64url)
            }
            if !visit.over { _ = ask(visit.id, message) }
        }
    }

    private func heardHello(_ connection: String, _ hello: ConnectMessage, _ seat: Seat) {
        guard let from = hello.id, let given = hello.name, let os = hello.os, let pub = hello.pub else { return }
        let visit = seat.visit
        let name = String(given.prefix(Self.nameLength))
        if let visit {
            // The code let in one device, and only that one.
            guard from == visit.peer.id else { return }
            visits.here(visit, connection, name: name, os: os)
        }
        let id = visit?.id ?? from
        answered[id] = looks
        let old = devices.first { $0.id == id }
        let device = LinkedDevice(
            id: id,
            name: name,
            os: os,
            connection: connection,
            session: hello.s,
            pub: pub,
            sameLibrary: visit == nil && hello.lib == "n" && group?.account == true,
            state: old?.session == hello.s ? old?.state : nil,
            visit: visit?.id
        )
        devices = (devices.filter { $0.id != id } + [device]).sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
        if visit == nil { remember(KnownDevice(id: id, name: name, os: os)) }
        // Back after a dropout, while this Kultr is its remote control.
        if controlling == id, !watching || old?.session != hello.s {
            grace?.cancel()
            watch(device, true)
        }
    }

    private func watch(_ device: LinkedDevice, _ on: Bool) {
        var message = ConnectMessage("watch")
        message.on = on
        watching = on
        say(message, to: device)
    }

    private func remember(_ device: KnownDevice) {
        guard let profile else { return }
        let list = saved.known[profile.id] ?? []
        if list.contains(device) { return }
        saved.known[profile.id] = list.filter { $0.id != device.id } + [device]
        save()
        known = saved.known[profile.id] ?? []
    }

    /** Off the list. One that was only slow to answer still hears of changes. */
    private func gone(_ connection: String, visit: String?) {
        guard let device = devices.first(where: { $0.connection == connection && $0.visit == visit }) else { return }
        devices.removeAll { $0.id == device.id }
        if let visit {
            // A visit lasts a while longer than this, and ends for both at once.
            if let visit = visits[visit] { visits.lost(visit) }
            neededChanged()
        } else if controlling == device.id {
            // It may only have changed networks.
            startGrace()
        }
    }

    private func startGrace() {
        grace?.cancel()
        grace = after(Self.graceSeconds) { [weak self] in
            guard let self, self.controlling != nil, self.controlled == nil, !self.asleep, self.visits[self.controlling] == nil else { return }
            let name = self.controlledName ?? "The other device"
            self.letGo()
            self.graph.messages.show("\(name) can't be reached any more.", .warning)
        }
    }

    // ---------------------------------------------------- being let in --

    /**
     * Asks the devices in `room` to let this one in. First comes only a
     * commitment to this device's key. A linked device answers it with
     * something only the group can work out, and out of both comes the number
     * both screens show; docs/KONNEKT.md says why.
     */
    private func ask(room: String, key: Data, account: Bool) {
        let mine = turn
        let asked = Question(lock: ConnectLock.link(room: room, key: key), account: account)
        line?.close()
        me = nil
        group = nil
        question = asked
        phase = .asking
        number = nil
        company = false
        unanswered = false
        devices = visitors
        requests = []
        let knock = { [weak self] in
            guard let self, self.isAsking(asked, mine) else { return }
            // The answer only counts for a while. A new question brings a new number.
            if asked.check != nil, Date().timeIntervalSince(asked.checkedAt) > 9 * 60 {
                self.ask(room: room, key: key, account: account)
            } else {
                self.knock(asked, mine)
            }
        }
        line = MessengerLine(room: room, events: .init(
            open: { [weak self] others in
                guard let self, self.isAsking(asked, mine) else { return }
                self.company = !others.isEmpty
                knock()
            },
            message: { [weak self] _, sealed in
                guard let self, self.isAsking(asked, mine), let answer = asked.lock.read(sealed) else { return }
                self.heardAnswer(answer, to: asked, mine)
            },
            // Someone opened Kultr on another device: it hasn't heard the question.
            joined: { [weak self] _ in
                guard let self, self.isAsking(asked, mine) else { return }
                self.company = true
                knock()
            }
        ))
        if asleep { line?.pause() }
    }

    private func isAsking(_ asked: Question, _ mine: Int) -> Bool { mine == turn && question === asked && phase == .asking }

    private func knock(_ asked: Question, _ mine: Int) {
        asked.count += 1
        var message = ConnectMessage("ask")
        message.s = asked.session
        message.n = asked.count
        message.id = saved.id
        message.name = name
        message.os = "ios"
        message.q = asked.q
        if let check = asked.check {
            message.pub = asked.pub
            message.r = ConnectCrypto.base64url(asked.r)
            message.t = check.t
        }
        if let sealed = try? asked.lock.seal(message) { line?.send(sealed) }
        silent?.cancel()
        guard asked.check == nil else { return }
        silent = after(Self.silentSeconds) { [weak self] in
            guard let self, self.isAsking(asked, mine), asked.check == nil, self.company else { return }
            self.unanswered = true
        }
    }

    private func heardAnswer(_ answer: ConnectMessage, to asked: Question, _ mine: Int) {
        guard answer.to == saved.id, answer.q == asked.q else { return }
        switch answer.k {
        case "check":
            // The first answer counts: another one can't change the number.
            guard asked.check == nil, let given = ConnectCrypto.bytes(base64url: answer.a ?? "") else { return }
            asked.check = answer
            asked.checkedAt = Date()
            number = ConnectCrypto.checkNumber(asked.q, asked.r, given)
            unanswered = false
            knock(asked, mine)
        case "deny":
            phase = .denied
        case "allow":
            // Nobody can have compared a number that wasn't shown yet.
            guard let check = asked.check, let step = check.t, let giver = answer.pub, let box = answer.box,
                  let given = try? ConnectCrypto.open(box: box, giver: giver, for: saved.id, with: asked.keys),
                  let handover = try? JSONDecoder().decode(Handover.self, from: given)
            else { return }
            let joined = DeviceGroup(secret: handover.s, link: handover.p, account: asked.account)
            // The number came from this group, and nobody in between.
            guard ConnectCrypto.base64url(ConnectCrypto.checkAnswer(joined.secretBytes, asked.q, step: step)) == check.a else { return }
            // Only the account's own devices know the secret this room is made from.
            if asked.account && joined.room != asked.lock.room { return }
            guard asked.account else {
                // Whoever has the code is the device that showed it.
                meet(joined)
                linked()
                return
            }
            // Everyone who can change the account's playlists could have led this
            // device to a group of their own. Only the person knows better.
            offered = (joined, mine)
            line?.close()
            line = nil
            phase = .confirming
        default:
            break
        }
    }

    private func linked() {
        graph.messages.success("This device is linked. Your devices are under Konnekt.")
    }

    /** The answer to "Did you just allow this device?" */
    func confirmLink(_ yes: Bool) {
        guard let (joined, mine) = offered else { return }
        offered = nil
        guard mine == turn, phase == .confirming else { return }
        if yes {
            meet(joined)
            linked()
            return
        }
        phase = .denied
        graph.messages.show(
            "Not linked. If none of your devices asked you, someone else can get into your Navidrome account: change its password.", .warning, long: true
        )
    }

    private func closeRequests(_ questions: [String]) {
        for q in questions { doors[q] = nil }
        requests.removeAll { questions.contains($0.q) }
    }

    private func forgetRequests(of connection: String) {
        closeRequests(doors.filter { $0.value.from == connection }.map(\.key))
    }

    private func heardAtTheDoor(_ from: String, _ message: ConnectMessage, line: MessengerLine, lock: ConnectLock) {
        if message.k == "check" { return }
        guard message.k == "ask" else {
            // Answered on another device.
            if let q = message.q, doors[q]?.id == message.to { closeRequests([q]) }
            return
        }
        guard let id = message.id, let name = message.name.map({ String($0.prefix(Self.nameLength)) }), let os = message.os, let group, id != saved.id else { return }
        guard let q = message.q else {
            // Up to 2.4, a device in between could have made the numbers match.
            if Date().timeIntervalSince(oldKultrAt) > 600 {
                graph.messages.show("“\(name)” wants to be linked for Konnekt, but its Kultr is too old. Update it first.", .warning, long: true)
            }
            oldKultrAt = Date()
            return
        }
        guard !refused.contains(q), line === codeLine ? codeKeeper.hears(q) : keeper.hears(q) else { return }
        guard let pub = message.pub else {
            let step = Doorkeeper.step()
            var answer = ConnectMessage("check")
            answer.s = ConnectCrypto.newSession()
            answer.n = 1
            answer.to = id
            answer.q = q
            answer.t = step
            answer.a = ConnectCrypto.base64url(ConnectCrypto.checkAnswer(group.secretBytes, q, step: step))
            if let sealed = try? lock.seal(answer) { line.send(sealed, to: from) }
            return
        }
        guard let r = ConnectCrypto.bytes(base64url: message.r ?? ""), let step = message.t,
              Doorkeeper.timely(step), ConnectCrypto.commitment(pub, r) == q
        else { return }
        let number = ConnectCrypto.checkNumber(q, r, ConnectCrypto.checkAnswer(group.secretBytes, q, step: step))
        // One for each connection, and none that pushes another off the screen.
        closeRequests(doors.filter { $0.key != q && $0.value.from == from }.map(\.key))
        if doors[q] == nil && doors.count >= Doorkeeper.waiting { return }
        doors[q] = Door(line: line, lock: lock, id: id, pub: pub, from: from)
        let request = JoinRequest(q: q, device: id, name: name, os: os, number: number)
        if let at = requests.firstIndex(where: { $0.q == q }) {
            requests[at] = request
        } else {
            requests.append(request)
        }
    }

    /** The answer to "Allow this device?" about the question `q`. */
    func answer(_ q: String, allow: Bool) {
        let door = doors[q]
        closeRequests([q])
        guard let door, let group else { return }
        var message = ConnectMessage(allow ? "allow" : "deny")
        message.s = ConnectCrypto.newSession()
        message.n = 1
        message.to = door.id
        message.q = q
        if allow {
            guard let value = try? JSONEncoder().encode(Handover(s: group.secret, p: group.link)),
                  let made = try? ConnectCrypto.box(for: door.id, asker: door.pub, value)
            else { return }
            message.pub = made.pub
            message.box = made.box
        } else {
            refused.insert(q)
        }
        if let sealed = try? door.lock.seal(message) { door.line.send(sealed) }
        guard allow else { return }
        if door.line === codeLine {
            // The code has done its work.
            hideCode()
        } else {
            // Through the account, the other end asks back.
            graph.messages.show("Now confirm it on the other device.")
        }
    }

    /** Leaves the question for another time, or another device. */
    func ignoreRequests() { closeRequests(requests.map(\.q)) }

    // ------------------------------------------------------------- codes --

    /** Shows a code another device can type in to be linked with this one. */
    func showCode() {
        hideCode()
        guard profile != nil else { return }
        // The phone's own music has no account to meet through: the first code makes the group.
        if group == nil { meet(.new(account: false)) }
        let mine = turn
        let code = ConnectCrypto.newCode()
        self.code = code
        Task {
            // On its own: this takes a moment on purpose.
            let link = await Task.detached { ConnectCrypto.link(ofCode: code) }.value
            guard mine == turn, self.code == code else { return }
            let lock = ConnectLock.link(room: link.room, key: link.key)
            codeKeeper = Doorkeeper()
            codeLine = MessengerLine(room: link.room, events: .init(
                open: { _ in },
                message: { [weak self] from, sealed in
                    guard let self, let line = self.codeLine, line.room == link.room, let message = lock.read(sealed) else { return }
                    self.heardAtTheDoor(from, message, line: line, lock: lock)
                },
                left: { [weak self] in self?.forgetRequests(of: $0) }
            ))
            codeTimer = after(Self.codeSeconds) { [weak self] in self?.hideCode() }
        }
    }

    func hideCode() {
        codeTimer?.cancel()
        let old = codeLine
        codeLine = nil
        // An answer may still be on its way through it.
        if let old { _ = after(3) { old.close() } }
        code = nil
    }

    /** Asks the device that shows `code` to link this one. */
    private func enterCode(_ code: String) {
        // Typing in a code says it all: the switch goes on with it.
        if !enabled { setEnabled(true) }
        guard profile != nil else {
            graph.messages.show("Sign in to a server or choose a music folder first.", .warning)
            return
        }
        turn += 1
        let mine = turn
        retry?.cancel()
        letGoOfOwn()
        hideCode()
        phase = .connecting
        Task {
            let link = await Task.detached { ConnectCrypto.link(ofCode: code) }.value
            if mine == turn { ask(room: link.room, key: link.key, account: false) }
        }
    }

    // -------------------------------------------------------- the switch --

    func setEnabled(_ on: Bool) {
        // Switched off, this device is nobody's: the visits end too.
        if !on { visits.endAll() }
        saved.enabled = on
        save()
        enabled = on
        refreshConnection()
    }

    func rename(_ text: String) {
        saved.name = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.nameLength))
        save()
        name = saved.name.isEmpty ? Self.defaultName : saved.name
        for seat in rooms { greet(askBack: false, as: seat) }
    }

    /** From "waiting to be let in" or "not allowed": asks again, or goes back to the group it had. */
    func askAgain() {
        turn += 1
        let mine = turn
        retry?.cancel()
        line?.close()
        line = nil
        phase = .connecting
        Task { await find(mine) }
    }

    /** Nobody left to let this device in: a new group that begins with it. The others have to ask from now on. */
    func startOver() {
        guard let client = graph.auth.client, let profile, !profile.isLocal else { return }
        turn += 1
        let mine = turn
        line?.close()
        line = nil
        phase = .connecting
        Task {
            do {
                for link in try await client.findLinks() { try await client.deletePlaylist(link.playlistId) }
            } catch {
                guard mine == turn else { return }
                phase = .offline
                findAgain(in: 20, mine)
                return
            }
            saved.known[profile.id] = []
            save()
            if mine == turn { await found(client, .new(account: true), mine) }
        }
    }

    /**
     * Removes a device. The group gets a new secret, which every other device
     * that is connected is handed in a box only it can open; the removed one
     * is left with the old one. Devices that are off right now have to ask
     * again.
     *
     * The link in the account changes first: while it still leads to the old
     * room, the removed device would find its way back to whoever comes there.
     */
    func removeDevice(_ id: String) {
        guard let profile, let group, me != nil else { return }
        let next = DeviceGroup.new(account: group.account)
        guard let value = try? JSONEncoder().encode(Handover(s: next.secret, p: next.link)) else { return }
        let client = graph.auth.client
        let mine = turn
        Task {
            if next.account {
                do {
                    guard let client else { throw URLError(.notConnectedToInternet) }
                    let links = try await client.findLinks()
                    try await client.writeLink(room: next.room, key: next.linkBytes, playlistId: links.first?.playlistId)
                } catch {
                    graph.messages.show("Your server couldn't be reached, so the device wasn't removed. Try again when it answers.", .warning, long: true)
                    return
                }
            }
            // Kept at once: from here on nobody else has the new secret.
            saveGroup(next, profile.id)
            // Another library was picked meanwhile, or the switch turned off.
            guard mine == turn, self.group == group else { return }
            if controlling == id { letGo() }
            let own = devices.filter { $0.visit == nil }
            for device in own {
                var message = ConnectMessage(device.id == id ? "removed" : "moved")
                message.to = device.id
                if device.id != id {
                    guard let made = try? ConnectCrypto.box(for: device.id, asker: device.pub, value) else { continue }
                    message.pub = made.pub
                    message.box = made.box
                }
                say(message, to: device)
            }
            let kept = Set(own.map(\.id)).subtracting([id])
            saved.known[profile.id] = (saved.known[profile.id] ?? []).filter { kept.contains($0.id) }
            save()
            known = saved.known[profile.id] ?? []
            turn += 1
            let then = turn
            phase = .connecting
            // The messages above are still on their way out.
            try? await Task.sleep(nanoseconds: 400_000_000)
            if then == turn { meet(next) }
        }
    }

    private func moveOn(_ message: ConnectMessage, _ was: Seat) {
        guard let group, let profile, let pub = message.pub, let box = message.box,
              let given = try? ConnectCrypto.open(box: box, giver: pub, for: saved.id, with: was.keys),
              let handover = try? JSONDecoder().decode(Handover.self, from: given)
        else { return }
        // Whoever moved along says hello there; the others aren't linked any more.
        saved.known[profile.id] = []
        save()
        known = []
        turn += 1
        meet(DeviceGroup(secret: handover.s, link: handover.p, account: group.account))
    }

    private func wasRemoved() {
        if let profile { forget(profile.id) }
        setEnabled(false)
        graph.messages.show("This device was removed from Konnekt.", .warning)
    }

    // ---------------------------------------------------- shared devices --

    /** Shows a code that connects one other device for a while, whoever's it is. */
    func showVisitCode() {
        if !enabled { setEnabled(true) }
        visits.showCode()
    }

    /** What was typed or scanned: links this device, connects it with somebody else's, or finds a new one to sign in. */
    func enter(_ typed: TypedCode) {
        switch typed.kind {
        case .link: enterCode(typed.code)
        case .visit: visits.enterCode(typed.code)
        case .login:
            guard graph.auth.ownLogin != nil else { return }
            Task {
                guard await !logins.look(for: typed.code) else { return }
                graph.messages.show("No device answered to this code. Check it, and that the other device still shows it.", .warning, long: true)
            }
        }
    }

    /** The ✕ beside its name. */
    func disconnect(_ visit: String) {
        if let visit = visits[visit] { visits.end(visit, .here) }
    }

    /** For the player: a song of somebody else's. Nil when that device isn't connected any more. */
    func visitorSong(_ song: Song) -> VisitorSong? {
        visits[song.kultrVisit?.visit].map { VisitorSong(visit: $0, song: song) }
    }

    /** The picture behind a visitor's cover id (`Visiting.cover`), or nil when there is none. */
    func cover(_ visit: String, _ song: String) async -> Data? {
        visits[visit] == nil ? nil : await visits.covers.get(visit, song)
    }

    // ----------------------------------------------- in the background --

    /**
     * A shared device plays music it gets straight from this iPhone: if iOS
     * put Kultr to sleep now, the music there would stop.
     */
    private var isNeeded: Bool {
        devices.contains { visits[$0.visit]?.serving == true && $0.isPlaying && $0.state?.song?.v == true }
    }

    /** That may have changed. */
    func neededChanged() {
        if inBackground { napOrStay() }
    }

    private func napOrStay() {
        guard inBackground else { return }
        let playing = graph.player.ownState.isActive
        let needed = isNeeded && !asleep
        if playing || needed {
            if asleep || nap != nil { wake() }
        } else {
            napSoon()
        }
        if needed && !playing { graph.awake.start() } else { graph.awake.stop() }
    }

    /**
     * iOS stops an app in the background soon after its music does. Until
     * then the others can still press play here; before it happens, this
     * device says goodbye, so nobody waits for an answer.
     */
    private func napSoon() {
        guard line != nil || !visits.all.isEmpty, !asleep, nap == nil else { return }
        napTask = UIApplication.shared.beginBackgroundTask(withName: "kultr.devices") { [weak self] in
            MainActor.assumeIsolated { self?.sleep() }
        }
        nap = after(Self.napSeconds) { [weak self] in self?.sleep() }
    }

    private func sleep() {
        nap?.cancel()
        nap = nil
        if !asleep {
            asleep = true
            graph.awake.stop()
            visits.sleep()
            line?.pause()
            codeLine?.pause()
            if phase == .ready { phase = .offline }
        }
        let task = napTask
        napTask = .invalid
        guard task != .invalid else { return }
        // Long enough to hang up properly.
        _ = after(1) { UIApplication.shared.endBackgroundTask(task) }
    }

    private func wake() {
        logins.wake()
        nap?.cancel()
        nap = nil
        if napTask != .invalid {
            UIApplication.shared.endBackgroundTask(napTask)
            napTask = .invalid
        }
        if asleep {
            asleep = false
            if phase == .offline, me != nil { phase = .connecting }
            line?.resume()
            codeLine?.resume()
            visits.wake()
        } else if !inBackground {
            line?.resume()
            visits.wake()
            lookAround()
        }
    }

    // --------------------------------------------- playing for the others --

    private static func now() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }

    /** The player here did something: the others may want to know. */
    func playerChanged() {
        napOrStay()
        if rooms.isEmpty { return }
        let own = graph.player.ownState
        if isWatched, queueTimer == nil {
            let ids = own.queue.map(\.key)
            // A long queue travels in part, and the part moves along with the track.
            if ids != sharedQueue || (own.index != sharedIndex && ids.count > ConnectProtocol.window) {
                queueTimer = after(0.2) { [weak self] in
                    self?.queueTimer = nil
                    self?.shareQueue()
                }
            }
        }
        shareSoon()
    }

    private func shareSoon() {
        guard shareTimer == nil, !rooms.isEmpty else { return }
        shareTimer = after(0.15) { [weak self] in
            self?.shareTimer = nil
            self?.shareState(always: false)
        }
    }

    /** `song` as a device on `visit` hears of it, or one of the person's own. */
    private func ref(_ song: Song, karousel: Bool = false, for visit: Visit?) -> SongRef {
        visit?.music.ref(song, karousel: karousel) ?? SongRef(song, karousel: karousel)
    }

    /** What this device itself is doing. As a remote control, its own music is paused and out of sight. */
    private func stateMessage(for visit: Visit?) -> ConnectMessage {
        let own = graph.player.ownState
        var message = ConnectMessage("state")
        if own.current == nil {
            message.p = "idle"
        } else if own.isPlaying {
            message.p = "playing"
        } else {
            message.p = own.playWhenReady && own.buffering ? "loading" : "paused"
        }
        message.i = own.index
        message.total = own.queue.count
        message.pos = Double(max(0, graph.player.ownPositionMs))
        message.dur = Double(max(0, own.durationMs))
        message.vol = graph.volume.percent.rounded()
        message.shuffle = own.shuffle
        message.karousel = own.karousel
        message.repeats = own.repeatMode.rawValue
        message.src = graph.player.source
        message.song = own.current.map { ref($0, for: visit) }
        return message
    }

    /** Tells the others what is playing here, when that changed or `always`: everyone, one room, or one device in it. */
    private func shareState(always: Bool, to connection: String? = nil, as seat: Seat? = nil) {
        let audience = seat.map { [$0] } ?? rooms
        if audience.isEmpty { return }
        let state = stateMessage(for: nil)
        let pos = state.pos ?? 0
        var signature = state
        signature.pos = nil
        signature.dur = ((state.dur ?? 0) / 1000).rounded()
        if !always, let shared {
            // The others run the clock themselves; only a jump is news.
            let expected = shared.pos + (state.p == "playing" ? Self.now() - shared.at : 0)
            if signature == shared.signature && abs(expected - pos) < 1_500 { return }
        }
        if connection == nil && seat == nil { shared = (signature, pos, Self.now()) }
        for one in audience { say(one.visit == nil ? state : stateMessage(for: one.visit), to: connection, as: one) }
    }

    /** The queue, for one device that asked or for everyone who shows it. */
    private func shareQueue(to connection: String? = nil, as seat: Seat? = nil) {
        let own = graph.player.ownState
        let part = ConnectProtocol.windowOf(total: own.queue.count, index: own.index)
        if connection == nil {
            sharedQueue = own.queue.map(\.key)
            sharedIndex = own.index
        }
        for one in seat.map({ [$0] }) ?? rooms {
            let listeners = connection.map { [$0] } ?? one.watchers
            if listeners.isEmpty { continue }
            var message = ConnectMessage("queue")
            message.from = part.lowerBound
            message.total = own.queue.count
            message.i = own.index
            message.songs = own.queue[part].map { ref($0.song, karousel: $0.karousel, for: one.visit) }
            for listener in listeners { say(message, to: listener, as: one) }
        }
    }

    private func obey(_ command: ConnectMessage, _ from: LinkedDevice) async {
        func finish(_ result: OrderResult) {
            var done = ConnectMessage("done")
            done.to = command.s
            done.c = command.c
            done.ok = result.ok
            if result.missing > 0 { done.missing = result.missing }
            done.why = result.why
            say(done, to: from)
            shareSoon()
        }
        // Two devices can't be each other's remote control: this one plays now.
        letGo()
        let player = graph.player
        let own = player.ownState
        switch command.order {
        case "play":
            if !own.isActive { player.toggle() }
        case "pause":
            if own.isActive { player.pause() }
        case "next":
            player.next()
        case "previous":
            player.previous()
        case "mix":
            if !player.mixNow() { player.next() }
        case "seek":
            player.seekTo(Int64(max(0, command.pos ?? 0)))
        case "volume":
            graph.volume.set(command.vol ?? 100)
        case "shuffle":
            player.cycleShuffle()
        case "repeat":
            player.cycleRepeat()
        case "clear":
            player.clearUpcoming()
        case "give":
            // It wants to hear there what plays here: the same as picking it from here.
            finish(OrderResult(ok: true))
            playOn(from.id)
            return
        case "jump", "remove", "move":
            guard let index = command.i, let id = command.id,
                  let place = ConnectProtocol.place(of: id, near: index, in: own.queue.map { Visiting.wireId($0.song, from.visit) })
            else { break }
            if command.order == "jump" {
                player.jumpTo(place)
            } else if command.order == "remove" {
                player.remove(place)
            } else {
                player.move(place, min(own.queue.count - 1, max(0, command.dest ?? place)))
            }
        case "add", "start", "load":
            finish(await take(command, from))
            return
        default:
            finish(OrderResult(why: "failed"))
            return
        }
        finish(OrderResult(ok: true))
    }

    /** Songs from another device: into the queue, played, or taken over as they are. */
    private func take(_ command: ConnectMessage, _ from: LinkedDevice) async -> OrderResult {
        let refs = command.songs ?? []
        let all = await songs(for: refs, from: from, base: command.b)
        let songs = all.compactMap { $0 }
        let missing = all.count - songs.count
        guard !songs.isEmpty else { return OrderResult(missing: missing, why: "missing") }
        let player = graph.player
        if command.order == "add" {
            if command.at == "next" { player.playNext(songs) } else { player.enqueue(songs) }
            return OrderResult(ok: true, missing: missing)
        }
        // The song asked for, or the next one after it that is here.
        let asked = min(max(0, command.i ?? 0), all.count - 1)
        let index = min(all[..<asked].compactMap { $0 }.count, songs.count - 1)
        let play = command.order == "start" || command.play == true
        // Somebody else's music: make sure it gets here before anything stops.
        if songs[index].kultrVisit != nil, !songs[index].isRadio {
            guard let visit = visits[from.visit], await visit.music.reach(songs[index]) else { return OrderResult(missing: missing, why: "unreachable") }
        }
        if command.order == "start" {
            player.play(songs, startIndex: index, shuffle: player.ownState.shuffle)
            player.source = command.src ?? ""
        } else {
            player.takeOver(
                songs,
                karousel: zip(refs, all).filter { $0.1 != nil }.map { $0.0.k == true },
                index: index,
                positionMs: all[asked] == nil ? 0 : Int64(max(0, command.pos ?? 0)),
                play: play,
                source: command.src ?? "",
                repeats: RepeatMode(rawValue: command.repeats ?? "") ?? .off
            )
        }
        guard play else { return OrderResult(ok: true, missing: missing) }
        let sounds = await player.settled()
        if sounds && command.order == "load" { graph.messages.show("\(from.name) moved its music here.") }
        return OrderResult(ok: sounds, missing: missing, why: sounds ? nil : "failed")
    }

    /**
     * The songs in this library; nil for the ones it doesn't have. On a visit
     * the songs are the other device's and play from there, but for those it
     * got from here in the first place.
     */
    private func songs(for refs: [SongRef], from: LinkedDevice, base: String? = nil) async -> [Song?] {
        let library = graph.library
        let wanted = from.visit == nil ? refs : refs.filter { $0.v == true }
        let have = wanted.isEmpty ? [] : await library.songsByIds(wanted.map(\.id))
        let byId = Dictionary(have.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard let visit = from.visit else {
            return await ConnectProtocol.findSongs(refs, sameLibrary: from.sameLibrary, byId: byId) { await library.allSongs() }
        }
        var covers: [String: String] = [:]
        return refs.map { ref in
            if ref.v == true { return byId[ref.id] ?? visits[visit]?.music.offeredSong(ref.id) }
            // A third device's: only the one it is on has a way to it.
            if Visiting.isVisiting(ref.id) { return nil }
            var cover = ref.id
            if let album = ref.ai {
                cover = covers[album] ?? ref.id
                covers[album] = cover
            }
            return ref.visitor(visit, base: base, cover: cover)
        }
    }

    /** Songs as they travel to `device`, on a visit with addresses it can play them from. */
    private func packed(_ songs: [(song: Song, karousel: Bool)], for device: LinkedDevice) async -> Packed {
        if let visit = visits[device.visit] { return await visit.music.pack(songs) }
        return Packed(refs: songs.map { SongRef($0.song, karousel: $0.karousel) })
    }

    // ------------------------------------------ being the remote control --

    private func order(_ device: LinkedDevice, _ what: ConnectMessage) async -> OrderResult {
        orderCount += 1
        let c = orderCount
        let limit = what.order == "start" || what.order == "load" ? Self.loadSeconds : Self.orderSeconds
        return await withCheckedContinuation { continuation in
            let timer = after(limit) { [weak self] in self?.orders.removeValue(forKey: c)?(nil) }
            orders[c] = { done in
                timer.cancel()
                continuation.resume(returning: OrderResult(ok: done?.ok ?? false, missing: done?.missing ?? 0, why: done == nil ? "failed" : done?.why))
            }
            var message = what
            message.to = device.session
            message.c = c
            say(message, to: device)
        }
    }

    /** Tells the controlled device to do something, and the person when it couldn't. */
    private func tell(_ what: ConnectMessage) { tell { _ in what } }

    private func tell(_ what: @escaping (LinkedDevice) async -> ConnectMessage) {
        guard let device = controlled, seat(with: device)?.line.isOpen == true else {
            graph.messages.show("\(controlledName ?? "That device") can't be reached right now.", .warning)
            return
        }
        Task { _ = report(device, await order(device, await what(device))) }
    }

    @discardableResult
    private func report(_ device: LinkedDevice, _ result: OrderResult) -> Bool {
        if result.ok {
            if result.missing > 0 { graph.messages.show("\(Format.count(result.missing, "track")) left out: not on \(device.name).") }
            return true
        }
        switch result.why {
        case "blocked": graph.messages.show("\(device.name) has to be clicked once before it may play. Then try again.", .warning, long: true)
        case "missing": graph.messages.show("\(device.name) doesn't have this music.", .warning)
        case "unreachable":
            graph.messages.show(
                "The music can't get to \(device.name): your server can't be reached from there, and the two devices found no direct way to each other. It may work when one of them is on another network.",
                .warning, long: true
            )
        default: graph.messages.show("\(device.name) didn't answer.", .warning)
        }
        return false
    }

    private func clockNow() -> Double {
        let pos = clock.pos + (clock.runs ? Self.now() - clock.at : 0)
        return clock.dur > 0 ? min(pos, clock.dur) : pos
    }

    private func setClock(_ pos: Double, runs: Bool, dur: Double? = nil) {
        clock = (pos, Self.now(), runs, dur ?? clock.dur)
    }

    private func heardState(_ state: ConnectMessage) {
        theirs = state
        setClock(state.pos ?? 0, runs: state.p == "playing", dur: state.dur ?? 0)
        if Self.now() > volumeHeldUntil { volume = state.vol }
        // The queue comes in its own message; until it does, the old one stays.
        let index = (state.i ?? 0) - shownFrom
        if shown.indices.contains(index), shown[index].id == state.song?.id { shownIndex = index }
        showTheirs()
    }

    private func heardQueue(_ message: ConnectMessage, _ device: LinkedDevice) {
        queueCount += 1
        let mine = queueCount
        Task {
            let refs = message.songs ?? []
            let found = await songs(for: refs, from: device)
            // Another one may have come in the meantime.
            guard mine == queueCount, controlling == device.id else { return }
            shown = zip(refs, found).map { ref, song in
                // Not in this library: shown by name, without a cover it couldn't load.
                Shown(song: song ?? ref.stranger, id: ref.id, karousel: ref.k == true, here: song != nil)
            }
            shownFrom = message.from ?? 0
            shownIndex = (message.i ?? 0) - shownFrom
            showTheirs()
        }
    }

    /** Puts the other device's player on this screen. */
    private func showTheirs() {
        guard controlling != nil else { return }
        let state = theirs
        let playing = state?.p == "playing"
        let loading = state?.p == "loading"
        let current = shown.indices.contains(shownIndex) ? shown[shownIndex].song : nil
        graph.player.show(PlayerUiState(
            queue: shown.enumerated().map {
                QueueEntry(index: $0.offset, song: $0.element.song, key: "\($0.offset + shownFrom):r:\($0.element.id)", karousel: $0.element.karousel)
            },
            index: current == nil ? -1 : shownIndex,
            current: current,
            isPlaying: playing,
            playWhenReady: playing || loading,
            buffering: loading,
            ended: false,
            shuffle: state?.shuffle ?? false,
            karousel: state?.karousel ?? false,
            repeatMode: RepeatMode(rawValue: state?.repeats ?? "") ?? .off,
            durationMs: Int64(clock.dur > 0 ? clock.dur : Double(current?.duration ?? 0) * 1000)
        ))
    }

    /**
     * Shows `device`'s music here instead of this device's own. `first` is
     * where the queue on screen begins in that device's, when it was just
     * moved there; otherwise the screen starts with the song that plays there.
     */
    private func takeControl(_ device: LinkedDevice, first: Int?) {
        let player = graph.player
        let screen = player.state
        if let before = controlled, controlling != device.id { watch(before, false) }
        if let first {
            shown = screen.queue.map { Shown(song: $0.song, id: Visiting.wireId($0.song, device.visit), karousel: $0.karousel, here: true) }
            shownFrom = first
            shownIndex = screen.index
        } else {
            let song = device.state?.song
            shown = song.map {
                if let visit = device.visit, $0.v != true { return [Shown(song: $0.visitor(visit, base: nil), id: $0.id, karousel: false, here: true)] }
                return [Shown(song: device.sameLibrary ? $0.song : $0.stranger, id: $0.id, karousel: false, here: device.sameLibrary)]
            } ?? []
            shownFrom = device.state?.i ?? 0
            shownIndex = song == nil ? -1 : 0
        }
        grace?.cancel()
        volumeHeldUntil = 0
        volume = device.state?.vol
        controlling = device.id
        player.control(self)
        if let state = device.state { heardState(state) } else { showTheirs() }
        watch(device, true)
        shareSoon()
    }

    /** Stops being the remote control. That device plays on; this one shows its own music again, paused. */
    func letGo() {
        guard controlling != nil else { return }
        if let device = controlled { watch(device, false) }
        grace?.cancel()
        queueCount += 1
        controlling = nil
        volume = nil
        theirs = nil
        shown = []
        graph.player.control(nil)
    }

    /**
     * Picking a device. What plays here moves there, song, place and queue.
     * If nothing plays here but music is on there already, this just becomes
     * its remote control.
     */
    func playOn(_ id: String) {
        guard let device = devices.first(where: { $0.id == id }), busy == nil, controlling != id else { return }
        let player = graph.player
        let screen = player.state
        let playing = screen.isActive
        if screen.queue.isEmpty || (!playing && device.isPlaying) {
            takeControl(device, first: nil)
            return
        }
        let from = controlled
        let part = ConnectProtocol.windowOf(total: screen.queue.count, index: screen.index)
        let index = max(0, screen.index) - part.lowerBound
        busy = id
        Task {
            let songs = await packed(screen.queue[part].map { ($0.song, $0.karousel) }, for: device)
            let result = await order(device, .load(
                songs,
                index: index,
                positionMs: player.positionMs(),
                play: playing,
                source: from == nil ? player.source : (theirs?.src ?? ""),
                repeats: screen.repeatMode.rawValue
            ))
            busy = nil
            guard report(device, result), let there = devices.first(where: { $0.id == id }) else { return }
            if let from { Task { _ = await order(from, .order("pause")) } }
            takeControl(there, first: -part.lowerBound)
        }
    }

    /** Brings the music back to this device, and pauses the other one. */
    func playHere() {
        guard controlling != nil else { return }
        let queue = shown
        let at = shownIndex
        if let there = controlled, let visit = there.visit, queue.indices.contains(at), queue[at].song.kultrVisit?.visit == visit {
            // Its music, not ours: it has to send it over, as if it had picked this device.
            if busy != nil { return }
            busy = deviceId
            Task {
                let result = await order(there, .order("give"))
                busy = nil
                report(there, result)
            }
            return
        }
        let songs = queue.filter(\.here)
        if !queue.isEmpty && songs.isEmpty {
            graph.messages.show("This music isn't on this iPhone, so it plays on over there.", .warning)
            letGo()
            return
        }
        let playing = theirs?.p == "playing" || theirs?.p == "loading"
        let here = queue.indices.contains(at) && queue[at].here
        let position = here ? Int64(clockNow()) : 0
        let index = min(queue.prefix(max(0, at)).filter(\.here).count, songs.count - 1)
        let source = theirs?.src ?? ""
        let repeats = RepeatMode(rawValue: theirs?.repeats ?? "") ?? .off
        if let device = controlled { Task { _ = await order(device, .order("pause")) } }
        letGo()
        guard !songs.isEmpty else { return }
        graph.player.takeOver(songs.map(\.song), karousel: songs.map(\.karousel), index: index, positionMs: position, play: playing, source: source, repeats: repeats)
    }

    /** The volume slider: the controlled device's, or this iPhone's. */
    func setVolumeShown(_ percent: Double) {
        guard controlling != nil else {
            graph.volume.set(percent)
            return
        }
        volume = percent
        volumeHeldUntil = Self.now() + 1_000
        // Sliders say many things a second; the last one is the one that counts.
        guard volumeTimer == nil else { return }
        volumeTimer = after(0.2) { [weak self] in
            guard let self else { return }
            self.volumeTimer = nil
            if let volume = self.volume { self.tell(.volume(volume)) }
        }
    }
}

// -------------------------------------------------------- the buttons here --

extension DeviceCenter: RemotePlayer {
    func positionMs() -> Int64 { Int64(max(0, clockNow())) }

    /** Shows it at once; the device says it again when it has done it. */
    private func pretend(playing: Bool) {
        setClock(clockNow(), runs: playing)
        theirs?.p = playing ? "playing" : "paused"
        showTheirs()
    }

    func resume() {
        guard theirs?.p != "playing" else { return }
        pretend(playing: true)
        tell(.order("play"))
    }

    func pause() {
        pretend(playing: false)
        tell(.order("pause"))
    }

    func toggle() {
        if theirs?.p == "playing" || theirs?.p == "loading" { pause() } else { resume() }
    }

    func next() { tell(.order("next")) }
    func previous() { tell(.order("previous")) }
    func mix() { tell(.order("mix")) }

    func seek(_ positionMs: Int64) {
        setClock(Double(positionMs), runs: clock.runs)
        guard seekTimer == nil else { return }
        seekTimer = after(0.2) { [weak self] in
            guard let self else { return }
            self.seekTimer = nil
            self.tell(.seek(self.clockNow()))
        }
    }

    func jump(_ index: Int) {
        guard shown.indices.contains(index) else { return }
        tell(.jump(shownFrom + index, id: shown[index].id))
    }

    func remove(_ index: Int) {
        guard shown.indices.contains(index) else { return }
        tell(.remove(shownFrom + index, id: shown[index].id))
    }

    func move(_ from: Int, _ to: Int) {
        guard shown.indices.contains(from) else { return }
        tell(.move(shownFrom + from, id: shown[from].id, dest: shownFrom + to))
    }

    func clearUpcoming() { tell(.order("clear")) }

    func cycleShuffle() -> ShuffleMode {
        tell(.order("shuffle"))
        if theirs?.karousel == true { return .off }
        return theirs?.shuffle == true ? .karousel : .shuffle
    }

    func cycleRepeat() { tell(.order("repeat")) }

    func start(_ songs: [Song], index: Int, source: String) {
        let part = ConnectProtocol.windowOf(total: songs.count, index: index)
        tell { device in .start(await self.packed(songs[part].map { ($0, false) }, for: device), index: index - part.lowerBound, source: source) }
    }

    func add(_ songs: [Song], next: Bool) {
        tell { device in .add(await self.packed(songs.prefix(ConnectProtocol.window).map { ($0, false) }, for: device), next: next) }
    }
}
