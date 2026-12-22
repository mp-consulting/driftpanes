import CoreGraphics
import DriftCore
import Testing

struct WindowButtonsTests {
    private typealias Color = WindowButtons.Color
    private let red = Color(red: 255, green: 95, blue: 87), yellow = Color(red: 254, green: 188, blue: 46), green = Color(red: 40, green: 200, blue: 64)
    private let white = Color(red: 250, green: 250, blue: 250), gray = Color(red: 200, green: 200, blue: 200)

    private func picture(_ colors: [Color]) -> (CGPoint) -> Color? {
        { point in
            for (index, color) in colors.enumerated() where hypot(point.x - 25 - Double(index) * 23, point.y - 26) <= 7 { return color }
            return white
        }
    }

    @Test func findsTheRedAndYellowButtons() {
        let lights = picture([red, yellow, green])
        #expect(WindowButtons.button(at: CGPoint(x: 48, y: 26), color: lights) == .minimize)
        #expect(WindowButtons.button(at: CGPoint(x: 52, y: 30), color: lights) == .minimize)
        #expect(WindowButtons.button(at: CGPoint(x: 25, y: 26), color: lights) == .close)
        #expect(WindowButtons.button(at: CGPoint(x: 21, y: 22), color: lights) == .close)
        for other in [CGPoint(x: 71, y: 26), CGPoint(x: 48, y: 40), CGPoint(x: 400, y: 26)] {
            #expect(WindowButtons.button(at: other, color: lights) == nil)
        }
    }

    @Test func ignoresOtherYellowThings() {
        // Inactive window, a lone yellow icon, and a yellow area.
        #expect(WindowButtons.button(at: CGPoint(x: 48, y: 26), color: picture([gray, gray, gray])) == nil)
        #expect(WindowButtons.button(at: CGPoint(x: 48, y: 26), color: picture([white, yellow, white])) == nil)
        #expect(WindowButtons.button(at: CGPoint(x: 48, y: 26)) { _ in yellow } == nil)
    }
}
