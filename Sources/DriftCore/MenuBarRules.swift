import CoreGraphics
import Foundation

/// Decides what belongs to a menu bar: where its icons are, and what opened from it.
public enum MenuBarRules {
    /// From the corner to just behind the Apple logo.
    private static let appleMenuWidth: CGFloat = 48

    /// Whether this window is the menu bar of `display`. It's gone while an app fills the screen, and a click there would reach the app.
    public static func isBar(layer: Int, frame: CGRect, on display: CGRect) -> Bool {
        layer == 24 && abs(frame.minX - display.minX) < 1 && abs(frame.minY - display.minY) < 1 && abs(frame.width - display.width) < 1
            && (15...60).contains(frame.height)
    }

    public static func appleMenu(in bar: CGRect) -> CGRect { CGRect(x: bar.minX, y: bar.minY, width: appleMenuWidth, height: bar.height) }

    /// The right end, from the first icon on. Apps park icons they hide outside the bar. Without any known, a guess.
    public static func icons(_ frames: [CGRect], in bar: CGRect) -> CGRect {
        let first = frames.filter { $0.width >= 4 && $0.width < bar.width / 2 && bar.contains(CGPoint(x: $0.midX, y: $0.midY)) }.map(\.minX).min()
        let start = max(first.map { $0 - 6 } ?? bar.maxX - min(600, bar.width / 2), appleMenu(in: bar).maxX).rounded(.down)
        return CGRect(x: start, y: bar.minY, width: bar.maxX - start, height: bar.height)
    }

    /// Status menus are on layer 101, popovers often on the icons' own 25, and system panels in between. 20 is the Dock.
    public static func isMenuLayer(_ layer: Int) -> Bool { (1..<1000).contains(layer) && layer != 20 }

    /// Whether a new window hangs from the bar where the pointer is. Near the edge of the screen it's moved aside.
    public static func hangs(_ frame: CGRect, from bar: CGRect, at x: CGFloat) -> Bool {
        (bar.maxY - 4...bar.maxY + 40).contains(frame.minY) && (frame.minX - 60...frame.maxX + 60).contains(x)
    }

    /// How far to move something that opened elsewhere on the screen, so that it hangs from the bar where the pointer was.
    public static func shift(of frame: CGRect, to bar: CGRect, at x: CGFloat) -> CGVector {
        CGVector(dx: (x - frame.midX).rounded(), dy: bar.maxY + 4 - frame.minY)
    }

    /// Input for the bar stays in it, unless a drag has gone on into what is open. Positions are 0...1 inside `area`.
    public static func limited(_ position: CGPoint, in area: CGRect, open: [CGRect]) -> CGPoint {
        guard position.x.isFinite, position.y.isFinite else { return CGPoint(x: 0.5, y: 0.5) }
        let point = PointerMapper.point(position, in: area)
        if open.contains(where: { $0.contains(point) }) { return position }
        return CGPoint(x: min(max(position.x, 0), 1), y: min(max(position.y, 0), 0.95))
    }
}

/// Lets something out when the pointer rests at the top of the screen, and in again when it has left.
public struct EdgeReveal: Sendable {
    public private(set) var isOut = false
    private var since: TimeInterval?
    private var mustLeave = false
    /// Long enough not to come out for everyone who only passes by.
    private static let dwell = 0.25
    private static let grace = 0.45

    public init() {}

    /// `holds` while something is open that hangs from it.
    public mutating func update(at time: TimeInterval, touchesEdge: Bool, isInside: Bool, isPressed: Bool, holds: Bool) {
        if isOut {
            guard !isInside, !holds else { return since = nil }
            if time - (since ?? time) >= Self.grace { putAway(touchesEdge: touchesEdge) } else { since = since ?? time }
        } else if !touchesEdge {
            (since, mustLeave) = (nil, false)
        } else if isPressed {
            // On its way to this Mac's own menus.
            mustLeave = true
        } else if !mustLeave {
            if time - (since ?? time) >= Self.dwell { (isOut, since) = (true, nil) } else { since = since ?? time }
        }
    }

    /// A click somewhere else. It doesn't come back before the pointer has been away.
    public mutating func putAway(touchesEdge: Bool = true) { (isOut, since, mustLeave) = (false, nil, touchesEdge) }
}
