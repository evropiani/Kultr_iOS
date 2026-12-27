import XCTest
@testable import KultrCore

/** The same cases as tests/server.test.ts in the Kultr repository. */
final class ServerAddressTests: XCTestCase {
    func testWhatATypedAddressMayMean() {
        let cases: [(String, [String])] = [
            ("music.example.com", ["https://music.example.com", "http://music.example.com", "http://music.example.com:4533"]),
            ("  192.168.1.10:4533/ ", ["https://192.168.1.10:4533", "http://192.168.1.10:4533"]),
            ("nas/music", ["https://nas/music", "http://nas/music", "http://nas:4533/music"]),
            ("HTTP://nas:4533", ["http://nas:4533"]),
            ("https://music.example.com/app/#/login", ["https://music.example.com"]),
            ("[fd00::1]:4533", ["https://[fd00::1]:4533", "http://[fd00::1]:4533"]),
        ]
        for (typed, wanted) in cases { XCTAssertEqual(ServerAddress.candidates(typed), wanted, typed) }
        for typed in ["", "   ", "my music", "ftp://nas", "me@example.com", "nas:port", "https://"] {
            XCTAssertEqual(ServerAddress.candidates(typed), [], typed)
        }
    }

    func testWhatAServerIsCalled() {
        XCTAssertEqual(ServerAddress.spoken("https://music.example.com/"), "music.example.com")
        XCTAssertEqual(ServerAddress.spoken("http://nas:4533"), "nas:4533")
        let refusal = #"{"subsonic-response":{"status":"failed","version":"1.16.1","type":"navidrome","serverVersion":"0.58.0 (9dbe0c18)","openSubsonic":true,"error":{"code":10,"message":"missing parameter: 'u'"}}}"#
        XCTAssertEqual(FoundServer.read(Data(refusal.utf8), at: "https://nas")?.about, "Navidrome, version 0.58.0")
        XCTAssertEqual(FoundServer.read(Data(refusal.utf8), at: "http://nas")?.about, "Navidrome, version 0.58.0 · not encrypted")
        XCTAssertEqual(FoundServer.read(Data(#"{"subsonic-response":{"status":"failed","version":"1.15.0"}}"#.utf8), at: "https://nas")?.about, "Server")
        XCTAssertNil(FoundServer.read(Data("<html>".utf8), at: "https://nas"))
        XCTAssertNil(FoundServer.read(Data("{}".utf8), at: "https://nas"))
    }
}
