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
        app.activate()
        sleep(1)
        shot("2-back")
        let back = playerOpen()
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
        if app.buttons["Not now"].exists { app.buttons["Not now"].tap() }
        sleep(2)

        // The switch.
        app.buttons["Settings"].firstMatch.tap()
        sleep(1)
        app.staticTexts["Appearance"].firstMatch.tap()
        sleep(1)
        let toggle = app.switches.matching(NSPredicate(format: "label BEGINSWITH 'Open on the player'")).firstMatch
        for _ in 0..<8 where !(toggle.exists && toggle.isHittable) { app.swipeUp() }
        app.swipeUp(velocity: .slow)
        shot("5-switch")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        sleep(1)
        say("switch: \(toggle.value ?? "?") (wanted 0)")
        away()
        app.activate()
        sleep(1)
        shot("6-off")
        let off = playerOpen()
        say("player open after coming back with the switch off: \(off) (wanted false)")
        XCTAssertFalse(off)
    }
}
