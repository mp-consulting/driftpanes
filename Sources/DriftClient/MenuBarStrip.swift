import AppKit
import DriftCore

/// The Apple menu of the other Mac. The logo needs no video.
private final class AppleButton: NSImageView {
    var press: (MouseInput.Phase) -> Void = { _ in }

    init() {
        super.init(frame: .zero)
        image = NSImage(systemSymbolName: "apple.logo", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 14, weight: .semibold))
        contentTintColor = .white
        imageAlignment = .alignCenter
        wantsLayer = true
        layer?.cornerRadius = 5
        setAccessibilityElement(true)
        setAccessibilityRole(.menuButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used from a nib") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        isHighlighted = true
        press(.down)
    }
    override func mouseUp(with event: NSEvent) { press(.up) }
    override func accessibilityPerformPress() -> Bool {
        press(.down)
        press(.up)
        return true
    }

    override var isHighlighted: Bool {
        didSet { layer?.backgroundColor = isHighlighted ? NSColor.white.withAlphaComponent(0.28).cgColor : nil }
    }
}

/// The other Mac's menu bar icons and Apple menu, in a strip that slides out under this Mac's menu bar. The apps' menus are in there already.
final class MenuBarStrip: EdgeStrip {
    typealias Problem = StripProblem

    private let panel = StripPanel(level: Int(CGWindowLevelForKey(.mainMenuWindow)) - 1, takesKeys: true)
    private let back = NSView()
    private let apple = AppleButton()
    private let title = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let icons: RemoteView
    private let files: FileTransfers
    private let send: (ClientMessage) -> Void
    private var popups: [UInt32: (popup: Popup, window: StripPanel, view: RemoteView)] = [:]
    private var place: (screen: NSScreen, x: CGFloat, top: CGFloat)?
    private var stop: Task<Void, Never>?
    private var isStarted = false
    /// The picture is from now, not from the last time it was out.
    private var isFresh = false { didSet { icons.alphaValue = isFresh ? 1 : 0.45 } }
    /// The outer one is for not known yet, the inner one for no menu bar there right now.
    private var size: CGSize?? { didSet { if size != oldValue { layOut() } } }
    private var lastSize = CGSize(width: 260, height: 30)

    private(set) var isOut = false
    var problem: Problem? { didSet { if problem != oldValue { layOut() } } }
    var hasMenus: Bool { !popups.isEmpty }
    /// Also while something may still open that was chosen from a menu: it hangs from here too.
    var isInUse: Bool { hasMenus || menuClosedAt.map { $0.duration(to: .now) < .seconds(1.5) } ?? false }
    /// Whoever chose something there waits for its window.
    var awaitsWindow: Bool { menuClosedAt.map { $0.duration(to: .now) < .seconds(5) } ?? false }
    private var menuClosedAt: ContinuousClock.Instant?

    /// How long the video goes on after it slid in. Starting it takes seconds on a busy Mac.
    private static let afterglow = Duration.seconds(30)

    init(files: FileTransfers, send: @escaping (ClientMessage) -> Void) {
        self.files = files
        self.send = send
        icons = RemoteView(windowID: RemoteWindow.menuBarID, isPopup: true, isInMenuBar: true, scale: 1, files: files, send: send)
        back.wantsLayer = true
        back.layer?.cornerRadius = 10
        back.layer?.cornerCurve = .continuous
        // The corners at the bottom.
        back.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        for label in [title, status] {
            label.textColor = .white
            label.lineBreakMode = .byTruncatingTail
        }
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        status.font = .systemFont(ofSize: 12)
        icons.setCornerRadius(6)
        [apple, title, status, icons].forEach(back.addSubview)
        panel.contentView = back
        apple.press = { [weak self] phase in
            guard let self, problem == nil else { return }
            send(.mouse(MouseInput(windowID: RemoteWindow.appleMenuID, phase: phase, button: 0, position: CGPoint(x: 0.5, y: 0.5), clickCount: 1, modifiers: 0)))
            if phase == .up, popups.isEmpty { highlightUntilOpen() }
        }
    }

    private func highlightUntilOpen() {
        Task {
            try? await Task.sleep(for: .seconds(1))
            apple.isHighlighted = popups.values.contains { $0.popup.parentID == RemoteWindow.appleMenuID }
        }
    }

    private var look: (name: String, color: ConnectionColor)?

    func use(name: String, color: ConnectionColor) {
        guard look?.name != name || look?.color != color else { return }
        look = (name, color)
        title.stringValue = name
        back.layer?.backgroundColor = color.stripColor.cgColor
        apple.setAccessibilityLabel("Apple menu of \(name)")
        panel.setAccessibilityLabel("Menu bar of \(name)")
        layOut()
    }

    // MARK: Sliding

    /// Everything that counts as being on it.
    var frames: [CGRect] { isOut ? [panel.frame.insetBy(dx: -14, dy: -14)] + popups.values.map { $0.window.frame.insetBy(dx: -6, dy: -6) } : [] }
    func owns(_ window: NSWindow?) -> Bool { window === panel || popups.values.contains { $0.window === window } }
    var thickness: CGFloat { lastSize.height + 4 }

    func slideOut(at place: EdgePlace) { slideOut(on: place.screen, x: place.pointer.x, top: place.screen.frame.maxY - place.depth) }

    /// `x` is where the pointer is, `top` the lower edge of the menu bar.
    func slideOut(on screen: NSScreen, x: CGFloat, top: CGFloat) {
        place = (screen, x, top)
        stop?.cancel()
        if !isStarted {
            (isStarted, isFresh) = (true, false)
            send(.startStream(windowID: RemoteWindow.menuBarID))
        }
        isOut = true
        layOut()
        let end = panel.frame
        let isStill = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !isStill { panel.setFrameOrigin(CGPoint(x: end.minX, y: end.minY + end.height)) }
        panel.alphaValue = isStill ? 0 : 1
        panel.orderFrontRegardless()
        animate(.easeOut) { panel in
            panel.setFrame(end, display: true)
            panel.alphaValue = 1
        } completion: { [weak self] in
            // Its size may have come meanwhile, and the animation went on to the old one.
            if let self, isOut { layOut() }
        }
    }

    func slideIn() {
        guard isOut else { return }
        isOut = false
        if hasMenus { send(.closeMenus) }
        if panel.isKeyWindow || icons.isMouseDown { icons.releaseInput() }
        apple.isHighlighted = false
        let isStill = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        animate(.easeIn) { panel in
            if isStill { panel.alphaValue = 0 } else { panel.setFrameOrigin(CGPoint(x: panel.frame.minX, y: panel.frame.minY + panel.frame.height)) }
        } completion: { [weak self] in
            if let self, !isOut { panel.orderOut(nil) }
        }
        stop = Task { [weak self] in
            try? await Task.sleep(for: Self.afterglow)
            guard !Task.isCancelled, let self else { return }
            isStarted = false
            send(.stopStream(windowID: RemoteWindow.menuBarID))
        }
    }

    private func animate(_ timing: CAMediaTimingFunctionName, _ change: (NSPanel) -> Void, completion: @escaping @MainActor @Sendable () -> Void = {}) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(name: timing)
            change(panel.animator())
        } completionHandler: {
            MainActor.assumeIsolated { completion() }
        }
    }

    func close() {
        stop?.cancel()
        if isStarted { send(.stopStream(windowID: RemoteWindow.menuBarID)) }
        (isOut, isStarted) = (false, false)
        popups.values.forEach { $0.window.close() }
        popups = [:]
        panel.close()
    }

    // MARK: Layout

    private var message: String? {
        switch problem {
        case .locked: "Locked"
        case .stalled: "Not answering"
        case nil:
            switch size {
            case nil: "Loading…"
            case .some(nil): "No menu bar there right now"
            default: isFresh || !icons.isEmpty ? nil : "Loading…"
            }
        }
    }

    private func layOut() {
        if case .some(.some(let size)) = size { lastSize = size }
        let height = lastSize.height
        let screen = place?.screen.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let name = min(ceil(title.width(of: title.stringValue)), 180)
        let start = 4 + 34 + 4 + name + 10
        // Full size, unless this screen is too narrow for that.
        let scale = min(1, (screen.width - 16 - start - 4) / max(lastSize.width, 1))
        let message = message
        let width = message == nil ? lastSize.width * scale : ceil(status.width(of: message ?? "")) + 10
        let total = CGSize(width: start + width + 4, height: height + 4)
        apple.frame = CGRect(x: 4, y: 4 + (height - 24) / 2, width: 34, height: 24)
        title.frame = CGRect(x: 42, y: 4 + (height - title.intrinsicContentSize.height) / 2, width: name, height: title.intrinsicContentSize.height)
        status.stringValue = message ?? ""
        status.frame = CGRect(x: start, y: 4 + (height - status.intrinsicContentSize.height) / 2, width: width, height: status.intrinsicContentSize.height)
        icons.scale = scale
        icons.frame = CGRect(x: start, y: 4 + (height - height * scale) / 2, width: lastSize.width * scale, height: height * scale)
        icons.isHidden = message != nil
        apple.alphaValue = message == nil ? 1 : 0.5
        guard let place else { return panel.setContentSize(total) }
        let left = min(max(place.x - total.width / 2, screen.minX + 8), screen.maxX - total.width - 8)
        panel.setFrame(CGRect(x: left.rounded(), y: place.top - total.height, width: total.width, height: total.height), display: true)
        popups.values.forEach { $0.window.setFrame(frame(of: $0.popup), display: true) }
    }

    // MARK: What arrives

    func resized(to icons: CGSize?) { size = .some(icons.flatMap { $0.width >= 1 && $0.height >= 1 && $0.width < 10_000 && $0.height < 200 ? $0 : nil }) }

    func view(for id: UInt32) -> RemoteView? { id == RemoteWindow.menuBarID ? icons : popups[id]?.view }

    func show(_ frame: VideoFrame) {
        icons.show(frame)
        guard isStarted, !isFresh else { return }
        isFresh = true
        layOut()
    }

    func updatePopups(_ all: [Popup]) {
        let current = isOut ? all.filter { RemoteWindow.isMenuBar($0.parentID) } : []
        for (id, entry) in popups where !current.contains(where: { $0.id == id }) {
            entry.window.close()
            popups[id] = nil
            if isOut, entry.popup.isMenu { menuClosedAt = .now }
        }
        for popup in current {
            let isNew = popups[popup.id] == nil
            let window = popups[popup.id]?.window ?? StripPanel(level: Int(CGWindowLevelForKey(.popUpMenuWindow)), takesKeys: false)
            let view = popups[popup.id]?.view ?? RemoteView(windowID: popup.id, isPopup: true, isInMenuBar: true, scale: icons.scale, files: files, send: send)
            window.contentView = view
            popups[popup.id] = (popup, window, view)
            view.margin = popup.visibleFrame.minX - popup.frame.minX
            window.setFrame(frame(of: popup), display: true)
            if isNew { window.orderFrontRegardless() }
        }
        apple.isHighlighted = popups.values.contains { $0.popup.parentID == RemoteWindow.appleMenuID }
    }

    /// Below the icon it came from, but on this screen.
    private func frame(of popup: Popup) -> CGRect {
        let anchor = popup.parentID == RemoteWindow.appleMenuID ? apple : icons
        let origin = anchor.superview.map { $0.convert(anchor.frame, to: nil) } ?? .zero
        let size = CGSize(width: popup.visibleFrame.width * icons.scale, height: popup.visibleFrame.height * icons.scale), offset = popup.visibleOffset
        var frame = CGRect(x: panel.frame.minX + origin.minX + offset.x * icons.scale,
                           y: panel.frame.minY + icons.frame.maxY - offset.y * icons.scale - size.height, width: size.width, height: size.height)
        if let screen = place?.screen.frame { frame.origin.x = max(min(frame.minX, screen.maxX - size.width - 4), screen.minX + 4) }
        return frame
    }

    /// For tests.
    var shownMessage: String? { message }
    var popupFrames: [CGRect] { popups.values.map(\.window.frame) }
    var panelFrame: CGRect { panel.frame }
    var content: NSView { back }
}

extension NSTextField {
    /// With the margins the field keeps for itself.
    func width(of text: String) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font ?? .systemFont(ofSize: 12)]).width + 6
    }
}
