import Foundation

/**
 * The player on another device, while this iPhone is its remote control.
 * [PlayerController] hands its buttons over to it and shows what it reports.
 */
@MainActor
protocol RemotePlayer: AnyObject {
    func positionMs() -> Int64
    func toggle()
    func resume()
    func pause()
    func next()
    func previous()
    /** Fade into the next track now. */
    func mix()
    func seek(_ positionMs: Int64)
    func jump(_ index: Int)
    func move(_ from: Int, _ to: Int)
    func remove(_ index: Int)
    func clearUpcoming()
    /** What it will be after this tap. */
    func cycleShuffle() -> ShuffleMode
    func cycleRepeat()
    func start(_ songs: [Song], index: Int, source: String)
    func add(_ songs: [Song], next: Bool)
}
