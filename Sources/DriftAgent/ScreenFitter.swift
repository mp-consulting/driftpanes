import CoreGraphics
import DriftCore

/// Gives a display of this Mac another size while a client looks at it.
final class ScreenFitter {
    static let shared = ScreenFitter()
    private var original: [CGDirectDisplayID: CGDisplayMode] = [:]

    /// `nil` brings back the size it had. False if there is no size like it.
    func fit(_ display: CGDirectDisplayID, to size: CGSize?) -> Bool {
        guard let size else {
            guard let mode = original.removeValue(forKey: display) else { return true }
            return set(mode, on: display)
        }
        // Sharp modes are only in the list with this.
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let modes = (CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode] ?? []).filter { $0.isUsableForDesktopGUI() }
        let sizes = modes.map { ScreenMode(size: CGSize(width: $0.width, height: $0.height), pixels: CGSize(width: $0.pixelWidth, height: $0.pixelHeight), refreshRate: $0.refreshRate) }
        guard let current = CGDisplayCopyDisplayMode(display), let index = ScreenMode.best(for: size, among: sizes) else { return false }
        if (modes[index].width, modes[index].height) == (current.width, current.height) { return true }
        guard set(modes[index], on: display) else { return false }
        if original[display] == nil { original[display] = current }
        return true
    }

    /// Only as long as this app runs: macOS takes it back even after a crash.
    private func set(_ mode: CGDisplayMode, on display: CGDirectDisplayID) -> Bool {
        var change: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&change) == .success else { return false }
        guard CGConfigureDisplayWithDisplayMode(change, display, mode, nil) == .success else {
            CGCancelDisplayConfiguration(change)
            return false
        }
        return CGCompleteDisplayConfiguration(change, .forAppOnly) == .success
    }
}
