import CoreGraphics
import ScreenCaptureKit
import Testing
@testable import DriftAgent

struct CaptureBackgroundTests {
    /// A stream keeps only a copy of its configuration.
    @Test func aCopyHasItsColorAfterTheOriginalIsGone() {
        weak var color: CGColor?
        var copy: SCStreamConfiguration?
        autoreleasepool {
            let configuration = SCStreamConfiguration()
            autoreleasepool {
                let mine = CGColor(red: 0.5, green: 0.2, blue: 0.3, alpha: 1)
                color = mine
                configuration.setBackground(mine)
            }
            copy = configuration.copy() as? SCStreamConfiguration
        }
        #expect(color != nil)
        // Reading a color that is gone would crash all tests.
        guard color != nil else { return }
        #expect(copy?.backgroundColor.components == [0.5, 0.2, 0.3, 1])
        #expect((copy?.copy() as? SCStreamConfiguration)?.backgroundColor.components == [0.5, 0.2, 0.3, 1])
    }
}
