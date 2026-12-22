import AppKit
import ApplicationServices

enum Permissions {
    static var canCapture: Bool { CGPreflightScreenCaptureAccess() }
    /// Accessibility can be granted in a limited form, for certain apps only. `AXIsProcessTrusted` is true then,
    /// but macOS drops replayed input without an error. Being allowed to post events tells full access apart.
    static var canControl: Bool { AXIsProcessTrusted() && CGPreflightPostEventAccess() }
    static var isControlLimited: Bool { AXIsProcessTrusted() && !CGPreflightPostEventAccess() }

    /// Whether this login session shows the lock screen. The key isn't documented, but has been there for many versions.
    static var isLocked: Bool { session["CGSSessionScreenIsLocked"] as? Bool == true }
    static var lockedSince: Date? { isLocked ? (session["CGSSessionScreenLockedTime"] as? Double).map(Date.init(timeIntervalSince1970:)) : nil }
    /// False while the displays show another user's session.
    static var isOnScreen: Bool { session["kCGSSessionOnConsoleKey"] as? Bool != false }
    private static var session: [String: Any] { CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:] }

    /// These show the system prompt the first time, so they only run from the menu and the settings.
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

    private static let foldersKey = "foldersAllowed"
    /// What the last try gave: macOS can't be asked about these folders without a prompt.
    static var canReadFolders: Bool { UserDefaults.standard.bool(forKey: foldersKey) }

    /// Files dragged out of these folders are read by the agent. Opening each one brings up macOS's question, which waits for the answer.
    static func requestFolders() async {
        let isAllowed = await openFolders()
        UserDefaults.standard.set(isAllowed, forKey: foldersKey)
        if !isAllowed { openSettings("Privacy_FilesAndFolders") }
    }

    @concurrent private nonisolated static func openFolders() async -> Bool {
        // Every one gets its question, also after a no.
        [URL.desktopDirectory, .documentsDirectory, .downloadsDirectory].map { folder in
            (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) != nil
        }.allSatisfy { $0 }
    }

    private static func openSettings(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}
