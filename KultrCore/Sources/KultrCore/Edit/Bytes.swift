import Foundation

/** Reading and writing numbers in byte arrays, for the file editors. Out-of-range reads give 0. */
enum Bytes {
    static func be(_ b: [UInt8], _ i: Int, _ count: Int) -> Int {
        guard i >= 0, count > 0, i + count <= b.count else { return 0 }
        var value = 0
        for k in 0..<count { value = (value << 8) | Int(b[i + k]) }
        return value
    }

    static func le(_ b: [UInt8], _ i: Int, _ count: Int) -> Int {
        guard i >= 0, count > 0, i + count <= b.count else { return 0 }
        var value = 0
        for k in (0..<count).reversed() { value = (value << 8) | Int(b[i + k]) }
        return value
    }

    static func be(_ value: Int, _ count: Int) -> [UInt8] {
        (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * (count - 1 - $0))) }
    }

    static func le(_ value: Int, _ count: Int) -> [UInt8] {
        (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
    }

    /** ID3's 28-bit numbers: seven bits in each of four bytes. */
    static func syncsafe(_ b: [UInt8], _ i: Int) -> Int {
        guard i >= 0, i + 4 <= b.count else { return 0 }
        return (Int(b[i] & 0x7F) << 21) | (Int(b[i + 1] & 0x7F) << 14) | (Int(b[i + 2] & 0x7F) << 7) | Int(b[i + 3] & 0x7F)
    }

    static func syncsafe(_ value: Int) -> [UInt8] {
        [UInt8((value >> 21) & 0x7F), UInt8((value >> 14) & 0x7F), UInt8((value >> 7) & 0x7F), UInt8(value & 0x7F)]
    }

    /** A four-character code, read as Latin-1 so MP4's "©nam" survives. */
    static func fourCC(_ b: [UInt8], _ i: Int) -> String {
        guard i >= 0, i + 4 <= b.count else { return "" }
        return String(bytes: b[i..<i + 4], encoding: .isoLatin1) ?? ""
    }

    static func fourCC(_ code: String) -> [UInt8] {
        let bytes = Array(code.data(using: .isoLatin1) ?? Data())
        return Array((bytes + [0x20, 0x20, 0x20, 0x20]).prefix(4))
    }

    static func matches(_ b: [UInt8], _ i: Int, _ text: String) -> Bool {
        let expected = Array(text.utf8)
        guard i >= 0, i + expected.count <= b.count else { return false }
        return Array(b[i..<i + expected.count]) == expected
    }

    /** Text as Latin-1 when it fits, for the old formats that only take that. */
    static func latin1(_ text: String) -> [UInt8]? {
        text.data(using: .isoLatin1, allowLossyConversion: false).map { Array($0) }
    }

    static func latin1Lossy(_ text: String) -> [UInt8] {
        Array(text.data(using: .isoLatin1, allowLossyConversion: true) ?? Data())
    }
}

/** What went wrong while changing a file, in words for the person editing it. */
struct EditError: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }

    static let unsupported = EditError("Kultr can't edit this kind of file. MP3, FLAC, M4A, WAV and AIFF files work.")
    static let damaged = EditError("The file doesn't look like what its name says, so Kultr left it alone.")
}
