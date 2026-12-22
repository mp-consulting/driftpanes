import AppKit

/// Finds out which ways of replaying input work in this login session, using a window of its own.
/// Run with `--args -inputTest <report file>`. Sessions that aren't on the physical screen are the tricky ones.
final class InputTest: NSObject, NSApplicationDelegate {
    private final class Target: NSView {
        var received: [String] = []
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { received.append("click") }
        override func keyDown(with event: NSEvent) { received.append("key") }
    }

    private let report: URL
    private var lines: [String] = []

    init(report: URL) { self.report = report }

    static func run(report: URL) {
        let test = InputTest(report: report)
        let app = NSApplication.shared
        app.delegate = test
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(test) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            await run()
            try? lines.joined(separator: "\n").appending("\n").write(to: report, atomically: true, encoding: .utf8)
            NSApp.terminate(nil)
        }
    }

    private func run() async {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        lines.append("on physical screen: \(session["kCGSSessionOnConsoleKey"] ?? "unknown")")
        lines.append("screens: \(NSScreen.screens.map(\.frame)), accessibility allowed: \(AXIsProcessTrusted()), posting allowed: \(CGPreflightPostEventAccess())")

        let view = Target()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 160), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Driftpane input test"
        window.contentView = view
        window.level = .floating
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        NSApp.activate(ignoringOtherApps: true)
        try? await Task.sleep(for: .seconds(1))
        lines.append("active: \(NSApp.isActive), key window: \(window.isKeyWindow), frontmost: \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none")")

        let center = CGPoint(x: window.frame.midX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - window.frame.midY)
        let sources: [(String, CGEventSource?)] = [
            ("hid", CGEventSource(stateID: .hidSystemState)), ("combined", CGEventSource(stateID: .combinedSessionState)),
            ("private", CGEventSource(stateID: .privateState)), ("none", nil),
        ]
        let me = ProcessInfo.processInfo.processIdentifier
        let routes: [(String, (CGEvent) -> Void)] = [
            ("hidTap", { $0.post(tap: .cghidEventTap) }), ("sessionTap", { $0.post(tap: .cgSessionEventTap) }),
            ("annotatedTap", { $0.post(tap: .cgAnnotatedSessionEventTap) }), ("toProcess", { $0.postToPid(me) }),
        ]
        for (sourceName, source) in sources {
            for (routeName, post) in routes {
                view.received = []
                for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
                    CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: center, mouseButton: .left).map(post)
                    try? await Task.sleep(for: .milliseconds(30))
                }
                for isDown in [true, false] {
                    CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: isDown).map(post)
                    try? await Task.sleep(for: .milliseconds(30))
                }
                try? await Task.sleep(for: .milliseconds(250))
                let pointer = CGEvent(source: nil)?.location ?? .zero
                lines.append("\(sourceName)/\(routeName): \(view.received) pointer moved: \(hypot(pointer.x - center.x, pointer.y - center.y) < 2)")
                CGWarpMouseCursorPosition(.zero)
            }
        }
    }
}
