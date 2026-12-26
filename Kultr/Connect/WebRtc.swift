import Foundation
import WebRTC

/**
 * WebRTC for music that goes straight from one device to the other: data
 * channels only, no camera and no microphone.
 *
 * Its callbacks come on a thread that WebRTC needs for everything else too,
 * so what follows from them is done on a queue of its own.
 */
final class WebRtc: DirectConnections, @unchecked Sendable {
    static let shared = WebRtc()

    /** Tells a device its address on the internet; nothing else goes there. */
    private static let stun = "stun:stun.cloudflare.com:3478"
    fileprivate static let gatherSeconds = 2.5

    private let lock = NSLock()
    private var made: RTCPeerConnectionFactory?

    /** Loaded with the first connection: most people never need it. */
    private var factory: RTCPeerConnectionFactory {
        lock.lock()
        defer { lock.unlock() }
        if let made { return made }
        // Kultr's own player looks after the sound.
        RTCAudioSession.sharedInstance().useManualAudio = true
        let factory = RTCPeerConnectionFactory()
        made = factory
        return factory
    }

    func offer(_ events: DirectEvents) -> DirectConnection? { connect(events, offer: nil) }
    func answer(_ offer: String, _ events: DirectEvents) -> DirectConnection? { connect(events, offer: offer) }

    private func connect(_ events: DirectEvents, offer: String?) -> DirectConnection? {
        let config = RTCConfiguration()
        config.iceServers = [RTCIceServer(urlStrings: [Self.stun])]
        config.sdpSemantics = .unifiedPlan
        let connection = RtcConnection(events)
        guard let peer = factory.peerConnection(with: config, constraints: RtcConnection.nothing, delegate: connection) else { return nil }
        connection.begin(peer, offer: offer)
        return connection
    }
}

private final class RtcConnection: NSObject, DirectConnection, RTCPeerConnectionDelegate, RTCDataChannelDelegate, @unchecked Sendable {
    static var nothing: RTCMediaConstraints { RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil) }

    private let events: DirectEvents
    /** Everything below is only touched here, but for `channel` and `opened`, which `lock` guards too. */
    private let queue = DispatchQueue(label: "kultr.webrtc", qos: .userInitiated)
    private let lock = NSLock()
    private var peer: RTCPeerConnection?
    private var channel: RTCDataChannel?
    private var opened = false
    /** Closed from here, or the end was reported already. */
    private var over = false
    /** This end's description is there, or won't be. */
    private var described: Bool?
    private var gathered = false
    private var waiters: [(String?) -> Void] = []

    init(_ events: DirectEvents) { self.events = events }

    func begin(_ peer: RTCPeerConnection, offer: String?) {
        queue.async { [self] in
            self.peer = peer
            if let offer {
                peer.setRemoteDescription(RTCSessionDescription(type: .offer, sdp: offer)) { [weak self] error in
                    self?.then {
                        guard error == nil else { return $0.isDescribed(false) }
                        peer.answer(for: Self.nothing) { [weak self] sdp, _ in self?.describe(as: sdp) }
                    }
                }
            } else {
                guard let made = peer.dataChannel(forLabel: "music", configuration: RTCDataChannelConfiguration()) else { return isDescribed(false) }
                use(made)
                peer.offer(for: Self.nothing) { [weak self] sdp, _ in self?.describe(as: sdp) }
            }
        }
    }

    private func then(_ next: @escaping (RtcConnection) -> Void) {
        queue.async { [weak self] in
            if let self, !self.over { next(self) }
        }
    }

    private func describe(as mine: RTCSessionDescription?) {
        then { me in
            guard let mine, let peer = me.peer else { return me.isDescribed(false) }
            peer.setLocalDescription(mine) { [weak me] error in me?.then { $0.isDescribed(error == nil) } }
        }
    }

    // One message instead of many small ones: all addresses are waited for, but not for a server that doesn't answer.

    private func isDescribed(_ well: Bool) {
        guard described == nil else { return }
        described = well
        if !well || gathered { return tellWaiters() }
        queue.asyncAfter(deadline: .now() + WebRtc.gatherSeconds) { [weak self] in
            self?.gathered = true
            self?.tellWaiters()
        }
    }

    private func tellWaiters() {
        guard over || described == false || (described == true && gathered) else { return }
        let text = over || described != true ? nil : peer?.localDescription?.sdp
        let waiting = waiters
        waiters = []
        for tell in waiting { tell(text) }
    }

    func describe() async -> String? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                waiters.append { continuation.resume(returning: $0) }
                tellWaiters()
            }
        }
    }

    func answered(_ answer: String) {
        then { $0.peer?.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: answer)) { _ in } }
    }

    // ------------------------------------------------------- the channel --

    private func use(_ made: RTCDataChannel) {
        lock.lock()
        channel = made
        lock.unlock()
        made.delegate = self
        // The other end's may be open already.
        look(made)
    }

    private func look(_ made: RTCDataChannel) {
        switch made.readyState {
        case .open:
            lock.lock()
            let news = !opened
            opened = true
            lock.unlock()
            if news { events.open() }
        case .closing, .closed: ended()
        default: break
        }
    }

    private func ended() {
        guard !over else { return }
        finish()
        events.closed()
    }

    private func finish() {
        over = true
        lock.lock()
        let oldChannel = channel
        channel = nil
        opened = false
        lock.unlock()
        let oldPeer = peer
        peer = nil
        tellWaiters()
        oldChannel?.delegate = nil
        oldChannel?.close()
        oldPeer?.close()
    }

    var isOpen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return opened
    }

    private var ready: RTCDataChannel? {
        lock.lock()
        defer { lock.unlock() }
        return opened ? channel : nil
    }

    var waiting: Int { Int(ready?.bufferedAmount ?? 0) }
    func send(_ text: String) { ready?.sendData(RTCDataBuffer(data: Data(text.utf8), isBinary: false)) }
    func send(_ bytes: Data) { ready?.sendData(RTCDataBuffer(data: bytes, isBinary: true)) }

    func close() {
        // Itself, so it is closed also when nobody holds it any more.
        queue.async { [self] in
            if !over { finish() }
        }
    }

    // -------------------------------------------------------- delegates --

    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) { then { $0.look(dataChannel) } }

    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        if buffer.isBinary { events.bytes(buffer.data) } else { events.text(String(decoding: buffer.data, as: UTF8.self)) }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) { then { $0.use(dataChannel) } }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {
        if newState == .complete {
            then {
                $0.gathered = true
                $0.tellWaiters()
            }
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        if newState == .failed || newState == .closed { then { $0.ended() } }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
}
