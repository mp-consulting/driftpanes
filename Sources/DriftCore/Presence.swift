import Foundation

/// Whether someone sits at a Mac, told by when its own keyboard, mouse or trackpad were last used.
public enum Presence {
    /// How long after that they still count as there: they may be reading.
    public static let stay = Duration.seconds(60)
    /// A display that changes its size may move the pointer by itself.
    public static let echo = Duration.seconds(2)

    /// `sinceInput` is `nil` if nobody was seen. What came right after the agent changed a display doesn't count.
    public static func isThere(sinceInput: Duration?, sinceChange: Duration? = nil) -> Bool {
        guard let sinceInput, sinceInput < stay else { return false }
        if let sinceChange, sinceInput <= sinceChange, sinceChange - sinceInput < echo { return false }
        return true
    }
}

/// What happens to a display whose whole screen the client wants in another size.
public enum ScreenWish {
    /// The client asked for the size, its pointer moved over a window, or it is time to look again.
    public enum Moment: Sendable, CaseIterable { case asked, pointerMoved, look }
    /// `keep` gives the display its own size, if it has another, and tells the client.
    public enum Step: Sendable { case fit, keep, wait }

    /// Never under the eyes of someone who is there. Once they left, only the client's pointer brings the size:
    /// a display that changes by itself surprises, and a click was aimed at the picture of the old size.
    public static func step(at moment: Moment, isFitted: Bool, isSomeoneThere: Bool) -> Step {
        switch (isSomeoneThere, moment) {
        case (true, .asked): .keep
        case (true, _): isFitted ? .keep : .wait
        case (false, .asked): .fit
        case (false, .pointerMoved): isFitted ? .wait : .fit
        case (false, .look): .wait
        }
    }
}
