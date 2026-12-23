import CoreGraphics

/// Where a remote window was here, to bring it back later. Saved, so it never has the window's title.
public struct WindowPlace: Codable, Sendable, Equatable {
    public var app: String
    public var windowID: UInt32
    /// Of the remote window, in points.
    public var size: CGSize
    /// Here, with AppKit's origin at the bottom left. `nil` if it filled the screen.
    public var frame: CGRect?
    public var isMinimized: Bool

    public init(app: String, windowID: UInt32, size: CGSize, frame: CGRect?, isMinimized: Bool = false) {
        self.app = app
        self.windowID = windowID
        self.size = size
        self.frame = frame
        self.isMinimized = isMinimized
    }

    /// Which window belongs where, in the order of `places`: the same one if it's still there, or else another of its app, the most similar
    /// size first. Places without a window are left out. IDs start over when that Mac restarts, so the app has to be the same, too.
    /// Minimized windows aren't in the list of a new connection. Unless `replacesMinimized`, no other one takes their place.
    public static func matches(_ places: [WindowPlace], in windows: [RemoteWindow], replacesMinimized: Bool = true) -> [(place: WindowPlace, window: RemoteWindow)] {
        var found: [Int: RemoteWindow] = [:], free = windows
        func claim(_ window: RemoteWindow, for index: Int) {
            found[index] = window
            free.removeAll { $0.id == window.id }
        }
        for (index, place) in places.enumerated() {
            if let same = free.first(where: { $0.id == place.windowID && $0.app == place.app }) { claim(same, for: index) }
        }
        while true {
            let pairs = places.enumerated().filter { found[$0.offset] == nil && (replacesMinimized || !$0.element.isMinimized) }.flatMap { index, place in
                free.filter { $0.app == place.app && !$0.isScreen }.map { (index: index, window: $0, difference: place.difference(to: $0)) }
            }
            guard let best = pairs.min(by: { $0.difference < $1.difference }) else { break }
            claim(best.window, for: best.index)
        }
        return places.enumerated().compactMap { index, place in found[index].map { (place, $0) } }
    }

    private func difference(to window: RemoteWindow) -> CGFloat {
        abs(window.frame.width - size.width) + abs(window.frame.height - size.height)
    }

    /// The frame, if it can still be reached. Otherwise it moves to the nearest of the `screens`, and keeps its shape if it has to shrink.
    /// The first screen is for when none is near.
    public func frame(on screens: [CGRect]) -> CGRect? {
        guard let frame, frame.width >= 1, frame.height >= 1, let first = screens.first else { return frame }
        func shown(on screen: CGRect) -> CGFloat {
            let part = frame.intersection(screen)
            return part.isNull ? 0 : part.width * part.height
        }
        // It's moved by its top edge.
        let top = CGRect(x: frame.minX, y: frame.maxY - 40, width: frame.width, height: 40)
        let isReachable = screens.contains { screen in
            let part = top.intersection(screen)
            return !part.isNull && part.width >= 80 && part.height >= 20 && screen.width >= frame.width && screen.height >= frame.height
        }
        guard !isReachable, screens.map(shown).reduce(0, +) < frame.width * frame.height * 0.9 else { return frame }
        let screen = screens.dropFirst().reduce(first) { shown(on: $1) > shown(on: $0) ? $1 : $0 }
        let factor = min(1, screen.width / frame.width, screen.height / frame.height)
        let size = CGSize(width: frame.width * factor, height: frame.height * factor)
        return CGRect(x: min(max(frame.minX, screen.minX), screen.maxX - size.width), y: min(max(frame.maxY - size.height, screen.minY), screen.maxY - size.height),
                      width: size.width, height: size.height)
    }

    /// Local points per remote point for a window of `size` shown as `local`. `nil` if they have different shapes.
    public static func scale(of size: CGSize, shownAs local: CGSize) -> CGFloat? {
        guard size.width >= 1, size.height >= 1 else { return nil }
        let scale = min(1, local.width / size.width)
        return abs(size.width * scale - local.width) < 2 && abs(size.height * scale - local.height) < 2 ? scale : nil
    }

    /// Whether the remote window still has the size it had.
    public func isSize(_ other: CGSize) -> Bool { abs(size.width - other.width) < 1.5 && abs(size.height - other.height) < 1.5 }
}
