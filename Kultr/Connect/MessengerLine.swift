import Foundation

/**
 * A connection to one room at Kultr's messenger (relay/ in the Kultr
 * repository), kept up while it is wanted: it comes back by itself after a
 * dropout, slower each time while the messenger can't be reached.
 */
@MainActor
final class MessengerLine {
    struct Events {
        /** Connected, also after a dropout. `others` are the connections already in the room. */
        var open: (_ others: [String]) -> Void
        var message: (_ from: String, _ message: String) -> Void
        var joined: (String) -> Void = { _ in }
        var left: (String) -> Void = { _ in }
        /** Dropped, or couldn't connect; it keeps trying. */
        var down: () -> Void = {}
    }

    private struct News: Decodable {
        var you: String?
        var peers: [String]?
        var joined: String?
        var left: String?
        var from: String?
        var m: String?
    }

    private struct Parcel: Encodable {
        var to: String?
        var m: String
    }

    /** Another one can be set for testing a build of the messenger. */
    static let address = Bundle.main.object(forInfoDictionaryKey: "KultrMessenger") as? String
        ?? "wss://kultr-messenger.evropiani.workers.dev"

    private static let pingSeconds = 45.0
    private static let pongSeconds = 10.0
    private static let openSeconds = 15.0
    private static let firstWait = 1.0
    private static let longestWait = 300.0

    /** Nothing of the server's: no cookies, no cache, no login. */
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["User-Agent": "Kultr"]
        return URLSession(configuration: config)
    }()

    let room: String
    private let events: Events
    private var socket: URLSessionWebSocketTask?
    private(set) var isOpen = false
    private var wanted = true
    private var wait = firstWait
    private var retry: Task<Void, Never>?
    private var ping: Task<Void, Never>?
    private var pong: Task<Void, Never>?

    init(room: String, events: Events) {
        self.room = room
        self.events = events
        connect()
    }

    /** Passes `message` on to everyone else in the room, or to one connection. False when not connected. */
    @discardableResult
    func send(_ message: String, to: String? = nil) -> Bool {
        guard isOpen, let socket, let data = try? JSONEncoder().encode(Parcel(to: to, m: message)) else { return false }
        socket.send(.string(String(decoding: data, as: UTF8.self))) { _ in }
        return true
    }

    func close() {
        wanted = false
        forget()
    }

    /** Hangs up until [resume]: iOS is about to stop Kultr, and the others should see it leave. */
    func pause() {
        wanted = false
        forget()
    }

    /** Tries again at once instead of waiting its turn; checks a line that only looks alive. */
    func resume() {
        wanted = true
        if isOpen {
            check()
        } else if socket == nil {
            wait = Self.firstWait
            connect()
        }
    }

    private func connect() {
        retry?.cancel()
        guard let url = URL(string: "\(Self.address)/v1/room/\(room)") else { return }
        let task = Self.session.webSocketTask(with: url)
        task.maximumMessageSize = 4 * 1024 * 1024
        socket = task
        task.resume()
        Task { [weak self] in
            while true {
                do {
                    let message = try await task.receive()
                    guard let self, self.socket === task else { return }
                    if case .string(let text) = message { self.read(text) }
                } catch {
                    guard let self, self.socket === task else { return }
                    self.dropped()
                    return
                }
            }
        }
        // The first thing the messenger says is who is there; if that doesn't come, this is no line.
        pong = after(Self.openSeconds) { [weak self] in self?.dropped() }
    }

    private func read(_ text: String) {
        if text == "pong" {
            pong?.cancel()
            return
        }
        guard let news = try? JSONDecoder().decode(News.self, from: Data(text.utf8)) else { return }
        if news.you != nil {
            pong?.cancel()
            wait = Self.firstWait
            isOpen = true
            ping?.cancel()
            ping = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64(Self.pingSeconds * 1_000_000_000))
                    if Task.isCancelled { return }
                    self?.check()
                }
            }
            events.open(news.peers ?? [])
        } else if let from = news.from, let message = news.m {
            events.message(from, message)
        } else if let joined = news.joined {
            events.joined(joined)
        } else if let left = news.left {
            events.left(left)
        }
    }

    private func check() {
        guard isOpen, let socket else { return }
        socket.send(.string("ping")) { _ in }
        pong?.cancel()
        pong = after(Self.pongSeconds) { [weak self] in self?.dropped() }
    }

    private func dropped() {
        forget()
        guard wanted else { return }
        events.down()
        guard wanted, socket == nil else { return }
        // Not all at the same moment after the messenger was away.
        let pause = wait * Double.random(in: 0.75...1.25)
        wait = min(Self.longestWait, wait * 2)
        retry = after(pause) { [weak self] in self?.connect() }
    }

    private func forget() {
        retry?.cancel()
        ping?.cancel()
        pong?.cancel()
        isOpen = false
        let old = socket
        socket = nil
        old?.cancel(with: .normalClosure, reason: nil)
    }
}

/** Does `work` after a while, unless cancelled before. */
@MainActor
func after(_ seconds: Double, _ work: @escaping @MainActor () -> Void) -> Task<Void, Never> {
    Task { @MainActor in
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        guard !Task.isCancelled else { return }
        work()
    }
}
