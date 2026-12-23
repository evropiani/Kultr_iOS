import XCTest

final class ProbeTests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private lazy var out = URL(fileURLWithPath: env["SHOTS"] ?? "/tmp/probe")
    private lazy var variant = env["VARIANT"] ?? "x"
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    private var said = ""
    private func say(_ text: String) {
        print("PROBE \(text)")
        said += "PROBE \(text)\n"
        try? said.write(to: out.appendingPathComponent("\(variant)-result.txt"), atomically: true, encoding: .utf8)
    }
    private func shot(_ step: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: out.appendingPathComponent("\(variant)-\(step).png"))
    }
    private func dump(_ step: String) {
        try? springboard.debugDescription.write(to: out.appendingPathComponent("\(variant)-\(step).txt"), atomically: true, encoding: .utf8)
    }
    private func state(_ app: XCUIApplication) -> String {
        switch app.state {
        case .runningForeground: return "FOREGROUND"
        case .runningBackground: return "background"
        case .runningBackgroundSuspended: return "suspended"
        case .notRunning: return "not running"
        default: return "unknown"
        }
    }
    private func title() -> XCUIElement? {
        let titles = (env["TITLES"] ?? "").split(separator: "|").map(String.init)
        for t in titles {
            let q = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", t))
            let n = q.count
            if n > 0 {
                for i in 0..<n { let e = q.element(boundBy: n - 1 - i); if e.exists && e.isHittable && e.frame.height < 120 { return e } }
            }
        }
        return nil
    }

    func testTap() throws {
        let app = XCUIApplication(bundleIdentifier: env["TARGET"]!)
        if let fix = env["FIX"] {
            app.launchEnvironment["PROBE_FIX"] = fix
            app.launch()
            sleep(6)
        }
        XCUIDevice.shared.press(.home)
        sleep(2)
        shot("1-home")
        say("\(variant) after home: \(state(app))")

        // The Lock Screen, twice: iOS 27's simulator shows the player from the second lock on.
        for round in 1...2 {
            XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
            sleep(3)
            XCUIDevice.shared.press(.home)
            sleep(3)
            shot("2-lock\(round)")
            if round == 1 {
                XCUIDevice.shared.press(.home); sleep(2)
            }
        }
        dump("2-lock")
        if let e = title() {
            say("\(variant) lock screen title: type \(e.elementType.rawValue) '\(e.label)' \(e.frame)")
            e.tap()
            sleep(5)
            shot("3-lock-tapped")
            say("\(variant) after tapping the Lock Screen title: \(state(app))")
        } else {
            say("\(variant) no title on the Lock Screen")
        }

        // Control Center.
        XCUIDevice.shared.press(.home); sleep(2)
        XCUIDevice.shared.press(.home); sleep(2)
        let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.005))
        top.press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.6)))
        sleep(3)
        shot("4-cc")
        dump("4-cc")
        if let e = title() {
            say("\(variant) Control Center title: type \(e.elementType.rawValue) '\(e.label)' \(e.frame)")
            e.tap()
            sleep(4)
            shot("5-cc-tapped")
            dump("5-cc-tapped")
            say("\(variant) after tapping the Control Center title: \(state(app))")
            if app.state != .runningForeground, let again = title() {
                say("\(variant) expanded title: type \(again.elementType.rawValue) '\(again.label)' \(again.frame)")
                again.tap()
                sleep(4)
                shot("6-cc-again")
                say("\(variant) after tapping the expanded title: \(state(app))")
            }
        } else {
            say("\(variant) no title in Control Center")
        }
    }
}
