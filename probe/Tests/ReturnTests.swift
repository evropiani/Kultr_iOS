import XCTest

/** Coming back to Kultr while music plays, the switch for it, and a style link. */
final class ReturnTests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private lazy var out = URL(fileURLWithPath: env["SHOTS"] ?? "/tmp/probe")
    private lazy var app = XCUIApplication(bundleIdentifier: env["TARGET"]!)
    private var said = ""

    private func say(_ text: String) {
        said += "RETURN \(text)\n"
        try? said.write(to: out.appendingPathComponent("return-result.txt"), atomically: true, encoding: .utf8)
    }
    private func shot(_ step: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: out.appendingPathComponent("return-\(step).png"))
    }
    private func playerOpen() -> Bool {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Cover of'")).firstMatch.waitForExistence(timeout: 6)
    }
    private func away() {
        XCUIDevice.shared.press(.home)
        sleep(3)
    }
    private func pullDown() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.09))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        sleep(2)
    }

    func testReturn() throws {
        app.activate()
        sleep(2)
        shot("1-before")
        say("player open before leaving: \(playerOpen()) (wanted false)")
        away()
        let from = Date()
        app.activate()
        // Moment by moment, to see when the player is really there.
        for i in 0..<5 {
            say(String(format: "coming back, picture %d after %.1f s", i, Date().timeIntervalSince(from)))
            shot("2-back-\(i)")
        }
        let back = playerOpen()
        say(String(format: "found after %.1f s", Date().timeIntervalSince(from)))
        shot("2-back-found")
        say("player open after coming back: \(back) (wanted true)")
        XCTAssertTrue(back)
        pullDown()
        shot("3-pulled")
        let pulled = playerOpen()
        say("player open after pulling it down: \(pulled) (wanted false)")
        XCTAssertFalse(pulled)

        // A style link while music plays: its page, not the player.
        away()
        XCUIDevice.shared.system.open(URL(string: "kultr://style/eyJuYW1lIjogIlRlc3Qgc3R5bGUiLCAidGhlbWUiOiAiZGFyayJ9")!)
        let ask = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Open"]
        if ask.waitForExistence(timeout: 4) { ask.tap() }
        let style = app.buttons["Use this style"].waitForExistence(timeout: 10)
        shot("4-style")
        say("style page after its link: \(style) (wanted true)")
        XCTAssertTrue(style)
        app.buttons["Not now"].tap()
        sleep(2)
        let after = playerOpen()
        shot("4-style-closed")
        say("player open after closing the style page: \(after) (wanted false)")
        XCTAssertFalse(after)

        // The same link with the player already open before leaving.
        away()
        app.activate()
        say("player open before the second link: \(playerOpen()) (wanted true)")
        away()
        XCUIDevice.shared.system.open(URL(string: "kultr://style/eyJuYW1lIjogIlRlc3Qgc3R5bGUiLCAidGhlbWUiOiAiZGFyayJ9")!)
        if ask.waitForExistence(timeout: 4) { ask.tap() }
        let again = app.buttons["Use this style"].waitForExistence(timeout: 10)
        shot("4-style-again")
        say("style page over an open player: \(again) (wanted true)")
        XCTAssertTrue(again)
        app.buttons["Not now"].tap()
        sleep(2)
        let afterAgain = playerOpen()
        say("player open after closing it: \(afterAgain) (wanted false)")
        XCTAssertFalse(afterAgain)
    }
}
