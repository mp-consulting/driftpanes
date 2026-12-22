import CoreGraphics

/// Pure decisions about windows, kept apart from the system calls so they can be tested.
public enum WindowRules {
    /// Layers of the Dock, the menu bar and menu bar icons.
    private static let systemLayers: Set<Int> = [20, 24, 25]

    /// Menus are on layer 101, alerts on 8, floating panels on 3.
    public static func isPopupLayer(_ layer: Int) -> Bool {
        (1..<1000).contains(layer) && !systemLayers.contains(layer)
    }

    /// A title bar drag moves the window without resizing it.
    /// Dragging the left or top edge also moves the origin, but changes the size.
    public static func isMoved(from start: CGRect, to current: CGRect) -> Bool {
        let isSameSize = abs(start.width - current.width) < 1 && abs(start.height - current.height) < 1
        return isSameSize && (abs(start.minX - current.minX) >= 1 || abs(start.minY - current.minY) >= 1)
    }

    /// Corner radius in pixels, from the alpha values of an image's top row: the clear run before the first solid pixel.
    public static func cornerRadius(topRowAlpha alpha: some Collection<UInt8>) -> Int {
        let clear = alpha.prefix { $0 < 128 }.count
        // A fully clear row means the picture isn't usable, not that the window is round.
        return clear > alpha.count / 2 ? 0 : clear
    }
}
