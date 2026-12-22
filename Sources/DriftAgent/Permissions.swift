import AppKit
import ApplicationServices

enum Permissions {
    static var canCapture: Bool { CGPreflightScreenCaptureAccess() }
    /// Accessibility can be granted in a limited form, for certain apps only. `AXIsProcessTrusted` is true then,
    /// but macOS drops replayed input without an error. Being allowed to post events tells full access apart.
    static var canControl: Bool { AXIsProcessTrusted() && CGPreflightPostEventAccess() }
    static var isControlLimited: Bool { AXIsProcessTrusted() && !CGPreflightPostEventAccess() }

    /// These show the system prompt the first time, so they only run from the menu.
    static func requestCapture() {
        if !CGRequestScreenCaptureAccess() { openSettings("Privacy_ScreenCapture") }
    }

    static func requestControl() {
        // Literal value of kAXTrustedCheckOptionPrompt, which Swift 6 imports as an unsafe global.
        let isTrusted = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        let canPost = CGRequestPostEventAccess()
        if !isTrusted || !canPost {
            openSettings("Privacy_Accessibility")
        }
    }

    private static func openSettings(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}
