import CoreGraphics
import os
import ScreenCaptureKit

nonisolated extension SCStreamConfiguration {
    /// `backgroundColor` doesn't retain its color, and neither do the copies that ScreenCaptureKit makes and keeps for as long as a
    /// stream runs. Once the color is gone, the agent crashes. So every color used stays for good: there are only a few.
    func setBackground(_ color: CGColor) {
        backgroundColor = Self.backgrounds.withLockUnchecked { $0.insert(color).memberAfterInsert }
    }

    private static let backgrounds = OSAllocatedUnfairLock(uncheckedState: Set<CGColor>())
}
