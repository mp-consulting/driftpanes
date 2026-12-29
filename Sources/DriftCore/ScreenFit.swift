import CoreGraphics
import Foundation

/// A size a display can have, in points and in pixels.
public struct ScreenMode: Sendable, Equatable {
    public var size: CGSize
    public var pixels: CGSize
    public var refreshRate: Double

    public init(size: CGSize, pixels: CGSize, refreshRate: Double = 60) { (self.size, self.pixels, self.refreshRate) = (size, pixels, refreshRate) }

    /// The one that comes closest to `screen`: its shape first, then its size, then the sharpest. `nil` if none has about that shape.
    public static func best(for screen: CGSize, among modes: [ScreenMode]) -> Int? {
        guard isPossible(screen) else { return nil }
        func shape(_ mode: ScreenMode) -> Double { abs(log(mode.size.width / mode.size.height * screen.height / screen.width)) }
        func distance(_ mode: ScreenMode) -> Double {
            let factor = log(mode.size.width / screen.width)
            // Too small leaves no room for windows. Too big is only harder to read.
            return factor < 0 ? -factor * 3 : factor
        }
        let near = modes.indices.filter { isPossible(modes[$0].size) && shape(modes[$0]) < 0.15 }
        return near.min { first, second in
            func key(_ index: Int) -> [Double] {
                let mode = modes[index]
                return [(shape(mode) / 0.03).rounded(.down), (distance(mode) * 50).rounded(), -mode.pixels.width, -mode.refreshRate]
            }
            return key(first).lexicographicallyPrecedes(key(second))
        }
    }

    /// What a display made for a client may be: whole points within what a real one has, and twice the pixels only while that
    /// stays a picture a Mac can hold. `nil` for anything else a client may send.
    public static func roomy(_ size: CGSize, isSharp: Bool) -> (size: CGSize, isSharp: Bool)? {
        guard (640...8192).contains(size.width), (480...8192).contains(size.height) else { return nil }
        let whole = CGSize(width: size.width.rounded(), height: size.height.rounded())
        return (whole, isSharp && whole.width * whole.height * 4 <= 64_000_000)
    }

    public static func isPossible(_ size: CGSize) -> Bool { (300...20_000).contains(size.width) && (300...20_000).contains(size.height) }
}

/// What a window shows of a screen wider than its own.
public enum ScreenPart: String, CaseIterable, Sendable {
    case all, left, center, right

    /// As high as the screen, in the shape of `other`. A screen that isn't much wider is shown whole.
    public func area(of screen: CGSize, for other: CGSize) -> CGRect {
        let whole = CGRect(origin: .zero, size: screen)
        guard self != .all, Self.isWide(screen, for: other) else { return whole }
        let width = (screen.height * other.width / other.height).rounded()
        let x = switch self {
        case .all, .left: 0.0
        case .center: ((screen.width - width) / 2).rounded()
        case .right: screen.width - width
        }
        return CGRect(x: x, y: 0, width: width, height: screen.height)
    }

    public static func isWide(_ screen: CGSize, for other: CGSize) -> Bool {
        ScreenMode.isPossible(screen) && ScreenMode.isPossible(other) && screen.width / screen.height > other.width / other.height * 1.2
    }
}
