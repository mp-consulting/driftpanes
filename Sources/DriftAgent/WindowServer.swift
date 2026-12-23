import AppKit

/// Moves windows forward without Accessibility windows, which don't exist while the login session isn't on the
/// physical screen. Menu bars and the Dock are still there.
enum WindowServer {
    /// Brings an app forward, whichever window it has.
    static func activate(_ pid: pid_t) async {
        NSRunningApplication(processIdentifier: pid)?.activate()
        Accessibility.set(kAXFrontmostAttribute, of: Accessibility.app(pid), to: kCFBooleanTrue)
        // Its menus follow only then.
        for _ in 0..<15 where NSWorkspace.shared.frontmostApplication?.processIdentifier != pid { try? await Task.sleep(for: .milliseconds(60)) }
    }

    static func raise(_ window: WindowTarget) async {
        NSRunningApplication(processIdentifier: window.pid)?.activate()
        await settle(window)
        guard !isFrontmostOfApp(window), !window.title.isEmpty,
              let bar = Accessibility.value(kAXMenuBarAttribute, of: Accessibility.app(window.pid)),
              CFGetTypeID(bar) == AXUIElementGetTypeID() else { return }
        // The Window menu lists windows by title. It's near the end, whatever the language.
        for menu in Accessibility.elements(kAXChildrenAttribute, of: bar as! AXUIElement).dropFirst(2).reversed() {
            let items = Accessibility.elements(kAXChildrenAttribute, of: menu).flatMap { Accessibility.elements(kAXChildrenAttribute, of: $0) }
            if let item = items.last(where: { Accessibility.value(kAXTitleAttribute, of: $0) as? String == window.title }) {
                AXUIElementPerformAction(item, kAXPressAction as CFString)
                return await settle(window)
            }
        }
    }

    /// Stage Manager and the like slide a window in when its app comes forward. Clicks have to wait for that.
    private static func settle(_ window: WindowTarget) async {
        var last: CGRect?
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(60))
            let frame = WindowInfo.frame(of: window.id)
            if frame == last { return }
            last = frame
        }
    }

    static func isFrontmostOfApp(_ window: WindowTarget) -> Bool {
        WindowInfo.onScreen().first { ($0.layer == 0 || $0.id == window.id) && $0.pid == window.pid }?.id == window.id
    }

    /// Brings a minimized window back through its picture in the Dock, or else the way a click on the app's Dock icon does.
    static func restore(_ window: WindowTarget) async {
        let items = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
            .flatMap { Accessibility.elements(kAXChildrenAttribute, of: Accessibility.app($0.processIdentifier)) }
            .flatMap { Accessibility.elements(kAXChildrenAttribute, of: $0) }
        let match = items.first {
            Accessibility.value(kAXSubroleAttribute, of: $0) as? String == kAXMinimizedWindowDockItemSubrole
                && Accessibility.value(kAXTitleAttribute, of: $0) as? String == window.title
        }
        if let match, AXUIElementPerformAction(match, kAXPressAction as CFString) == .success {
        } else if let url = NSRunningApplication(processIdentifier: window.pid)?.bundleURL {
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
        // The Dock's animation.
        for _ in 0..<15 where WindowInfo.onScreen().allSatisfy({ $0.id != window.id }) { try? await Task.sleep(for: .milliseconds(100)) }
    }
}
