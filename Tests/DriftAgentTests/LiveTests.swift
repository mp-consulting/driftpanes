import AppKit
import ApplicationServices
import DriftCore
import Testing
@testable import DriftAgent

/// Read-only checks against the real system. Need Accessibility for the terminal: `DRIFTPANES_LIVE=1 swift test`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["DRIFTPANES_LIVE"] == "1" && AXIsProcessTrusted()))
struct LiveTests {
    private var finder: pid_t {
        get throws { try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first).processIdentifier }
    }

    @Test func readsFinderMenus() async throws {
        let menus = await MenuBridge.read(pid: try finder)
        #expect(menus.count >= 6)
        let items = menus.flatMap { $0.children ?? [] }
        #expect(items.count > 50)
        #expect(items.contains { $0.shortcut == "n" && $0.shortcutModifiers == NSEvent.ModifierFlags.command.rawValue })
        #expect(items.contains { $0.children?.isEmpty == false })
    }

    /// A stale path must never press a different item.
    @Test func refusesAMenuItemWhoseTitleChanged() async throws {
        #expect(await !MenuBridge.perform(pid: try finder, path: [1, 0], title: "Not a Finder menu item"))
        #expect(await !MenuBridge.perform(pid: try finder, path: [1, 9999], title: ""))
    }

    @Test func listsWindowsWithTheirFrames() throws {
        let windows = WindowInfo.onScreen()
        let normal = try #require(windows.first { $0.layer == 0 && $0.frame.width > 100 })
        #expect(WindowInfo.frame(of: normal.id)?.size == normal.frame.size)
    }
}

struct AppLibraryTests {
    /// Every Mac has these. Safari is a hidden link in /Applications.
    @Test(arguments: ["com.apple.Safari", "com.apple.finder", "com.apple.TextEdit"])
    func finds(id: String) async throws {
        let library = await AppLibrary.load()
        #expect(library.apps.count { $0.id == id } == 1)
        #expect(FileManager.default.fileExists(atPath: try #require(library.locations[id]).path))
    }

    @Test func leavesOutWhatHasNoWindows() async {
        let library = await AppLibrary.load()
        #expect(library.apps.allSatisfy { !$0.name.isEmpty && !$0.name.hasPrefix(".") })
    }
}
