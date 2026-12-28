/// Under heavy load macOS now and then refuses a capture that is allowed, and asks the user for a permission it already has. Each further try may
/// bring up that question again, so after a refusal there are none for a while, and longer each time it goes on.
public struct CapturePause: Sendable {
    private let unit: Duration
    private var refusals = 0
    private var end: ContinuousClock.Instant?

    /// `unit` is the first pause.
    public init(unit: Duration = .seconds(5)) { self.unit = unit }

    /// What is left of it. `nil` when captures may be tried.
    public func left(at now: ContinuousClock.Instant = .now) -> Duration? { end.flatMap { $0 > now ? now.duration(to: $0) : nil } }

    /// Several captures are often under way at once, and refused together: that counts once. True if a pause begins.
    /// Some go through in between (seen at a load of 600), so only a minute without a refusal means that it's over.
    @discardableResult public mutating func refused(at now: ContinuousClock.Instant = .now) -> Bool {
        guard left(at: now) == nil else { return false }
        if let end, end.duration(to: now) >= unit * 12 { refusals = 0 }
        end = now + unit * [1, 2, 4, 6][min(refusals, 3)]
        refusals += 1
        return true
    }
}
