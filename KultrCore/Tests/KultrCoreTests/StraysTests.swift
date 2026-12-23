import XCTest
@testable import KultrCore

/** The same cases as Kultr web's (tests/library.test.ts) and Android's. */
final class PlaylistIndexTests: XCTestCase {
    private func find(_ shown: String, _ index: Int, _ current: String) -> Int? {
        playlistIndex(shown: shown.map(String.init), index: index, current: current.map(String.init))
    }

    func testTheRightEntry() {
        XCTAssertEqual(find("abcd", 2, "abcd"), 2)
        XCTAssertEqual(find("abcd", 2, "xxabcd"), 4, "after the playlist changed elsewhere")
        XCTAssertEqual(find("abab", 2, "abab"), 2, "the same copy of a song that is in it twice")
        XCTAssertEqual(find("abab", 0, "babab"), 1)
        XCTAssertNil(find("abcd", 2, "abd"), "gone already")
        XCTAssertNil(find("aba", 2, "ab"))
        XCTAssertNil(find("ab", 7, "ab"))
    }
}

final class StraysTests: XCTestCase {
    func testTheNewEntryOfTheSameSong() {
        let downloads = [
            Song(id: "old", title: "Blue  Sky", album: "Days", artist: "Demo"),
            Song(id: "bare", title: "Intro"),
            Song(id: "none", title: "Gone", artist: "Demo"),
        ]
        let library = [
            Song(id: "n1", title: "Blue Sky", album: "Best of", artist: "demo"),
            Song(id: "n2", title: "blue sky!", album: "Days", artist: "Demo"),
            Song(id: "n3", title: "Blue Sky", album: "Days", artist: "Someone else"),
            Song(id: "n4", title: "Intro", artist: "Demo"),
        ]
        // On the same album first; a title without an artist says too little.
        XCTAssertEqual(newerCopies(of: downloads, in: library).mapValues { $0.id }, ["old": "n2"])
        XCTAssertEqual(newerCopies(of: downloads, in: [library[0]]).mapValues { $0.id }, ["old": "n1"])
    }

    func testOnlyTheAlbumTellsWhetherASongIsStillThere() async {
        MockURLProtocol.handler = { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            let id = components.queryItems?.first { $0.name == "id" }?.value ?? ""
            func ok(_ body: String) -> (Int, String) { (200, #"{"subsonic-response":{"status":"ok","version":"1.16.1","# + body + "}}") }
            if components.path.hasSuffix("getAlbum") {
                return ok(#""album":{"id":"al","name":"A","song":[{"id":"here","title":"T","albumId":"al"}]}"#)
            }
            // The server keeps the entry of a file that is gone.
            if id == "here" || id == "gone" { return ok(#""song":{"id":"\#(id)","title":"T","albumId":"al"}"#) }
            return (200, #"{"subsonic-response":{"status":"failed","version":"1.16.1","error":{"code":70,"message":"not found"}}}"#)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let client = SubsonicClient(
            credentials: Credentials(serverUrl: "https://nd.example.com", username: "u", password: "p"),
            session: URLSession(configuration: config)
        )
        let found = await client.findAgain(["gone", "unknown", "here"])
        XCTAssertEqual(found.map { $0.id }, ["here"])
    }
}
