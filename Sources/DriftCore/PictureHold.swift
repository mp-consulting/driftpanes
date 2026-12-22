import Foundation

/// Decides which pictures of a window to leave out because the window is closing, or on its way into or out of the Dock.
///
/// macOS captures its own minimize animation: the window shrinks away and leaves black behind. The client has an animation
/// of its own for that, which needs the last whole picture.
public struct PictureHold: Sendable {
    /// Longer than the animation. A window that is still partly black then really looks like that.
    public static let limit: TimeInterval = 1.2
    /// Coming back takes a busy Mac longer, and a window that comes back is never black for good.
    public static let limitComingBack: TimeInterval = 5

    /// Places just inside the window's edges, as fractions of its size. Away from the corners, which are round.
    public static let probes: [(x: Double, y: Double)] = {
        let along = [0.15, 0.3, 0.5, 0.7, 0.85]
        return along.flatMap { [(0, $0), (1, $0), ($0, 0), ($0, 1)] }
    }()

    /// Where the last picture that was shown had something other than black.
    private var usual: [Bool]?
    private var end: TimeInterval?
    private var isAway = false

    public init() {}

    /// `drawn` says for each of the `probes` whether it is anything but black. Asking for `isOnScreen` takes
    /// a moment, so that only happens when needed.
    public mutating func holds(drawn: [Bool], isOnScreen: @autoclosure () -> Bool, at time: TimeInterval) -> Bool {
        guard let usual, zip(usual, drawn).contains(where: { $0 && !$1 }) else { return show(drawn) }
        // In the Dock there is nothing to see. Coming back out, the animation runs again.
        guard isOnScreen() else {
            isAway = true
            return true
        }
        if isAway {
            isAway = false
            end = time + Self.limitComingBack
            return true
        }
        guard let end else {
            // All black at once is a film between two scenes: the animation starts at an edge.
            guard drawn.contains(true) else { return show(drawn) }
            self.end = time + Self.limit
            return true
        }
        return time < end || show(drawn)
    }

    private mutating func show(_ drawn: [Bool]) -> Bool {
        usual = drawn
        end = nil
        isAway = false
        return false
    }
}
