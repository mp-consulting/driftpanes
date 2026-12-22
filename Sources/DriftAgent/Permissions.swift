import AppKit
import ApplicationServices

enum Permissions {
    static var canCapture: Bool { CGPreflightScreenCaptureAccess() }
    static var canControl: Bool { AXIsProcessTrusted() }

    /// These show the system prompt the first time, so they only run from the menu.
    static func requestCapture() {
        if !CGRequestScreenCaptureAccess() { openSettings("Privacy_ScreenCapture") }
    }

    static func requestControl() {
        // Literal value of kAXTrustedCheckOptionPrompt, which Swift 6 imports as an unsafe global.
        if !AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) {
            openSettings("Privacy_Accessibility")
        }
    }

    private static func openSettings(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}
