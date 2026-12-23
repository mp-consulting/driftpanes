import Foundation

/// When to try again after a connection was lost: soon at first, then every half minute, for ten minutes. While this Mac sleeps no time passes.
public struct Reconnect: Sendable {
    private let unit: Duration
    private let end: SuspendingClock.Instant
    private var attempts = 0

    /// `unit` is a second. Tests shorten it.
    public init(at now: SuspendingClock.Instant = .now, unit: Duration = .seconds(1)) {
        self.unit = unit
        end = now + unit * 600
    }

    /// The pause before the next attempt. `nil` when it's time to give up.
    public mutating func next(at now: SuspendingClock.Instant = .now) -> Duration? {
        guard now < end else { return nil }
        defer { attempts += 1 }
        return unit * [1, 2, 4, 8, 15, 30][min(attempts, 5)]
    }
}
