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

/// One floating local window that mirrors one remote window, with its pop-ups.
final class RemoteWindowController: NSObject, NSWindowDelegate {
    let window: NSWindow
    private let view: RemoteView
    private let id: UInt32
    private let send: (Message) -> Void
    private let onFocus: () -> Void
    private let onClose: () -> Void
    /// Local points per remote point. Below 1 when the remote window is too big for this screen.
    private let scale: CGFloat
    private var remote: RemoteWindow
    private(set) var popups: [UInt32: (popup: Popup, window: NSWindow, view: RemoteView)] = [:]

    init(_ remote: RemoteWindow, send: @escaping (Message) -> Void, onFocus: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.remote = remote
        self.send = send
        self.onFocus = onFocus
        self.onClose = onClose
        id = remote.id
        view = RemoteView(windowID: remote.id, send: send)

        let available = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1280, height: 800)
        scale = min(1, available.width / max(remote.frame.width, 1), available.height / max(remote.frame.height, 1))
        window = FloatingWindow(size: remote.frame.size.scaled(by: scale), isPopup: false)
        super.init()
        window.contentView = view
        window.delegate = self
        window.center()
        updateTitle()
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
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
                let view = RemoteView(windowID: popup.id, isPopup: true, send: send)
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
        guard !window.inLiveResize, !view.isMouseDown else { return }
        let size = remote.frame.size.scaled(by: scale)
        guard abs(size.width - window.frame.width) >= 1 || abs(size.height - window.frame.height) >= 1 else { return }
        window.setFrame(CGRect(x: window.frame.minX, y: window.frame.maxY - size.height, width: size.width, height: size.height),
                        display: true)
    }

    // MARK: NSWindowDelegate

    func windowDidEndLiveResize(_ notification: Notification) {
        send(.resize(windowID: id, size: window.frame.size.scaled(by: 1 / scale)))
    }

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
        updatePopups([])
        onClose()
    }
}

extension CGSize {
    fileprivate func scaled(by factor: CGFloat) -> CGSize { CGSize(width: width * factor, height: height * factor) }
}
