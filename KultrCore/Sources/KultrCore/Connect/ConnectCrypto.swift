import CommonCrypto
import CryptoKit
import Foundation

/** What a code is for: linking a device of one's own, sharing music with somebody else's for a while, or signing a new device in. */
enum CodeKind: CaseIterable {
    case link, visit, login

    var letters: Int {
        switch self {
        case .link: return 12
        case .visit: return 8
        case .login: return 10
        }
    }

    fileprivate var salt: String {
        switch self {
        case .link: return "kultr/code/1"
        case .visit: return "kultr/visit-code/1"
        case .login: return "kultr/login-code/1"
        }
    }
}

/** A code that was typed in or scanned. Its length says what it is for. */
struct TypedCode: Equatable {
    let kind: CodeKind
    let code: String
}

/**
 * The locks behind Konnekt. Everything the devices tell each other is
 * encrypted here before the messenger gets it, with keys it never sees. The
 * same in Kultr on the web and for Android: docs/KONNEKT.md in the
 * Kultr repository has the details, ConnectTests the values all of them have
 * to arrive at.
 */
enum ConnectCrypto {
    static func randomBytes(_ count: Int) -> Data {
        // CryptoKit's keys come from the system's secure random source.
        var bytes = Data()
        while bytes.count < count {
            bytes.append(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
        }
        return Data(bytes.prefix(count))
    }

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func bytes(base64url text: String) -> Data? {
        var padded = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while padded.count % 4 != 0 { padded += "=" }
        return Data(base64Encoded: padded)
    }

    static func hkdf(_ secret: Data, info: String, salt: Data = Data()) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: salt, info: Data(info.utf8), outputByteCount: 32)
    }

    /** The room a group meets in, worked out from its secret. */
    static func room(of secret: Data) -> String {
        base64url(hkdf(secret, info: "kultr/room/1").withUnsafeBytes { Data($0) })
    }

    /** A new name for one connection: what was said to an old one is void. */
    static func newSession() -> String { base64url(randomBytes(9)) }

    fileprivate static func encrypt(_ value: Data, key: SymmetricKey, context: String, nonce: Data?) throws -> Data {
        let iv = try nonce.map { try AES.GCM.Nonce(data: $0) } ?? AES.GCM.Nonce()
        let sealed = try AES.GCM.seal(value, using: key, nonce: iv, authenticating: Data(context.utf8))
        return Data(iv) + sealed.ciphertext + sealed.tag
    }

    fileprivate static func decrypt(_ value: Data, key: SymmetricKey, context: String) throws -> Data {
        try AES.GCM.open(try AES.GCM.SealedBox(combined: value), using: key, authenticating: Data(context.utf8))
    }

    // ------------------------------------------------- letting one in --

    /**
     * The secret of a visit: what two devices share once one has typed the
     * code the other shows. Both put in a key of their own (`guest` knocked,
     * `host` shows the code), so knowing the code later on doesn't open what
     * they say. Throws when `theirs` is no key.
     */
    static func visitSecret(_ mine: P256.KeyAgreement.PrivateKey, theirs: String, guest: String, host: String, door: Data) throws -> Data {
        try codeSecret(mine, theirs: theirs, typed: guest, shown: host, door: door, info: "kultr/visit/1")
    }

    /**
     * What a signed-in device and a new one share once the new one's code was
     * typed in: made like a visit's secret, but only ever used for one box
     * with a login in it.
     */
    static func loginSecret(_ mine: P256.KeyAgreement.PrivateKey, theirs: String, giver: String, taker: String, door: Data) throws -> Data {
        try codeSecret(mine, theirs: theirs, typed: giver, shown: taker, door: door, info: "kultr/login/1")
    }

    private static func codeSecret(_ mine: P256.KeyAgreement.PrivateKey, theirs: String, typed: String, shown: String, door: Data, info: String) throws -> Data {
        guard let raw = bytes(base64url: theirs), let typed = bytes(base64url: typed), let shown = bytes(base64url: shown) else { throw ConnectError.notAKey }
        let secret = try mine.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(x963Representation: raw))
        let key = secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: typed + shown + door, sharedInfo: Data(info.utf8), outputByteCount: 32)
        return key.withUnsafeBytes { Data($0) }
    }

    static func seal(login: Data, secret: Data, room: String, nonce: Data? = nil) throws -> String {
        base64url(try encrypt(login, key: SymmetricKey(data: secret), context: "login:\(room)", nonce: nonce))
    }

    /** What was sealed, or nil when it was not made with this secret. */
    static func open(login box: String, secret: Data, room: String) -> Data? {
        bytes(base64url: box).flatMap { try? decrypt($0, key: SymmetricKey(data: secret), context: "login:\(room)") }
    }

    /** The key two devices share: `asker` and `giver` are their public halves, in that order on both sides. */
    private static func sharedKey(_ mine: P256.KeyAgreement.PrivateKey, _ theirs: Data, asker: Data, giver: Data) throws -> SymmetricKey {
        let secret = try mine.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(x963Representation: theirs))
        return secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: asker + giver, sharedInfo: Data("kultr/allow/1".utf8), outputByteCount: 32)
    }

    /** Something only the device `id` with the public key `asker` can open. */
    static func box(for id: String, asker: String, _ value: Data) throws -> (pub: String, box: String) {
        guard let theirs = bytes(base64url: asker) else { throw ConnectError.notAKey }
        let mine = P256.KeyAgreement.PrivateKey()
        let pub = mine.publicKey.x963Representation
        let key = try sharedKey(mine, theirs, asker: theirs, giver: pub)
        return (base64url(pub), base64url(try encrypt(value, key: key, context: "allow:\(id)", nonce: nil)))
    }

    static func open(box: String, giver: String, for id: String, with mine: P256.KeyAgreement.PrivateKey) throws -> Data {
        guard let theirs = bytes(base64url: giver), let sealed = bytes(base64url: box) else { throw ConnectError.notAKey }
        let key = try sharedKey(mine, theirs, asker: mine.publicKey.x963Representation, giver: theirs)
        return try decrypt(sealed, key: key, context: "allow:\(id)")
    }

    /** The public half as it travels. */
    static func publicText(_ key: P256.KeyAgreement.PrivateKey) -> String {
        base64url(key.publicKey.x963Representation)
    }

    private static let check = "kultr/check/2"

    /**
     * What a device says before anything else when it asks to be let in: it
     * ties the device to its key and to `r` (16 random bytes) without showing
     * them.
     */
    static func commitment(_ pub: String, _ r: Data) -> String {
        base64url(Data(SHA256.hash(data: (bytes(base64url: pub) ?? Data()) + r)))
    }

    /**
     * The group's answer to it. Only a device that has the group's `secret`
     * can work it out, and only for this while (`step`), so nobody can collect
     * answers beforehand. The same on every device of the group.
     */
    static func checkAnswer(_ secret: Data, _ q: String, step: Int) -> Data {
        let time = withUnsafeBytes(of: Int64(step).bigEndian) { Data($0) }
        return hkdf(secret, info: check, salt: (bytes(base64url: q) ?? Data()) + time).withUnsafeBytes { Data($0) }
    }

    /**
     * Six digits both screens show, so you can see it is the same device. When
     * the asking device had to settle on its key it couldn't know the answer,
     * and the answer was given before the key was shown: nobody in between
     * gets to try keys until the number fits.
     */
    static func checkNumber(_ q: String, _ r: Data, _ answer: Data) -> String {
        let digest = SHA256.hash(data: Data(check.utf8) + (bytes(base64url: q) ?? Data()) + r + answer)
        let number = digest.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } % 1_000_000
        return String(format: "%06d", Int(number))
    }

    /** 123 456 */
    static func showNumber(_ number: String) -> String { "\(number.prefix(3)) \(number.dropFirst(3))" }

    // ----------------------------------------------------------- codes --

    /** Letters and digits that can't be mistaken for one another. */
    static let codeAlphabet = Array("23456789ABCDEFGHJKLMNPQRSTUVWXYZ")

    static func newCode(_ kind: CodeKind = .link) -> String {
        // 32 letters: five bits of each byte, every letter equally likely.
        String(randomBytes(kind.letters).map { codeAlphabet[Int($0 & 31)] })
    }

    /** K7QM-2XPD-9FTA, and K7QM2-XPD9F for one that signs in. */
    static func showCode(_ code: String) -> String {
        let letters = Array(code)
        let part = letters.count == CodeKind.login.letters ? 5 : 4
        return stride(from: 0, to: letters.count, by: part)
            .map { String(letters[$0..<min($0 + part, letters.count)]) }
            .joined(separator: "-")
    }

    /** A QR code or a link holds an address with the code at its end. */
    private static let addresses = ["#konnekt=", "kultr://konnekt/", "kultr://login/"]

    /** What was typed or scanned, as a code, or nil when it isn't one yet. */
    static func readCode(_ typed: String) -> TypedCode? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        for address in addresses {
            guard let found = text.range(of: address, options: .caseInsensitive) else { continue }
            text = String(text[found.upperBound...].prefix { !"&/?#".contains($0) })
            break
        }
        let code = text.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        guard code.allSatisfy({ codeAlphabet.contains($0) }), let kind = CodeKind.allCases.first(where: { $0.letters == code.count }) else { return nil }
        return TypedCode(kind: kind, code: code)
    }

    /** What a visit's QR code says: a phone's camera opens Kultr in the browser with it, Kultr's own scanner reads the code. */
    static func address(ofCode code: String) -> String { "https://evropiani.com/KultrWeb/#konnekt=\(code)" }

    /** What the QR code of a device that wants to be signed in says: the camera opens Kultr with it. */
    static func address(ofLoginCode code: String) -> String { "kultr://login/\(code)" }

    /** The room a code opens and its key. Slow on purpose, so codes can't be tried out in bulk. */
    static func link(ofCode code: String, _ kind: CodeKind = .link) -> (room: String, key: Data) {
        var out = [UInt8](repeating: 0, count: 64)
        let password = Array(code.utf8).map { Int8(bitPattern: $0) }
        let salt = Array(kind.salt.utf8)
        CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2), password, password.count, salt, salt.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 300_000, &out, 64
        )
        return (base64url(Data(out[0..<32])), Data(out[32..<64]))
    }
}

enum ConnectError: Error {
    case notAKey
}

/**
 * One of a room's two locks: `group` is the group's own talk, and `link` is
 * how a device that isn't in the group yet asks to be let in.
 */
struct ConnectLock {
    enum Kind: String { case group = "g", link = "l" }

    let kind: Kind
    let room: String
    private let key: SymmetricKey

    static func group(secret: Data) -> ConnectLock {
        ConnectLock(kind: .group, room: ConnectCrypto.room(of: secret), key: ConnectCrypto.hkdf(secret, info: "kultr/messages/1"))
    }

    static func link(room: String, key: Data) -> ConnectLock {
        ConnectLock(kind: .link, room: room, key: ConnectCrypto.hkdf(key, info: "kultr/link/1"))
    }

    /** Whether `message` was locked with this kind of lock. */
    func fits(_ message: String) -> Bool { message.hasPrefix(kind.rawValue) }

    func seal(_ plain: Data, nonce: Data? = nil) throws -> String {
        kind.rawValue + ConnectCrypto.base64url(try ConnectCrypto.encrypt(plain, key: key, context: "\(kind.rawValue):\(room)", nonce: nonce))
    }

    /** What was sealed, or nil when it was not made with this key. */
    func open(_ message: String) -> Data? {
        guard fits(message), let sealed = ConnectCrypto.bytes(base64url: String(message.dropFirst())) else { return nil }
        return try? ConnectCrypto.decrypt(sealed, key: key, context: "\(kind.rawValue):\(room)")
    }

    func seal(_ message: ConnectMessage) throws -> String { try seal(JSONEncoder().encode(message)) }

    /** A message from another device, or nil when it isn't one this Kultr understands. */
    func read(_ sealed: String) -> ConnectMessage? {
        guard let data = open(sealed), let message = try? JSONDecoder().decode(ConnectMessage.self, from: data), message.isComplete else { return nil }
        return message
    }
}
