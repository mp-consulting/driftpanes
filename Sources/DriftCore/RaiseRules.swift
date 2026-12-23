/// What to do while a window is on its way to the top of the others.
public enum RaiseRules {
    public enum Step: Equatable, Sendable { case done, wait, askAgain, giveUp }

    /// `isReachable` is also true when another window of the same app is above it, such as a dialog that never goes below.
    /// A short wait tells that from a window that is still coming.
    public static func next(isOnTop: Bool, isReachable: Bool, waited: Duration, hasAskedAgain: Bool) -> Step {
        if isOnTop || (isReachable && waited >= .milliseconds(250)) { return .done }
        if waited >= .milliseconds(1800) { return .giveUp }
        return waited >= .milliseconds(500) && !hasAskedAgain ? .askAgain : .wait
    }
}
