import CoreGraphics

/// Turns positions inside a window into global screen points.
///
/// The window frame is frozen from mouse-down to mouse-up. Otherwise, dragging a remote
/// title bar would move the window, which would move the target point, which would move the window.
public struct PointerMapper: Sendable {
    private var anchor: CGRect?

    public init() {}

    public mutating func location(for input: MouseInput, frame: CGRect) -> CGPoint {
        switch input.phase {
        case .down:
            if anchor == nil { anchor = frame }
        case .move:
            anchor = nil
        case .drag, .up:
            break
        }
        let point = Self.point(input.position, in: anchor ?? frame)
        if input.phase == .up { anchor = nil }
        return point
    }

    public static func point(_ position: CGPoint, in frame: CGRect) -> CGPoint {
        CGPoint(x: frame.minX + position.x * frame.width, y: frame.minY + position.y * frame.height)
    }
}

/// `flagsChanged` events don't say whether the key went down or up. This works it out.
public struct ModifierTracker: Sendable {
    private var held: Set<UInt16> = []

    public init() {}

    /// Returns `nil` for keys that aren't held modifiers, such as Caps Lock.
    public mutating func isDown(keyCode: UInt16, flags: CGEventFlags) -> Bool? {
        let flag: CGEventFlags
        switch keyCode {
        case 54, 55: flag = .maskCommand
        case 56, 60: flag = .maskShift
        case 58, 61: flag = .maskAlternate
        case 59, 62: flag = .maskControl
        case 63: flag = .maskSecondaryFn
        default: return nil
        }
        if flags.contains(flag), !held.contains(keyCode) {
            held.insert(keyCode)
            return true
        }
        held.remove(keyCode)
        return false
    }

    public mutating func reset() { held.removeAll() }
}
