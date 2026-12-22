import CoreGraphics

public enum WindowButton: Sendable { case close, minimize }

/// Finds a window's red and yellow buttons in its picture, which is all the client has of them.
public enum WindowButtons {
    public struct Color: Sendable {
        public var red, green, blue: UInt8

        public init(red: UInt8, green: UInt8, blue: UInt8) { (self.red, self.green, self.blue) = (red, green, blue) }

        // Wide ranges: video blurs colors.
        var isRed: Bool { red > 190 && green < 135 && blue < 135 }
        var isYellow: Bool { red > 190 && (120...220).contains(green) && blue < 130 }
        var isGreen: Bool { green > 140 && red < 130 && blue < 140 }
    }

    /// The button at `point`, from the window's top left: a round spot of its color, in a row of red, yellow and green.
    /// `color` gives the picture's color at a place, or `nil` outside.
    public static func button(at point: CGPoint, color: (CGPoint) -> Color?) -> WindowButton? {
        guard (0..<130).contains(point.x), (0..<70).contains(point.y) else { return nil }
        // A neighbor is 20 to 23 points away, depending on the version of macOS.
        func spot(_ matches: (Color) -> Bool) -> CGPoint? {
            let reach = stride(from: -14.0, through: 14, by: 1)
            let points = reach.flatMap { y in reach.map { CGPoint(x: point.x + $0, y: point.y + y) } }.filter { color($0).map(matches) == true }
            // 12 to 16 points across, less the sign in it while the pointer is there.
            guard (50...230).contains(points.count) else { return nil }
            let center = CGPoint(x: points.map(\.x).reduce(0, +) / Double(points.count), y: points.map(\.y).reduce(0, +) / Double(points.count))
            return hypot(center.x - point.x, center.y - point.y) <= 8 ? center : nil
        }
        func has(_ matches: (Color) -> Bool, from center: CGPoint, _ distances: ClosedRange<Double>) -> Bool {
            stride(from: distances.lowerBound, through: distances.upperBound, by: 1).contains { x in
                [-4.0, 0, 4].contains { color(CGPoint(x: center.x + x, y: center.y + $0)).map(matches) == true }
            }
        }
        if let center = spot(\.isYellow), has(\.isRed, from: center, -27 ... -16), has(\.isGreen, from: center, 16...27) { return .minimize }
        if let center = spot(\.isRed), has(\.isYellow, from: center, 16...27), has(\.isGreen, from: center, 36...50) { return .close }
        return nil
    }
}
