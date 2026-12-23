import XCTest

final class ProbeTests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private lazy var out = URL(fileURLWithPath: env["SHOTS"] ?? "/tmp/probe")
    private lazy var name = env["VARIANT"] ?? "x"
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    private func shot(_ step: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: out.appendingPathComponent("\(name)-\(step).png"))
    }
    private func dump(_ step: String) {
        try? springboard.debugDescription.write(to: out.appendingPathComponent("\(name)-\(step).txt"), atomically: true, encoding: .utf8)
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
        if let policy = env["POLICY"] {
            app.launchEnvironment["PROBE_POLICY"] = policy
            app.launch()
            sleep(6)
        }
        XCUIDevice.shared.press(.home)
        sleep(2)
        shot("1-home")
        print("PROBE \(name) after home: \(state(app))")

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
            print("PROBE \(name) lock screen title: type \(e.elementType.rawValue) '\(e.label)' \(e.frame)")
            e.tap()
            sleep(5)
            shot("3-lock-tapped")
            print("PROBE \(name) after tapping the Lock Screen title: \(state(app))")
        } else {
            print("PROBE \(name) no title on the Lock Screen")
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
            print("PROBE \(name) Control Center title: type \(e.elementType.rawValue) '\(e.label)' \(e.frame)")
            e.tap()
            sleep(4)
            shot("5-cc-tapped")
            dump("5-cc-tapped")
            print("PROBE \(name) after tapping the Control Center title: \(state(app))")
            if app.state != .runningForeground, let again = title() {
                print("PROBE \(name) expanded title: type \(again.elementType.rawValue) '\(again.label)' \(again.frame)")
                again.tap()
                sleep(4)
                shot("6-cc-again")
                print("PROBE \(name) after tapping the expanded title: \(state(app))")
            }
        } else {
            print("PROBE \(name) no title in Control Center")
        }
    }
}
