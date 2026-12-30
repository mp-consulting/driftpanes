import Foundation

/// Decides when to compare a window's black picture with the window by itself, and how often to capture it anew.
///
/// A capture that began while another window covered its own has stayed black for good, though the window was drawn and its
/// thumbnail showed it (seen on macOS 27.3 with Slack under a window of the same frame). Only a new capture brought the picture back.
/// Looking at the window by itself takes a capture of its own, so that only happens while the picture is black all over.
public struct BlackPicture: Sendable {
    /// A window that is really black is looked at again and again, so not often.
    public static let looksApart = 8
    public static let mostRestarts = 3

    private let wait: Duration
    private var nextLook: ContinuousClock.Instant?
    private var restarts = 0

    /// `wait` is how long a picture stays black before anything looks: a window may just be opening.
    public init(wait: Duration = .milliseconds(1500)) { self.wait = wait }

    /// Whether to look at the window by itself now. `isBlack` is `nil` when there is no picture to tell from.
    public mutating func looks(isBlack: Bool?, at now: ContinuousClock.Instant = .now) -> Bool {
        guard let isBlack else { return false }
        guard isBlack else {
            // It works, so the next black picture gets all the tries again.
            (nextLook, restarts) = (nil, 0)
            return false
        }
        guard restarts < Self.mostRestarts else { return false }
        guard let next = nextLook else {
            nextLook = now + wait
            return false
        }
        guard now >= next else { return false }
        nextLook = now + wait * Self.looksApart
        return true
    }

    /// The window wasn't black, so its capture begins anew. The new one gets the same time to show something.
    public mutating func restarted(at now: ContinuousClock.Instant = .now) {
        restarts += 1
        nextLook = now + wait
    }
}
