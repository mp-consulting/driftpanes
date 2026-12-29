import CoreGraphics
import Foundation

/// Pure decisions about windows, kept apart from the system calls so they can be tested.
public enum WindowRules {
    /// Layers of the Dock, the menu bar and menu bar icons.
    private static let systemLayers: Set<Int> = [20, 24, 25]

    /// Whether a window on this layer can stand for its app. A modal one can while it's all there is, such as a welcome screen.
    public static func isMainLayer(_ layer: Int, hasOrdinaryWindow: Bool) -> Bool { layer == 0 || (layer == 8 && !hasOrdinaryWindow) }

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

    /// The smallest window worth listing. Smaller ones are parts of another.
    public static func isListable(_ size: CGSize) -> Bool { size.width >= 80 && size.height >= 60 }

    /// A small window lying entirely on its app's main one belongs to its picture. macOS puts its sharing control there.
    public static func isOverlay(_ frame: CGRect, on parent: CGRect) -> Bool {
        !isListable(frame.size) && frame.width >= 4 && frame.height >= 4 && parent.insetBy(dx: -1, dy: -1).contains(frame)
    }

    /// One edge pulled by the mouse to resize a window.
    public struct EdgeDrag: Equatable, Sendable {
        public enum Edge: Sendable { case left, right, top, bottom }
        public var edge: Edge
        public var offset: CGVector

        public init(edge: Edge, offset: CGVector) {
            self.edge = edge
            self.offset = offset
        }

        /// Where to grab: the last point still inside the window.
        public func handle(of frame: CGRect) -> CGPoint {
            switch edge {
            case .left: CGPoint(x: frame.minX, y: frame.midY)
            case .right: CGPoint(x: frame.maxX - 1, y: frame.midY)
            case .top: CGPoint(x: frame.midX, y: frame.minY)
            case .bottom: CGPoint(x: frame.midX, y: frame.maxY - 1)
            }
        }

        /// A little way into the window. Dragged there first, the points an app ignores end up helping an edge outwards,
        /// which matters when the pointer is about to run into the edge of the screen.
        public var runUp: CGVector {
            switch edge {
            case .left: CGVector(dx: 10, dy: 0)
            case .right: CGVector(dx: -10, dy: 0)
            case .top: CGVector(dx: 0, dy: 10)
            case .bottom: CGVector(dx: 0, dy: -10)
            }
        }

        /// How much further the pointer has to go for the size this drag was meant to give.
        /// Apps ignore the first few points of a drag, and some more when they are busy.
        public func correction(from start: CGRect, now: CGRect) -> CGVector {
            switch edge {
            case .left: CGVector(dx: now.width - (start.width - offset.dx), dy: 0)
            case .right: CGVector(dx: start.width + offset.dx - now.width, dy: 0)
            case .top: CGVector(dx: 0, dy: now.height - (start.height - offset.dy))
            case .bottom: CGVector(dx: 0, dy: start.height + offset.dy - now.height)
            }
        }

        /// A point just inside, to check that nothing covers the edge.
        public func probe(of frame: CGRect) -> CGPoint {
            let point = handle(of: frame)
            return CGPoint(x: min(max(point.x, frame.minX + 3), frame.maxX - 3), y: min(max(point.y, frame.minY + 3), frame.maxY - 3))
        }
    }

    /// The bottom right corner, held while a window follows the client's mouse. The top left stays put, as it does in the client's picture.
    public struct CornerGrip: Equatable, Sendable {
        private let start: CGRect
        private let screen: CGRect
        /// Rounded corners leave the outermost points outside the window.
        private static let inset: CGFloat = 4

        /// `nil` when the corner is off the screen.
        public init?(frame: CGRect, screen: CGRect) {
            guard screen.contains(CGPoint(x: frame.maxX - 1, y: frame.maxY - 1)) else { return nil }
            start = frame
            self.screen = screen
        }

        public var handle: CGPoint { CGPoint(x: start.maxX - Self.inset, y: start.maxY - Self.inset) }

        /// Where to drag the handle to. The mouse can't leave the screen.
        public func target(for size: CGSize) -> CGPoint {
            CGPoint(x: min(max(handle.x + size.width - start.width, screen.minX), screen.maxX - 1),
                    y: min(max(handle.y + size.height - start.height, screen.minY), screen.maxY - 1))
        }
    }

    /// Where a window has to be for `size` to fit on the screen. macOS cuts off what would go past the right or bottom edge.
    /// Stays where it is if it can.
    public static func origin(of frame: CGRect, for size: CGSize, screen: CGRect) -> CGPoint {
        CGPoint(x: min(frame.minX, max(screen.minX, screen.maxX - size.width)), y: min(frame.minY, max(screen.minY, screen.maxY - size.height)))
    }

    /// What to ask of a window that was to fill `space` but stopped at `size`, because its app won't let it get that small: the
    /// smallest size in the shape of the space, so its picture can still fill it. `nil` when it isn't too big.
    public static func size(shapedLike space: CGSize, for size: CGSize) -> CGSize? {
        guard space.width >= 1, space.height >= 1 else { return nil }
        let factor = max(size.width / space.width, size.height / space.height)
        // Apps that count in lines or columns are always a little off.
        guard factor > 1.02 else { return nil }
        return CGSize(width: (space.width * factor).rounded(), height: (space.height * factor).rounded())
    }

    /// What to ask of a window that was to fill `space` but stopped at `size`, because its screen has no room for more: the
    /// biggest size in the shape of the space, so its picture can be enlarged to fill it. `nil` when it isn't too small.
    public static func size(shapedLike space: CGSize, within size: CGSize) -> CGSize? {
        guard space.width >= 1, space.height >= 1, size.width >= 1, size.height >= 1 else { return nil }
        let factor = min(size.width / space.width, size.height / space.height)
        guard factor < 0.98 else { return nil }
        return CGSize(width: (space.width * factor).rounded(), height: (space.height * factor).rounded())
    }

    /// The drags that give a window a new size. Right and bottom edges first, then left and top for what doesn't fit the screen.
    /// Edges off the screen can't be grabbed, so the result may fall short.
    public static func edgeDrags(from frame: CGRect, to size: CGSize, screen: CGRect) -> [EdgeDrag] {
        func split(_ change: CGFloat, low: CGFloat, high: CGFloat, screenLow: CGFloat, screenHigh: CGFloat) -> (low: CGFloat, high: CGFloat) {
            let canUseHigh = high <= screenHigh, canUseLow = low >= screenLow
            let atHigh = canUseHigh ? min(change, screenHigh - high) : 0
            let rest = change - atHigh
            return (canUseLow ? -min(rest, low - screenLow) : 0, atHigh)
        }
        let x = split(size.width - frame.width, low: frame.minX, high: frame.maxX, screenLow: screen.minX, screenHigh: screen.maxX)
        let y = split(size.height - frame.height, low: frame.minY, high: frame.maxY, screenLow: screen.minY, screenHigh: screen.maxY)
        return [EdgeDrag(edge: .right, offset: CGVector(dx: x.high, dy: 0)), EdgeDrag(edge: .bottom, offset: CGVector(dx: 0, dy: y.high)),
                EdgeDrag(edge: .left, offset: CGVector(dx: x.low, dy: 0)), EdgeDrag(edge: .top, offset: CGVector(dx: 0, dy: y.low))]
            // A mouse can't be more precise than a point.
            .filter { abs($0.offset.dx) > 1 || abs($0.offset.dy) > 1 }
    }

    /// The widest pictures that all fit in `size`, each with a caption below it, and how many go in a row.
    public static func tiles(_ count: Int, in size: CGSize, spacing: CGFloat, caption: CGFloat) -> (columns: Int, width: CGFloat) {
        guard count > 0 else { return (1, 80) }
        let options = (1...count).map { columns in
            let rows = CGFloat((count + columns - 1) / columns)
            let wide = (size.width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
            let high = (size.height - spacing * (rows - 1)) / rows - caption
            return (columns: columns, width: min(wide, high / ThumbnailSize.ratio, 640))
        }
        // Fewer in a row when it makes no difference.
        let best = options.dropFirst().reduce(options[0]) { $1.width > $0.width + 0.5 ? $1 : $0 }
        return (best.columns, max(best.width, 80))
    }

    /// The biggest rectangle of the same shape as `size`, in the middle of `bounds`.
    public static func fitting(_ size: CGSize, in bounds: CGRect) -> CGRect {
        guard size.width >= 1, size.height >= 1 else { return bounds }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(x: bounds.midX - fitted.width / 2, y: bounds.midY - fitted.height / 2, width: fitted.width, height: fitted.height)
    }

    /// Where a window ends in a picture that is black around it: somewhere between `low` and `high`, the sizes it had lately.
    /// A window that is black at its edge too gets the smaller size.
    public static func edge(from low: Int, to high: Int, isDrawn: (Int) -> Bool) -> Int {
        guard high > low else { return low }
        return (low..<high).last(where: isDrawn).map { $0 + 1 } ?? low
    }

    /// Where to put a picture so that the part of it called `content`, at its top left, fills a view.
    public static func placement(of picture: CGSize, showing content: CGSize, in view: CGSize) -> CGRect {
        guard content.width >= 1, content.height >= 1 else { return CGRect(origin: .zero, size: view) }
        return CGRect(x: 0, y: 0, width: picture.width * view.width / content.width, height: picture.height * view.height / content.height)
    }

    /// The pixels of a window's picture cut out of a display, and the area it shows. Video needs even numbers of pixels, and a picture stretched
    /// by the one that is missing is blurred all over. So an odd size takes a pixel more of the screen, or one less at the display's edge.
    public static func evenCapture(of area: CGRect, scale: CGFloat, on display: CGRect) -> (width: Int, height: Int, area: CGRect) {
        func side(_ length: CGFloat, from start: CGFloat, to end: CGFloat) -> Int {
            let pixels = max(2, Int((length * scale / 2).rounded()) * 2)
            return pixels > 2 && start + CGFloat(pixels) / scale > end + 0.01 ? pixels - 2 : pixels
        }
        let width = side(area.width, from: area.minX, to: display.maxX), height = side(area.height, from: area.minY, to: display.maxY)
        return (width, height, CGRect(origin: area.origin, size: CGSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale)))
    }

    /// Whether a picture keeps its own size in a view that is up to a `pixel` bigger or smaller, which is what `evenCapture` makes of an odd size.
    /// It loses that pixel at the edge, or leaves it empty: fitted to the view, all of it would be blurred.
    public static func keepsSize(_ picture: CGSize, in view: CGSize, pixel: CGFloat) -> Bool {
        picture != view && abs(picture.width - view.width) <= pixel + 0.01 && abs(picture.height - view.height) <= pixel + 0.01
    }

    /// Whether a window kept its size, give or take what an app or a changed Dock makes of it.
    public static func isAbout(_ size: CGSize, _ other: CGSize) -> Bool {
        abs(size.width - other.width) <= other.width * 0.05 && abs(size.height - other.height) <= other.height * 0.05
    }

    /// How big to show a remote window that was given `space` here but came out as `size`: smaller when it wouldn't shrink
    /// that far, so it never covers more than that. Never bigger than `full`, unless it `enlarges`: then one that wouldn't grow
    /// that far is as big as the space takes, and less sharp.
    public static func scale(for size: CGSize, in space: CGSize, full: CGFloat, enlarges: Bool = false) -> CGFloat {
        guard size.width >= 1, size.height >= 1 else { return full }
        let fitting = min(space.width / size.width, space.height / size.height)
        if enlarges, fitting > full * 1.02 { return fitting }
        // Rounding on the way there and back isn't worth a blurry picture.
        return min(full, (space.width + 1) / size.width >= full ? full : space.width / size.width,
                   (space.height + 1) / size.height >= full ? full : space.height / size.height)
    }

    /// The same as alpha values for a row cut out of the screen, where black is what surrounds the window. `brightness` is each pixel's brightest channel.
    public static func alpha(ofRowOnBlack brightness: [UInt8]) -> [UInt8] {
        guard !brightness.isEmpty else { return [] }
        let solid = Int(brightness[brightness.count / 2])
        // Too dark to tell from what surrounds it.
        guard solid >= 12 else { return brightness.map { _ in 255 } }
        return brightness.map { UInt8(min(255, Int($0) * 255 / solid)) }
    }

    /// Alerts have the rim of `menuMargin`, too. One that stands for its app is listed without it.
    public static func hasRim(layer: Int) -> Bool { layer == 101 || layer == 8 }

    /// The invisible rim around a menu since macOS 27. Its window has a hidden twin of the same app, exactly as big as the menu.
    /// Menus that apps draw themselves have neither.
    public static func menuMargin(of frame: CGRect, twins: [CGRect]) -> CGFloat {
        twins.lazy.map { twin -> CGFloat in
            let sides = [twin.minX - frame.minX, twin.minY - frame.minY, frame.maxX - twin.maxX, frame.maxY - twin.maxY]
            let margin = sides[0]
            return margin >= 8 && twin.width >= 4 && twin.height >= 4 && sides.allSatisfy { abs($0 - margin) <= 1 } ? margin : 0
        }.max() ?? 0
    }

    /// The see-through rim some panels leave for a shadow they draw themselves, in pixels: the same on every side, so what fits everywhere.
    /// A shadow is much fainter than what casts it, but that may be glass and not entirely solid.
    public static func seeThroughRim(width: Int, height: Int, alpha: (_ x: Int, _ y: Int) -> UInt8) -> Int {
        guard width >= 8, height >= 8 else { return 0 }
        let solid = max(alpha(width / 2, height / 2), alpha(width / 4, height / 2), alpha(width / 2, height / 4))
        guard solid >= 96 else { return 0 }
        let limit = UInt8(Int(solid) * 3 / 4)
        // The middle one of three lines: an arrow or a gap is only in one.
        func rim(_ length: Int, _ across: Int, _ value: (_ along: Int, _ across: Int) -> UInt8) -> Int {
            [across / 4, across / 2, across * 3 / 4].map { line in (0..<length / 2).first { value($0, line) >= limit } ?? 0 }.sorted()[1]
        }
        let rim = min(rim(width, height) { alpha($0, $1) }, rim(width, height) { alpha(width - 1 - $0, $1) },
                      rim(height, width) { alpha($1, $0) }, rim(height, width) { alpha($1, height - 1 - $0) })
        return rim * 3 < min(width, height) ? rim : 0
    }

    /// Of macOS's own menus, in points.
    public static let menuCornerRadius = 12.0

    /// Whether there is something in the rim of a menu, which is invisible: then the picture isn't of the menu alone. In pixels.
    public static func isRimDrawn(width: Int, height: Int, rim: Int, alpha: (_ x: Int, _ y: Int) -> UInt8) -> Bool {
        guard rim >= 2, rim * 2 < min(width, height) else { return false }
        let middle = rim / 2
        return [(middle, height / 2), (width - 1 - middle, height / 2), (width / 2, middle), (width / 2, height - 1 - middle)].contains { alpha($0.0, $0.1) > 160 }
    }

    /// Never less than nothing, whatever the other side says.
    public static func trimmed(_ frame: CGRect, by margin: CGFloat) -> CGRect {
        guard margin > 0, margin * 2 < min(frame.width, frame.height) else { return frame }
        return frame.insetBy(dx: margin, dy: margin)
    }

    /// Corner radius in pixels, from the alpha values of an image's top row: the clear run before the first solid pixel.
    public static func cornerRadius(topRowAlpha alpha: some Collection<UInt8>) -> Int {
        let clear = alpha.prefix { $0 < 128 }.count
        // A fully clear row means the picture isn't usable, not that the window is round.
        guard clear > 0, clear <= alpha.count / 2 else { return 0 }
        // The arc is nearly flat at the top, so it reaches the first row before its full radius: clear = r - sqrt(r).
        let root = (1 + (1 + 4 * Double(clear)).squareRoot()) / 2
        return Int((root * root).rounded())
    }
}

/// How sharp the pictures in the window list need to be.
public enum ThumbnailSize {
    /// Height for every point of width.
    public static let ratio: CGFloat = 0.625
    private static let widths = [256, 512, 768]

    /// In a few steps, so that moving the slider doesn't ask for new pictures all the time. Counts on a Retina screen.
    public static func pixels(forPoints points: CGFloat) -> Int { widths.first { CGFloat($0) >= points * 2 } ?? widths[widths.count - 1] }

    /// What the agent makes of a width someone asked for.
    public static func limited(_ pixels: Int) -> Int { min(max(pixels, widths[0]), widths[widths.count - 1]) }
}
