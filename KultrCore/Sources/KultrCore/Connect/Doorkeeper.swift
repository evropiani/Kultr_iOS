import Foundation

/**
 * Who may ask to be let in, and how often. The door stands open to everyone
 * who knows the Navidrome account: they can ask as much as they like, but
 * must not get to choose the number that is shown.
 */
struct Doorkeeper {
    /** How long the group's answer to a question counts: the two clocks may be one step apart. */
    private static let stepSeconds = 600.0

    /** Different questions answered in that time. Every one is a try at a six-digit number. */
    static let questions = 30

    /** Requests on the screen at once. */
    static let waiting = 5

    private var asked: [String: Date] = [:]

    /** Whether the question `q` gets an answer. Asking the same again is free. */
    mutating func hears(_ q: String, now: Date = Date()) -> Bool {
        asked = asked.filter { $0.value <= now && now.timeIntervalSince($0.value) < Self.stepSeconds }
        if asked[q] != nil { return true }
        guard asked.count < Self.questions else { return false }
        asked[q] = now
        return true
    }

    static func step(at now: Date = Date()) -> Int { Int((now.timeIntervalSince1970 / stepSeconds).rounded(.down)) }

    /** The number comes from outside and can be anything. */
    static func timely(_ step: Int, now: Date = Date()) -> Bool {
        let here = Self.step(at: now)
        return (here - 1...here + 1).contains(step)
    }
}
