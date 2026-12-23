/// Tells whether a click brought up another app, such as a link that opens in the browser, and which of its windows to show.
public struct AppHandoff: Sendable {
    public enum Step: Equatable, Sendable { case wait, giveUp, open(UInt32) }

    /// The app that was clicked.
    public let source: Int32
    /// In front at the time of the click. Whatever that was, the click didn't bring it up.
    private let before: Int32?
    private let clicked: ContinuousClock.Instant
    private var app: Int32?
    private var appSince: ContinuousClock.Instant
    private var window: UInt32?
    private var windowSince: ContinuousClock.Instant

    public init(source: Int32, front: Int32?, at now: ContinuousClock.Instant = .now) {
        self.source = source
        before = front
        clicked = now
        appSince = now
        windowSince = now
    }

    /// `window` is the topmost one of the app in front. `isSourceVisible` is false once the clicked app has no window left: when it quits or
    /// hides, macOS brings up the app from before, which nobody asked for.
    public mutating func next(front: Int32?, isSourceVisible: Bool, window topmost: UInt32?, at now: ContinuousClock.Instant = .now) -> Step {
        guard isSourceVisible else { return .giveUp }
        guard let front, front != source, front != before else {
            app = nil
            window = nil
            return now - clicked > .seconds(6) ? .giveUp : .wait
        }
        if app != front {
            guard now - clicked <= .seconds(6) else { return .giveUp }
            (app, appSince, window) = (front, now, nil)
        }
        // A big app takes its time to start.
        guard let topmost else { return now - appSince > .seconds(15) ? .giveUp : .wait }
        if window != topmost { (window, windowSince) = (topmost, now) }
        // It may open another one, or the clicked app may be about to go.
        return now - windowSince >= .milliseconds(300) ? .open(topmost) : .wait
    }
}
