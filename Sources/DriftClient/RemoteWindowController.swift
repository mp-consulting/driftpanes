import AppKit
import DriftCore

/// Has no title bar of its own: the remote window's title bar is in the picture.
private final class FloatingWindow: NSWindow {
    private let isPopup: Bool

    init(size: CGSize, isPopup: Bool) {
        self.isPopup = isPopup
        super.init(contentRect: CGRect(origin: .zero, size: size),
                   styleMask: isPopup ? [.borderless] : [.borderless, .resizable, .miniaturizable, .closable],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        // Said explicitly, or clicks could fall through a window macOS considers see-through.
        ignoresMouseEvents = false
        animationBehavior = isPopup ? .none : .default
    }

    override var canBecomeKey: Bool { !isPopup }
    override var canBecomeMain: Bool { !isPopup }
}

/// Shows a whole remote screen in an ordinary window, as big as fits without changing its shape.
private final class ScreenFrame: NSView {
    private let picture: RemoteView
    var screenSize: CGSize { didSet { needsLayout = true } }

    init(picture: RemoteView, screenSize: CGSize) {
        self.picture = picture
        self.screenSize = screenSize
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = .black
        addSubview(picture)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used from a nib") }

    override func layout() {
        super.layout()
        picture.frame = WindowRules.fitting(screenSize, in: bounds)
    }
}

/// One floating local window that mirrors one remote window, with its pop-ups.
final class RemoteWindowController: NSObject, NSWindowDelegate {
    let window: NSWindow
    private let view: RemoteView
    private let id: UInt32
    private let files: FileTransfers
    private let send: (Message) -> Void
    private let onFocus: () -> Void
    private let onClose: () -> Void
    /// Local points per remote point. Below 1 when the remote window is too big for this screen, or for the space it was given.
    private var scale: CGFloat {
        didSet {
            view.scale = scale
            popups.values.forEach { $0.view.scale = scale }
        }
    }
    private let fullScale: CGFloat
    /// The space a window manager gave this window, until the remote one had time to take that size.
    private var space: (size: CGSize, until: ContinuousClock.Instant)?
    private var matchedSize: CGSize?
    /// The frame to go back to, and the one it was zoomed to.
    private var zoomed: (from: CGRect, to: CGRect)?
    private var remote: RemoteWindow
    /// A size set by something other than this class or the mouse, such as a window manager's shortcut.
    private var pendingSize: Task<Void, Never>?
    private var isMatchingRemote = false
    private var pendingLiveSize: Task<Void, Never>?
    private(set) var popups: [UInt32: (popup: Popup, window: NSWindow, view: RemoteView)] = [:]

    init(_ remote: RemoteWindow, files: FileTransfers, send: @escaping (Message) -> Void, onFocus: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.remote = remote
        self.files = files
        self.send = send
        self.onFocus = onFocus
        self.onClose = onClose
        id = remote.id

        let available = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1280, height: 800)
        fullScale = min(1, available.width / max(remote.frame.width, 1), available.height / max(remote.frame.height, 1))
        scale = fullScale
        view = RemoteView(windowID: remote.id, scale: scale, files: files, send: send)
        if remote.isScreen {
            // The remote screen has no title bar to move this window by, so it gets a real one.
            window = NSWindow(contentRect: CGRect(origin: .zero, size: remote.frame.size.scaled(by: scale * 0.85)),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.collectionBehavior = .fullScreenPrimary
            window.contentAspectRatio = remote.frame.size
            window.contentMinSize = CGSize(width: 320, height: 200)
        } else {
            window = FloatingWindow(size: remote.frame.size.scaled(by: scale), isPopup: false)
        }
        super.init()
        if remote.isScreen {
            view.isResizing = true
            window.contentView = ScreenFrame(picture: view, screenSize: remote.frame.size)
        } else {
            window.contentView = view
        }
        window.delegate = self
        window.center()
        updateTitle()
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
    }

    func showInBackground(position: Int) {
        // Spread out, or they would all lie exactly on top of each other.
        let step = CGFloat(position % 10) * 28 - 126
        window.setFrameOrigin(CGPoint(x: window.frame.minX + step, y: window.frame.minY - step))
        // A minimized remote window has no picture. It waits in the Dock, and opening it there restores it.
        if !remote.isOnScreen { return window.miniaturize(nil) }
        if let front = NSApp.keyWindow { window.order(.below, relativeTo: front.windowNumber) } else { window.orderFront(nil) }
        window.makeFirstResponder(view)
    }

    /// Back in front, from the Dock if need be. The remote window follows once this one is key.
    func bringToFront() {
        if window.isMiniaturized { window.deminiaturize(nil) }
        show()
    }

    func close() { window.close() }

    // MARK: Updates from the agent

    func update(_ remote: RemoteWindow) {
        let wasOnScreen = self.remote.isOnScreen
        self.remote = remote
        updateTitle()
        matchRemoteSize()
        // Only on a change: the list can lag behind what the user just did here.
        if wasOnScreen, !remote.isOnScreen, !window.isMiniaturized { window.miniaturize(nil) }
        if !wasOnScreen, remote.isOnScreen, window.isMiniaturized { window.deminiaturize(nil) }
    }

    /// Fills the screen it's on, or goes back when it still does.
    func zoom() {
        guard let usable = (window.screen ?? .main)?.visibleFrame else { return }
        if let zoomed, zoomed.to == usable, abs(window.frame.minX - usable.minX) < 20, abs(window.frame.maxY - usable.maxY) < 20,
           window.frame.width > usable.width * 0.9 || window.frame.height > usable.height * 0.9 {
            self.zoomed = nil
            window.setFrame(zoomed.from, display: true)
        } else {
            zoomed = (window.frame, usable)
            window.setFrame(usable, display: true)
        }
    }

    func startWindowDrag() { view.startWindowDrag() }

    /// The view showing `windowID`: this window's own, or one of its pop-ups'.
    func view(for windowID: UInt32) -> RemoteView? { windowID == id ? view : popups[windowID]?.view }

    func setCornerRadius(_ radius: Double, for windowID: UInt32) { view(for: windowID)?.setCornerRadius(radius * scale) }

    func updatePopups(_ current: [Popup]) {
        for (id, entry) in popups where !current.contains(where: { $0.id == id }) {
            window.removeChildWindow(entry.window)
            entry.window.close()
            popups[id] = nil
        }
        for popup in current {
            let entry = popups[popup.id] ?? {
                let popupWindow = FloatingWindow(size: popup.frame.size.scaled(by: scale), isPopup: true)
                let view = RemoteView(windowID: popup.id, isPopup: true, scale: scale, files: files, send: send)
                popupWindow.contentView = view
                return (popup, popupWindow, view)
            }()
            let isNew = popups[popup.id] == nil
            popups[popup.id] = (popup, entry.window, entry.view)
            entry.window.setFrame(localFrame(of: popup), display: true)
            if isNew { window.addChildWindow(entry.window, ordered: .above) }
        }
    }

    private func localFrame(of popup: Popup) -> CGRect {
        let size = popup.frame.size.scaled(by: scale)
        return CGRect(x: window.frame.minX + popup.offset.x * scale,
                      y: window.frame.maxY - popup.offset.y * scale - size.height, width: size.width, height: size.height)
    }

    private func updateTitle() {
        window.title = remote.title.isEmpty ? remote.app : "\(remote.title) — \(remote.app)"
    }

    /// Waits while a button is down: resizing mid-drag would shift the pointer's relative position.
    private func matchRemoteSize() {
        if let screen = window.contentView as? ScreenFrame {
            guard screen.screenSize != remote.frame.size else { return }
            screen.screenSize = remote.frame.size
            return window.contentAspectRatio = remote.frame.size
        }
        guard !window.inLiveResize, !view.isMouseDown, pendingSize == nil else { return }
        if let given = space, ContinuousClock.now < given.until {
            scale = WindowRules.scale(for: remote.frame.size, in: given.size, full: fullScale)
        } else if remote.frame.size != matchedSize {
            scale = fullScale
        }
        matchedSize = remote.frame.size
        let size = remote.frame.size.scaled(by: scale)
        guard abs(size.width - window.frame.width) >= 1 || abs(size.height - window.frame.height) >= 1 else { return }
        isMatchingRemote = true
        window.setFrame(CGRect(x: window.frame.minX, y: window.frame.maxY - size.height, width: size.width, height: size.height),
                        display: true)
        isMatchingRemote = false
    }

    // MARK: NSWindowDelegate

    func windowWillStartLiveResize(_ notification: Notification) {
        guard !remote.isScreen else { return }
        space = nil
        scale = fullScale
        view.isResizing = true
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard !remote.isScreen else { return }
        pendingLiveSize?.cancel()
        pendingLiveSize = nil
        view.isResizing = false
        sendSize()
    }

    /// Window managers resize without a drag. They may do it in steps, so wait for the last one.
    func windowDidResize(_ notification: Notification) {
        // The remote screen keeps its size. Only the picture changes.
        guard !isMatchingRemote, !remote.isScreen else { return }
        guard !window.inLiveResize else { return followLiveResize() }
        pendingSize?.cancel()
        pendingSize = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            guard let self else { return }
            pendingSize = nil
            scale = fullScale
            space = (window.frame.size, .now + .seconds(5))
            sendSize()
        }
    }

    /// The remote window follows along, one size per frame at most.
    private func followLiveResize() {
        guard pendingLiveSize == nil else { return }
        pendingLiveSize = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled, let self else { return }
            pendingLiveSize = nil
            send(.resizing(windowID: id, size: window.frame.size.scaled(by: 1 / scale)))
        }
    }

    private func sendSize() { send(.resize(windowID: id, size: window.frame.size.scaled(by: 1 / scale))) }

    func windowDidBecomeKey(_ notification: Notification) {
        onFocus()
        send(.focus(windowID: id))
    }

    func windowDidResignKey(_ notification: Notification) {
        // An open menu closes when you click elsewhere. The remote app can't see that click, so press Escape.
        if popups.values.contains(where: \.popup.isMenu) {
            for isDown in [true, false] { send(.key(KeyInput(windowID: id, keyCode: 53, isDown: isDown, modifiers: 0))) }
        }
        view.releaseInput()
    }

    func windowWillClose(_ notification: Notification) {
        pendingSize?.cancel()
        updatePopups([])
        onClose()
    }
}

extension CGSize {
    fileprivate func scaled(by factor: CGFloat) -> CGSize { CGSize(width: width * factor, height: height * factor) }
}
