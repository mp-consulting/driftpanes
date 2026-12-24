import CoreGraphics

/// The way to a user's password field, one picture of the lock screen at a time. The password follows, so everything that counts has
/// to be seen twice in a row.
public struct LockScreenWay: Sendable {
    public enum Move: String, Sendable {
        /// Look again.
        case wait
        case click
        case clickBeside
        case clearAndClickBeside
        case escape
        case type
        case giveUp
    }

    private let user: String
    private let users: [String]
    /// Where the user's name was in the last picture, in a list.
    private var seen: CGPoint?
    /// The last thing done was a click on the user's name in the list. macOS shows a field without a name then.
    private var hasChosen = false
    private var isSure = false
    private var lost = 0
    private var refusals = 0
    /// Where to click.
    public private(set) var target = CGPoint.zero
    /// Whether there was a name that could be this user's or someone else's.
    public private(set) var wasUnclear = false

    /// macOS went to someone else's field instead, each time this user's name was clicked. It does that while it believes that another
    /// switch between users is still under way, which can last until a restart.
    public var wasRefused: Bool { refusals > 1 }

    /// `users` are the names of everyone with an account.
    public init(to user: String, among users: [String]) { (self.user, self.users) = (user, users) }

    public mutating func next(seeing labels: [LockScreen.Label]) -> Move {
        if LockScreen.isUnclear(user, among: users, seeing: labels) { wasUnclear = true }
        let step = LockScreen.step(toUnlock: user, among: users, seeing: labels), last = seen
        seen = nil
        switch step {
        case .type: return sure()
        // The list went away because of the click on this name, so the field is that user's. Its hint is there, or it's still opening.
        case .wake where hasChosen && !LockScreen.hasNames(labels, among: users + [user]):
            if labels.contains(where: { $0.center.y > 0.35 }) { return sure() }
            isSure = false
            lost += 1
            if lost % 3 != 0 { return .wait }
            hasChosen = false
            return .clickBeside
        case .choose(let point):
            (isSure, hasChosen) = (false, false)
            // Not while the list is still moving.
            guard let last, abs(last.x - point.x) < 0.005, abs(last.y - point.y) < 0.005 else {
                seen = point
                return .wait
            }
            (target, hasChosen) = (point, true)
            return .click
        case .wake:
            (isSure, hasChosen) = (false, false)
            lost += 1
            // A click brings up the names or a field, Esc goes from a field to the list. With something typed already it may only clear that.
            return [.clearAndClickBeside, .clickBeside, .escape][lost % 3]
        case .goBack:
            if hasChosen { refusals += 1 }
            (isSure, hasChosen) = (false, false)
            return wasRefused ? .giveUp : .escape
        case .noSuchUser: return .giveUp
        }
    }

    /// There was no picture, so another field may show by now.
    public mutating func missed() { (seen, isSure, hasChosen) = (nil, false, false) }

    private mutating func sure() -> Move {
        defer { isSure = true }
        return isSure ? .type : .wait
    }
}
