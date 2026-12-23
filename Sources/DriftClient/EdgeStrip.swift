import AppKit
import DriftCore

/// Something of another Mac that slides out at an edge of this Mac's screen: its menu bar or its Dock.
protocol EdgeStrip: AnyObject {
    /// Everything that counts as being on it.
    var frames: [CGRect] { get }
    /// How much room it takes from the next one.
    var thickness: CGFloat { get }
    /// Something of it is open, so it stays.
    var isInUse: Bool { get }
    func owns(_ window: NSWindow?) -> Bool
    func slideOut(at place: EdgePlace)
    func slideIn()
    func pointerMoved(to point: CGPoint)
}

extension EdgeStrip {
    func pointerMoved(to point: CGPoint) {}
}

enum StripProblem: Equatable { case locked, stalled }

/// `depth` is how far from the `side` of the screen it begins.
struct EdgePlace {
    var screen: NSScreen
    var side: NSRectEdge
    var pointer: CGPoint
    var depth: CGFloat
}

extension ConnectionColor {
    /// Darker than the badge, or white text on orange or teal couldn't be read.
    var stripColor: NSColor { nsColor.usingColorSpace(.sRGB)?.blended(withFraction: 0.42, of: .black) ?? nsColor }
}

/// Takes clicks and keys without bringing this app forward: whoever only looks at the clock there stays where they are.
final class StripPanel: NSPanel {
    private let takesKeys: Bool

    init(level: Int, takesKeys: Bool) {
        self.takesKeys = takesKeys
        super.init(contentRect: CGRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.level = NSWindow.Level(rawValue: level)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { takesKeys }
    override var canBecomeMain: Bool { false }
    /// It comes from behind the menu bar, where macOS wouldn't leave it.
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
}

/// Watches for the pointer at one edge of the screen, and lets out the strips of all Macs that have one there.
final class StripEdge {
    /// Where the strips begin, whether the pointer rests at the edge, and whether it's still where it should keep them out.
    typealias Look = @MainActor (_ pointer: CGPoint, _ screen: NSScreen) -> (place: EdgePlace, touches: Bool, isInside: Bool)

    private let find: Look
    private let strips: () -> [any EdgeStrip]
    private var reveal = EdgeReveal()
    private var watch: Task<Void, Never>?
    private var monitors: [Any] = []

    init(_ find: @escaping Look, strips: @escaping () -> [any EdgeStrip]) {
        self.find = find
        self.strips = strips
    }

    /// Under the menu bar.
    static func top(_ pointer: CGPoint, _ screen: NSScreen) -> (place: EdgePlace, touches: Bool, isInside: Bool) {
        // An app that fills the screen has the menu bar come and go.
        let top = min(screen.visibleFrame.maxY, screen.frame.maxY - max(NSStatusBar.system.thickness, screen.safeAreaInsets.top))
        return (EdgePlace(screen: screen, side: .maxY, pointer: pointer, depth: screen.frame.maxY - top), pointer.y >= screen.frame.maxY - 2, pointer.y >= top)
    }

    /// Next to this Mac's own Dock, on whichever side it is.
    static func dock(_ pointer: CGPoint, _ screen: NSScreen) -> (place: EdgePlace, touches: Bool, isInside: Bool) {
        let side: NSRectEdge = switch UserDefaults(suiteName: "com.apple.dock")?.string(forKey: "orientation") {
        case "left": .minX
        case "right": .maxX
        default: .minY
        }
        let touches = DockStripRules.touches(pointer, side: side, screen: screen.frame)
        return (EdgePlace(screen: screen, side: side, pointer: pointer, depth: DockPlace.depth(on: side, screen: screen.frame, usable: screen.visibleFrame)), touches, touches)
    }

    /// Over the menu bar and the Dock no app hears of the pointer, so this asks where it is.
    var isOn = false {
        didSet {
            guard isOn != oldValue else { return }
            watch?.cancel()
            guard isOn else { return putAway() }
            watch = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    look()
                    try? await Task.sleep(for: .milliseconds(reveal.isOut ? 40 : 100), tolerance: .milliseconds(20))
                }
            }
        }
    }

    private func look() {
        let pointer = NSEvent.mouseLocation, shown = strips()
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }) else { return }
        var (place, touches, isInside) = find(pointer, screen)
        let wasOut = reveal.isOut, isPressed = NSEvent.pressedMouseButtons != 0
        reveal.update(at: ProcessInfo.processInfo.systemUptime, touchesEdge: touches,
                      isInside: isInside || shown.contains { $0.frames.contains { $0.contains(pointer) } },
                      isPressed: isPressed, holds: shown.contains(where: \.isInUse) || wasOut && isPressed)
        guard reveal.isOut != wasOut else {
            if wasOut { shown.forEach { $0.pointerMoved(to: pointer) } }
            return
        }
        guard reveal.isOut else { return putAway() }
        for strip in shown {
            strip.slideOut(at: place)
            place.depth += strip.thickness
        }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in MainActor.assumeIsolated { self?.dismiss() } },
            NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
                MainActor.assumeIsolated {
                    if let self, !self.strips().contains(where: { $0.owns(event.window) }) { self.dismiss() }
                }
                return event
            },
        ].compactMap(\.self)
    }

    /// Something else was clicked, or what they were out for is done. They come back once the pointer has been away.
    func dismiss() {
        reveal.putAway()
        putAway()
    }

    private func putAway() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        strips().forEach { $0.slideIn() }
        if reveal.isOut { reveal.putAway() }
    }
}
