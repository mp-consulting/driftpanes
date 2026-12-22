import AppKit
import DriftCore

/// Finds out which ways of replaying input work in this login session, using a window of its own.
/// Run with `--args -inputTest <report file>`. With `-inputTestWindow <title>` it then resizes, minimizes and restores
/// the first window whose title contains that text: only point it at a scratch document.
/// Sessions that aren't on the physical screen are the tricky ones.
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
            await fileDrags()
            if let title = UserDefaults.standard.string(forKey: "inputTestWindow") { await controlWindow(titled: title) }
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
        window.title = "Driftpanes input test"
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

    private func controlWindow(titled title: String) async {
        NSApp.windows.forEach { $0.orderOut(nil) }
        guard let info = WindowInfo.onScreen().first(where: { $0.layer == 0 && $0.title.contains(title) }) else {
            return lines.append("window: not found")
        }
        let window = WindowTarget(id: info.id, pid: info.pid, title: info.title, isPopup: false)
        let control = RemoteControl()
        func frame() -> CGRect? { WindowInfo.onScreen().first { $0.id == info.id }?.frame }
        lines.append("window: Accessibility shows windows: \(Accessibility.showsWindows(pid: info.pid)), frame \(info.frame)")

        await control.focus(window)
        try? await Task.sleep(for: .milliseconds(300))
        let isOnTop = WindowInfo.onScreen().first { $0.layer == 0 }?.id == info.id
        lines.append("raised: \(isOnTop), reachable: \(RemoteControl.isReachable(window, at: CGPoint(x: info.frame.midX, y: info.frame.midY)))")
        guard isOnTop else { return }

        for change in [CGSize(width: 120, height: 80), CGSize(width: -120, height: -80)] {
            guard let before = frame() else { return lines.append("resize: window is gone") }
            let wanted = CGSize(width: before.width + change.width, height: before.height + change.height)
            await control.resize(window, to: wanted)
            try? await Task.sleep(for: .milliseconds(300))
            lines.append("resize to \(wanted): \(frame().map { "\($0)" } ?? "gone")")
        }

        // Following a drag: 60 sizes a second, out and back.
        if let start = frame() {
            var worst: CGFloat = 0, late = 0
            for step in 1...120 {
                let part = CGFloat(step <= 60 ? step : 120 - step) * 4
                let wanted = CGSize(width: start.width + part, height: start.height + part / 2)
                await control.followResize(window, to: wanted)
                try? await Task.sleep(for: .milliseconds(16))
                let gap = abs((frame()?.width ?? 0) - wanted.width)
                // The first steps include picking the window up.
                if step > 10 {
                    worst = max(worst, gap)
                    if gap > 8 { late += 1 }
                }
            }
            await control.resize(window, to: start.size)
            try? await Task.sleep(for: .milliseconds(200))
            lines.append("followed a resize: at most \(worst) points behind, more than 2 frames late \(late) of 110 times, ended \(start.size) -> \(frame()?.size ?? .zero)")
        }

        await WindowServer.raise(window)
        guard let now = frame() else { return }
        // The yellow button of a standard title bar.
        lines.append("before minimizing, reachable: \(RemoteControl.isReachable(window, at: CGPoint(x: now.minX + 38, y: now.minY + 15)))")
        let position = CGPoint(x: 38 / now.width, y: 15 / now.height)
        for phase in [MouseInput.Phase.move, .down, .up] {
            _ = await control.handle(MouseInput(windowID: info.id, phase: phase, button: 0, position: position, clickCount: 1, modifiers: 0), in: window)
            try? await Task.sleep(for: .milliseconds(80))
        }
        try? await Task.sleep(for: .seconds(2))
        lines.append("minimized by its button: \(frame() == nil)")
        await control.focus(window)
        try? await Task.sleep(for: .seconds(1))
        lines.append("restored: \(frame() != nil), on top: \(WindowInfo.onScreen().first { $0.layer == 0 }?.id == info.id)")
    }

    // MARK: File drags

    /// Takes drops, and starts a drag of `file` when pulled.
    private final class DragView: NSView, NSDraggingSource {
        var dropped: [URL] = []
        var file: URL?
        var ended: NSDragOperation?
        private var isDragging = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { .copy }
        override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            dropped = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            return true
        }
        override func mouseDragged(with event: NSEvent) {
            guard !isDragging, let file else { return }
            isDragging = true
            let item = NSDraggingItem(pasteboardWriter: file as NSURL)
            item.setDraggingFrame(NSRect(x: 0, y: 0, width: 32, height: 32), contents: NSWorkspace.shared.icon(forFile: file.path))
            beginDraggingSession(with: [item], event: event, source: self)
        }
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) { ended = operation }
    }

    private func fileDrags() async {
        let file = URL.temporaryDirectory.appending(path: "Driftpanes input test.txt")
        try? Data("test".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        NSApp.windows.forEach { $0.orderOut(nil) }
        let view = DragView()
        view.registerForDraggedTypes([.fileURL])
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.level = .floating
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        defer { window.close() }
        try? await Task.sleep(for: .milliseconds(500))
        let center = CGPoint(x: window.frame.midX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - window.frame.midY)
        let control = RemoteControl()

        let isAccepted = await FileDrop.drop([file], at: center) { control.mouse($0, at: $1) }
        lines.append("file drop: accepted \(isAccepted), received \(view.dropped.map(\.lastPathComponent))")

        view.file = file
        let pasteboard = NSPasteboard(name: .drag)
        let before = pasteboard.changeCount
        control.mouse(.move, at: center)
        control.mouse(.down, at: center)
        for step in 1...8 {
            try? await Task.sleep(for: .milliseconds(30))
            control.mouse(.drag, at: CGPoint(x: center.x + CGFloat(step * 4), y: center.y))
        }
        try? await Task.sleep(for: .milliseconds(200))
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        lines.append("file drag: noticed \(pasteboard.changeCount != before), files \(urls.map(\.lastPathComponent))")
        view.unregisterDraggedTypes()
        control.cancelDrag(at: center)
        for _ in 0..<100 where view.ended == nil { try? await Task.sleep(for: .milliseconds(20)) }
        lines.append("file drag cancelled: \(view.ended.map { $0 == [] } ?? false)")
    }
}
