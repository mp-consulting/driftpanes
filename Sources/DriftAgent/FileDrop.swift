import AppKit
import DriftCore

/// Drops files on whatever is at a point, as a real drag: an invisible panel under the pointer starts it,
/// steps aside, and the replayed mouse carries it out. The app there sees an ordinary drop.
final class FileDrop: NSObject, NSDraggingSource {
    private final class SourceView: NSView {
        var onPress: ((NSEvent) -> Void)?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { onPress?(event) }
    }

    private var session: NSDraggingSession?
    private var result: NSDragOperation?

    /// `mouse` replays the left button at a global point. Returns false if nothing accepted the files.
    static func drop(_ files: [URL], at point: CGPoint, mouse: (MouseInput.Phase, CGPoint) -> Void) async -> Bool {
        // Nothing was taken the first time, so trying again can't drop twice.
        for _ in 0..<2 where await FileDrop().perform(files, at: point, mouse: mouse) { return true }
        return false
    }

    private func perform(_ files: [URL], at point: CGPoint, mouse: (MouseInput.Phase, CGPoint) -> Void) async -> Bool {
        let height = NSScreen.screens.first?.frame.maxY ?? 0
        let panel = NSPanel(contentRect: CGRect(x: point.x - 20, y: height - point.y - 20, width: 40, height: 40),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .popUpMenu
        panel.isOpaque = false
        // Fully clear windows don't get clicks.
        panel.backgroundColor = NSColor(white: 0.5, alpha: 0.02)
        panel.hasShadow = false
        let view = SourceView()
        panel.contentView = view
        defer { panel.close() }
        view.onPress = { [unowned self, unowned view] event in
            let items = files.map { file in
                let item = NSDraggingItem(pasteboardWriter: file as NSURL)
                item.setDraggingFrame(NSRect(x: 4, y: 4, width: 32, height: 32), contents: NSWorkspace.shared.icon(forFile: file.path))
                return item
            }
            session = view.beginDraggingSession(with: items, event: event, source: self)
            session?.animatesToStartingPositionsOnCancelOrFail = false
        }
        panel.orderFrontRegardless()
        try? await Task.sleep(for: .milliseconds(80))
        mouse(.move, point)
        mouse(.down, point)
        for _ in 0..<50 where session == nil { try? await Task.sleep(for: .milliseconds(20)) }
        guard session != nil else {
            mouse(.up, point)
            return false
        }
        panel.ignoresMouseEvents = true
        // Apps decide while the pointer moves over them, and web views need a moment.
        for step in 0..<12 {
            mouse(.drag, CGPoint(x: point.x + (step.isMultiple(of: 2) ? 3 : 0), y: point.y))
            try? await Task.sleep(for: .milliseconds(40))
        }
        mouse(.drag, point)
        try? await Task.sleep(for: .milliseconds(60))
        mouse(.up, point)
        for _ in 0..<150 where result == nil { try? await Task.sleep(for: .milliseconds(20)) }
        return result.map { $0 != [] } ?? false
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) { result = operation }
}
