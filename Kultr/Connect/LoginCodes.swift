import CryptoKit
import Foundation
import Observation

/**
 * Signing a new device in with a code. The new one shows it, a Kultr that is
 * signed in types it in, and after its person has said yes the login goes
 * over, locked with a key only the two of them have. Konnekt doesn't have to
 * be on for it; only its messenger is used. docs/KONNEKT.md in the Kultr
 * repository has the details.
 */
@MainActor
@Observable
final class LoginCodes {
    enum Over {
        /** The person at the other device said no. */
        case refused
        case old
    }

    /** The new device that shows the code typed in here. */
    struct NewDevice: Equatable {
        let name: String
        let os: String
    }

    /** How passing the login on went. */
    enum Given {
        case signedIn, refused, silent
    }

    /** A code works once, for this long, while it is on the screen. */
    private static let codeSeconds = 600.0
    private static let repeatSeconds = 3.0
    private static let nobodySeconds = 20.0
    /** Reaching the server from the new device may take a while. */
    private static let usedSeconds = 45.0

    // On the new device.
    /** The code on the screen, or nil while there is none. */
    private(set) var code: String?
    /** The device that typed it in, once there is one. */
    private(set) var from: String?
    private(set) var over: Over?

    // On the one that is signed in.
    private(set) var looking = false
    private(set) var found: NewDevice?
    private(set) var giving = false

    @ObservationIgnored private unowned let center: DeviceCenter
    @ObservationIgnored private var shown: Showing?
    @ObservationIgnored private var search: Search?

    init(center: DeviceCenter) {
        self.center = center
    }

    /** Back in Kultr: iOS may have cut the lines meanwhile. */
    func wake() {
        shown?.line?.resume()
        search?.line?.resume()
    }

    /** One end of a room a code opened; both number their messages. */
    @MainActor
    private class End {
        let keys = P256.KeyAgreement.PrivateKey()
        let session = ConnectCrypto.newSession()
        var room = ""
        var linkKey = Data()
        var lock: ConnectLock?
        var line: MessengerLine?
        private var count = 0

        var pub: String { ConnectCrypto.publicText(keys) }

        /** Opens the code's door. It takes a moment on purpose, so not on the main thread. */
        func open(_ code: String) async {
            let link = await Task.detached { ConnectCrypto.link(ofCode: code, .login) }.value
            room = link.room
            linkKey = link.key
            lock = ConnectLock.link(room: link.room, key: link.key)
        }

        func seal(_ message: ConnectMessage) -> String? {
            count += 1
            var signed = message
            signed.s = session
            signed.n = count
            return try? lock?.seal(signed)
        }

        func say(_ message: ConnectMessage, to connection: String? = nil) {
            if let sealed = seal(message) { line?.send(sealed, to: connection) }
        }

        /** Closes the line, in a moment when something was just said. */
        func hangUp(in seconds: Double) {
            guard let old = line else { return }
            line = nil
            _ = after(seconds) { old.close() }
        }
    }

    // ------------------------------------------------------ the new device --

    private final class Showing: End {
        /** The first device that knocked. Anybody else is too late: a code is for one. */
        var giver: (pub: String, welcome: String, secret: Data)?
        /** Whether its login worked. It asks again until it hears, and the login is tried once. */
        var used: Task<Bool, Never>?
        var timer: Task<Void, Never>?
    }

    /** Shows a code. `use` tries the login that comes for it and says whether it worked. */
    func show(use: @escaping (PassedLogin) async -> Bool) {
        hide()
        let code = ConnectCrypto.newCode(.login)
        self.code = code
        let mine = Showing()
        shown = mine
        Task {
            await mine.open(code)
            guard shown === mine else { return }
            mine.line = MessengerLine(room: mine.room, events: .init(
                open: { _ in },
                message: { [weak self] from, sealed in
                    guard let self, self.shown === mine, let message = mine.lock?.read(sealed) else { return }
                    if message.k == "knock" { self.knocked(message, from, mine) }
                    if message.k == "login", message.to == mine.pub { self.given(message, from, mine, use) }
                }
            ))
            mine.timer = after(Self.codeSeconds) { [weak self] in self?.end(.old) }
        }
    }

    private func knocked(_ message: ConnectMessage, _ from: String, _ mine: Showing) {
        guard message.id != center.deviceId, let pub = message.pub else { return }
        if mine.giver == nil {
            var answer = center.introduction("welcome", pub: mine.pub)
            answer.to = pub
            guard let secret = try? ConnectCrypto.loginSecret(mine.keys, theirs: pub, giver: pub, taker: mine.pub, door: mine.linkKey),
                  let welcome = mine.seal(answer)
            else { return }
            mine.giver = (pub, welcome, secret)
            self.from = String((message.name ?? "").prefix(DeviceCenter.nameLength))
            // From here on it is up to the person there, however long that takes.
            mine.timer?.cancel()
        }
        if let giver = mine.giver, giver.pub == pub { mine.line?.send(giver.welcome, to: from) }
    }

    private func given(_ message: ConnectMessage, _ from: String, _ mine: Showing, _ use: @escaping (PassedLogin) async -> Bool) {
        guard let giver = mine.giver else { return }
        guard let box = message.box else {
            end(.refused)
            return
        }
        guard let login = ConnectCrypto.open(login: box, secret: giver.secret, room: mine.room).flatMap(PassedLogin.read) else { return }
        let used = mine.used ?? Task { await use(login) }
        mine.used = used
        Task {
            var answer = ConnectMessage("used")
            answer.to = giver.pub
            answer.ok = await used.value
            // Signed in, the page with the code is gone, but the line waits a little.
            mine.say(answer, to: from)
        }
    }

    private func end(_ how: Over) {
        hide()
        over = how
    }

    func hide() {
        let old = shown
        shown = nil
        old?.timer?.cancel()
        if let line = old?.line {
            // The answer may still be on its way.
            _ = after(5) { line.close() }
        }
        code = nil
        from = nil
        over = nil
    }

    // -------------------------------------------- the one that is signed in --

    private final class Search: End {
        /** The kind of message waited for, and the one that came. */
        var wanted: String?
        var answer: ConnectMessage?
        var welcome: ConnectMessage?
    }

    /** Looks for the device that shows `code`. False when none answers. */
    func look(for code: String) async -> Bool {
        leave()
        let mine = Search()
        search = mine
        looking = true
        await mine.open(code)
        guard search === mine else { return true }
        mine.line = MessengerLine(room: mine.room, events: .init(
            open: { _ in },
            message: { _, sealed in
                guard let message = mine.lock?.read(sealed), message.to == mine.pub else { return }
                if message.k == mine.wanted { mine.answer = message }
            }
        ))
        let answer = await wait(for: "welcome", saying: center.introduction("knock", pub: mine.pub), mine, Self.nobodySeconds)
        guard search === mine else {
            // Closed here in the meantime: the device over there shouldn't go on waiting.
            if let answer { refuse(answer, mine) } else { mine.hangUp(in: 0) }
            return true
        }
        looking = false
        guard let answer else {
            leave()
            return false
        }
        mine.welcome = answer
        found = NewDevice(name: String((answer.name ?? "").prefix(DeviceCenter.nameLength)), os: answer.os ?? "")
        return true
    }

    /** Hands the login over, after the person said yes. */
    func give(_ login: PassedLogin) async -> Given {
        guard let mine = search, let welcome = mine.welcome, let theirs = welcome.pub, !giving else { return .silent }
        giving = true
        defer {
            giving = false
            if search === mine { search = nil }
            found = nil
            mine.hangUp(in: 1)
        }
        var message = ConnectMessage("login")
        message.to = theirs
        guard let secret = try? ConnectCrypto.loginSecret(mine.keys, theirs: theirs, giver: mine.pub, taker: theirs, door: mine.linkKey),
              let data = try? JSONEncoder().encode(login),
              let box = try? ConnectCrypto.seal(login: data, secret: secret, room: mine.room)
        else { return .silent }
        message.box = box
        let answer = await wait(for: "used", saying: message, mine, Self.usedSeconds)
        return answer.map { $0.ok == true ? .signedIn : .refused } ?? .silent
    }

    /** Stops looking. A device that was found is told no, unless the login is on its way to it. */
    func leave() {
        guard let mine = search, !giving else { return }
        search = nil
        looking = false
        found = nil
        if let welcome = mine.welcome { refuse(welcome, mine) } else if mine.wanted == nil { mine.hangUp(in: 0) }
    }

    private func refuse(_ welcome: ConnectMessage, _ mine: Search) {
        var no = ConnectMessage("login")
        no.to = welcome.pub
        mine.say(no)
        mine.hangUp(in: 1)
    }

    /** Says `message` until `wanted` is the answer, or `patience` has run out. */
    private func wait(for wanted: String, saying message: ConnectMessage, _ mine: Search, _ patience: Double) async -> ConnectMessage? {
        mine.wanted = wanted
        mine.answer = nil
        defer { mine.wanted = nil }
        // At once when connected, then every three seconds.
        var next = Date()
        let end = Date().addingTimeInterval(patience)
        while mine.answer == nil, Date() < end, !Task.isCancelled {
            if mine.line?.isOpen == true, Date() >= next {
                mine.say(message)
                next = Date().addingTimeInterval(Self.repeatSeconds)
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return mine.answer
    }
}
