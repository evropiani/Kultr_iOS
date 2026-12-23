import XCTest

/** The switch in Settings: off, Kultr opens where it was left; on again, on the player. */
final class SwitchTests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private lazy var out = URL(fileURLWithPath: env["SHOTS"] ?? "/tmp/probe")
    private lazy var app = XCUIApplication(bundleIdentifier: env["TARGET"]!)
    private var said = ""

    private func say(_ text: String) {
        said += "RETURN switch: \(text)\n"
        try? said.write(to: out.appendingPathComponent("switch-result.txt"), atomically: true, encoding: .utf8)
    }
    private func shot(_ step: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: out.appendingPathComponent("return-\(step).png"))
    }
    private func playerOpen() -> Bool {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Cover of'")).firstMatch.waitForExistence(timeout: 6)
    }
    private func awayAndBack() {
        XCUIDevice.shared.press(.home)
        sleep(3)
        app.activate()
        sleep(2)
    }

    func testSwitch() throws {
        app.activate()
        sleep(2)
        if playerOpen() {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.09))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
            sleep(2)
        }
        app.buttons["Settings"].firstMatch.tap()
        sleep(2)
        app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Appearance'")).firstMatch.tap()
        sleep(2)
        let toggle = app.switches.matching(NSPredicate(format: "label BEGINSWITH 'Open on the player'")).firstMatch
        // Along the left edge, so no slider or colour is dragged on the way down.
        var drags = 0
        while drags < 25, !(toggle.exists && toggle.frame.midY < app.frame.height * 0.72) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.72))
                .press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.32)))
            drags += 1
        }
        sleep(1)
        shot("7-switch")
        say("reached after \(drags) drags: \(toggle.exists) (wanted true)")
        if !toggle.exists { say(app.debugDescription.replacingOccurrences(of: "\n", with: "\nTREE ")) }
        say("at first: \(toggle.value ?? "?") (wanted 1)")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        sleep(1)
        shot("7-switch-off")
        say("after a tap: \(toggle.value ?? "?") (wanted 0)")
        awayAndBack()
        let off = playerOpen()
        shot("8-off")
        say("player open after coming back, off: \(off) (wanted false)")
        XCTAssertFalse(off)
        say("still playing: \(app.buttons["Pause"].firstMatch.exists) (wanted true)")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        sleep(1)
        say("after another tap: \(toggle.value ?? "?") (wanted 1)")
        awayAndBack()
        let on = playerOpen()
        shot("9-on")
        say("player open after coming back, on again: \(on) (wanted true)")
        XCTAssertTrue(on)
    }
}
