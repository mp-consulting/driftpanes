import AppKit
import DriftCore
import SwiftUI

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

    /// Off while it comes back by itself, when the keyboard belongs elsewhere.
    var takesKeyboard = true
    override var canBecomeKey: Bool { !isPopup && takesKeyboard }
    override var canBecomeMain: Bool { !isPopup }
}

/// Shows a whole remote screen in an ordinary window, as big as fits without changing its shape.
private final class ScreenFrame: NSView {
    private let picture: RemoteView
    var screenSize: CGSize { didSet { needsLayout = true } }
    /// What fits into the window. The rest of the screen is outside of it.
    var area: CGRect { didSet { needsLayout = true } }

    init(picture: RemoteView, screenSize: CGSize) {
        self.picture = picture
        self.screenSize = screenSize
        area = CGRect(origin: .zero, size: screenSize)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = .black
        layer?.masksToBounds = true
        addSubview(picture)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used from a nib") }

    override func layout() {
        super.layout()
        let shown = WindowRules.fitting(area.size, in: bounds), scale = shown.width / max(area.width, 1)
        // Only the left and right are ever cut off, so it doesn't matter which way up the view is.
        picture.frame = CGRect(x: shown.minX - area.minX * scale, y: shown.minY, width: screenSize.width * scale, height: screenSize.height * scale)
    }
}

/// One floating local window that mirrors one remote window, with its pop-ups.
final class RemoteWindowController: NSObject, NSWindowDelegate {
    let window: NSWindow
    private let view: RemoteView
    let id: UInt32
    private let files: FileTransfers
    private let send: (ClientMessage) -> Void
    private let onFocus: () -> Void
    private let onClose: () -> Void
    /// Local points per remote point. `fullScale`, or less when the remote window is too big for the space it was given.
    private var scale: CGFloat {
        didSet {
            view.scale = scale
            popups.values.forEach { $0.view.scale = scale }
        }
    }
    /// Below 1 when the remote window came with a size too big for this screen.
    private var fullScale: CGFloat
    /// `fullScale` before the remote window outgrew this screen, for when it fits again.
    private var scaleWhenItFits: CGFloat?
    /// How long the remote window may take to get the size asked for. Generous: on a phone's hotspot everything can stop
    /// for five seconds. Tests shorten it.
    var answerTime = Duration.seconds(15)
    /// The space a window manager gave this window. The remote one has time `until` then to take that size, and `remote` is
    /// what it took. Coming back from the Dock, an app may be a few points off, which is no reason for another scale.
    /// `shaped` once the remote window was asked for the biggest size in the shape of the space, to be enlarged.
    private var space: (size: CGSize, scale: CGFloat, until: ContinuousClock.Instant, remote: CGSize?, shaped: Bool)?
    /// Whether a window that can't get as big as its space is enlarged to fill it. Asked each time: the user may change it.
    var enlarges: () -> Bool = { true }
    private var shaping: Task<Void, Never>?
    private var matchedSize: CGSize?
    /// The frame and scale to go back to, and the frame it was zoomed to.
    private var zoomed: (from: CGRect, scale: CGFloat, to: CGRect)?
    /// For the next size, when it's an earlier one.
    private var earlierScale: CGFloat?
    private var remote: RemoteWindow
    /// Minimizes the remote window. Sent once this one is in the Dock.
    private var minimizeClick: [ClientMessage]?
    /// Set from a click on the red button until the remote window is gone, or turns out to stay. This one is hidden meanwhile.
    private var closing: Task<Void, Never>?
    /// A size set by something other than this class or the mouse, such as a window manager's shortcut.
    private var pendingSize: Task<Void, Never>?
    private var isMatchingRemote = false
    private var pendingLiveSize: Task<Void, Never>?
    private(set) var halo: WindowHalo?
    // These are for a whole screen.
    private var part = ScreenPart.all
    /// Whether the display there was asked to take the shape of this one.
    var isFitted = false
    var macName = "The other Mac"
    var onFit: ((Bool) -> Void)?
    private var cornerRadius: CGFloat
    private(set) var popups: [UInt32: (popup: Popup, window: NSWindow, view: RemoteView)] = [:]

    init(_ remote: RemoteWindow, files: FileTransfers, send: @escaping (ClientMessage) -> Void, onFocus: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.remote = remote
        self.files = files
        self.send = send
        self.onFocus = onFocus
        self.onClose = onClose
        id = remote.id

        fullScale = Self.scale(showing: remote.frame.size, on: .main)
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
        cornerRadius = remote.isScreen ? 14 : 0
        super.init()
        if remote.isScreen {
            view.isResizing = true
            window.contentView = ScreenFrame(picture: view, screenSize: remote.frame.size)
        } else {
            window.contentView = view
        }
        window.delegate = self
        if remote.isScreen { addScreenButton() }
        if !remote.isScreen {
            view.onButton = { [weak self] button, click in
                guard let self else { return }
                switch button {
                case .minimize:
                    minimizeClick = click
                    window.miniaturize(nil)
                case .close: closeRemote(click)
                }
            }
        }
        window.center()
        updateTitle()
    }

    /// As big as it is there, or as fits.
    private static func scale(showing size: CGSize, on screen: NSScreen?) -> CGFloat {
        let available = screen?.visibleFrame.size ?? CGSize(width: 1280, height: 800)
        return min(1, available.width / max(size.width, 1), available.height / max(size.height, 1))
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        showHalo()
    }

    func showInBackground(position: Int) {
        // Spread out, or they would all lie exactly on top of each other.
        let step = CGFloat(position % 10) * 28 - 126
        window.setFrameOrigin(CGPoint(x: window.frame.minX + step, y: window.frame.minY - step))
        // A minimized remote window has no picture. It waits in the Dock, and opening it there restores it.
        if !remote.isOnScreen { return window.miniaturize(nil) }
        orderInBackground()
    }

    private func orderInBackground() {
        if let front = NSApp.keyWindow { window.order(.below, relativeTo: front.windowNumber) } else { window.orderFront(nil) }
        window.makeFirstResponder(view)
        showHalo()
    }

    /// `nil` once its red button was clicked.
    var place: WindowPlace? {
        guard closing == nil else { return nil }
        return WindowPlace(app: remote.app, windowID: id, size: remote.frame.size,
                           frame: window.styleMask.contains(.fullScreen) ? nil : window.frame, isMinimized: window.isMiniaturized)
    }

    /// Where it was before, without the keyboard.
    func showInBackground(at place: WindowPlace) {
        move(to: place)
        if place.isMinimized || !remote.isOnScreen {
            if !window.isMiniaturized { window.miniaturize(nil) }
        } else if window.isMiniaturized {
            (window as? FloatingWindow)?.takesKeyboard = false
            window.deminiaturize(nil)
        } else if !window.isKeyWindow {
            orderInBackground()
        }
    }

    /// The remote window is only resized if it has another size than back then.
    private func move(to place: WindowPlace) {
        guard !window.styleMask.contains(.fullScreen), var frame = place.frame(on: NSScreen.screens.map(\.visibleFrame)) else { return }
        pendingSize?.cancel()
        pendingSize = nil
        let earlier = WindowPlace.scale(of: place.size, shownAs: frame.size), isSameSize = place.isSize(remote.frame.size)
        // Minimized, it can't be resized.
        if !remote.isScreen, !remote.isOnScreen, !isSameSize {
            frame = CGRect(x: frame.minX, y: frame.maxY - window.frame.height, width: window.frame.width, height: window.frame.height)
        }
        isMatchingRemote = true
        window.setFrame(frame, display: true)
        isMatchingRemote = false
        guard !remote.isScreen else { return }
        if isSameSize, let earlier {
            space = nil
            fullScale = earlier
            scaleWhenItFits = earlier < 1 ? 1 : nil
            scale = earlier
            matchedSize = remote.frame.size
        } else if remote.isOnScreen {
            fill(frame.size, at: earlier ?? 1)
        }
    }

    /// Back in front, from the Dock if need be. The remote window follows once this one is key.
    func bringToFront() {
        (window as? FloatingWindow)?.takesKeyboard = true
        if window.isMiniaturized { window.deminiaturize(nil) }
        show()
    }

    func close() { window.close() }

    // MARK: Fitting the remote display

    var localScreenSize: CGSize? { (window.screen ?? .main)?.frame.size }

    private func addScreenButton() {
        let button = NSButton(title: "Zoom", image: NSImage(systemSymbolName: "rectangle.center.inset.filled", accessibilityDescription: nil) ?? NSImage(), target: self, action: #selector(showScreenMenu))
        button.bezelStyle = .accessoryBarAction
        button.controlSize = .small
        button.imagePosition = .imageLeading
        button.toolTip = "Zoom to a part of this display, or give it the shape of yours"
        button.sizeToFit()
        let holder = NSView(frame: CGRect(x: 0, y: 0, width: button.frame.width + 10, height: 28))
        button.setFrameOrigin(CGPoint(x: 0, y: (28 - button.frame.height) / 2))
        button.autoresizingMask = [.minYMargin, .maxYMargin]
        holder.addSubview(button)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .trailing
        accessory.view = holder
        window.addTitlebarAccessoryViewController(accessory)
    }

    @objc private func showScreenMenu(_ button: NSButton) {
        let popover = NSPopover()
        popover.behavior = .transient
        let isWide = localScreenSize.map { ScreenPart.isWide(remote.frame.size, for: $0) } == true
        popover.contentViewController = NSHostingController(rootView: ScreenMenu(
            name: macName, isWide: isWide || isFitted, isFullScreen: window.styleMask.contains(.fullScreen), choice: isFitted ? .fitted : .part(part),
            choose: { [weak self, weak popover] in
                self?.show($0)
                popover?.close()
            },
            fillScreen: { [weak self, weak popover] in
                popover?.close()
                self?.window.toggleFullScreen(nil)
            }))
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
    }

    func show(_ choice: ScreenMenu.Choice) {
        part = if case .part(let part) = choice { part } else { .all }
        if (choice == .fitted) != isFitted { onFit?(choice == .fitted) }
        showPart()
    }

    /// While the display has the shape of this one, a part is all of it.
    private func showPart() {
        guard let frame = window.contentView as? ScreenFrame else { return }
        let old = frame.area.size
        frame.area = localScreenSize.map { part.area(of: remote.frame.size, for: $0) } ?? CGRect(origin: .zero, size: remote.frame.size)
        let new = frame.area.size
        window.contentAspectRatio = new
        // Another shape, so the window gets one that suits it.
        guard abs(old.width / old.height / (new.width / new.height) - 1) > 0.02, !window.styleMask.contains(.fullScreen) else { return }
        let size = window.frameRect(forContentRect: CGRect(origin: .zero, size: new.scaled(by: Self.scale(showing: new, on: window.screen ?? .main) * 0.85))).size
        let place = CGRect(x: window.frame.midX - size.width / 2, y: window.frame.midY - size.height / 2, width: size.width, height: size.height)
        window.setFrame(window.constrainFrameRect(place, to: window.screen), display: true)
    }

    // MARK: Updates from the agent

    func update(_ remote: RemoteWindow) {
        let wasOnScreen = self.remote.isOnScreen
        self.remote = remote
        updateTitle()
        matchRemoteSize()
        // Only on a change: the list can lag behind what the user just did here.
        if wasOnScreen, !remote.isOnScreen {
            // Some apps only hide a window that is closed.
            if closing != nil { return close() }
            if !window.isMiniaturized { window.miniaturize(nil) }
            refocusFront()
        }
        if !wasOnScreen, remote.isOnScreen, window.isMiniaturized {
            // Restored on that Mac. The user may be typing for another one, or in the window list.
            if let front = NSApp.keyWindow, (front.delegate as? RemoteWindowController)?.files !== files { (window as? FloatingWindow)?.takesKeyboard = false }
            window.deminiaturize(nil)
        }
    }

    /// Fills the screen it's on, or goes back when it still does.
    func zoom() {
        guard let usable = (window.screen ?? .main)?.visibleFrame else { return }
        if let zoomed, zoomed.to == usable, abs(window.frame.minX - usable.minX) < 20, abs(window.frame.maxY - usable.maxY) < 20,
           window.frame.width > usable.width * 0.9 || window.frame.height > usable.height * 0.9 {
            self.zoomed = nil
            earlierScale = zoomed.scale
            window.setFrame(zoomed.from, display: true)
        } else {
            zoomed = (window.frame, fullScale, usable)
            window.setFrame(usable, display: true)
        }
    }

    func startWindowDrag() { view.startWindowDrag() }

    /// The view showing `windowID`: this window's own, or one of its pop-ups'.
    func view(for windowID: UInt32) -> RemoteView? { windowID == id ? view : popups[windowID]?.view }

    func setCornerRadius(_ radius: Double, for windowID: UInt32) {
        view(for: windowID)?.setCornerRadius(radius * scale)
        if windowID == id, !remote.isScreen {
            cornerRadius = radius * scale
            halo?.radius = cornerRadius
        }
    }

    /// `nil` for no halo.
    func setHalo(_ style: HaloStyle?) {
        guard let style else {
            halo.map(window.removeChildWindow)
            halo?.close()
            return halo = nil
        }
        if halo == nil {
            // Real title bars don't say how round their corners are, so there it lies behind.
            let halo = WindowHalo(isBehind: remote.isScreen)
            halo.radius = cornerRadius
            halo.isFocused = window.isKeyWindow
            halo.style = style
            self.halo = halo
            showHalo()
        }
        halo?.style = style
        halo?.surround(window.frame, on: window.screen)
    }

    /// Attaching it would bring a hidden window's halo on screen without the window.
    private func showHalo() {
        guard let halo, halo.parent == nil, window.isVisible, !window.isMiniaturized, !window.styleMask.contains(.fullScreen) else { return }
        halo.surround(window.frame, on: window.screen)
        // Under the pop-ups, which are attached later.
        window.addChildWindow(halo, ordered: remote.isScreen ? .below : .above)
        for popup in popups.values {
            window.removeChildWindow(popup.window)
            window.addChildWindow(popup.window, ordered: .above)
        }
    }

    private func hideHalo() {
        guard let halo, halo.parent != nil else { return }
        window.removeChildWindow(halo)
        halo.orderOut(nil)
    }

    func updatePopups(_ current: [Popup]) {
        // "Save changes?" The window is needed after all.
        if closing != nil, !current.isEmpty { reappear() }
        for (id, entry) in popups where !current.contains(where: { $0.id == id }) {
            window.removeChildWindow(entry.window)
            entry.window.close()
            popups[id] = nil
        }
        for popup in current {
            let entry = popups[popup.id] ?? {
                let popupWindow = FloatingWindow(size: popup.visibleFrame.size.scaled(by: scale), isPopup: true)
                let view = RemoteView(windowID: popup.id, isPopup: true, scale: scale, files: files, send: send)
                popupWindow.contentView = view
                return (popup, popupWindow, view)
            }()
            let isNew = popups[popup.id] == nil
            popups[popup.id] = (popup, entry.window, entry.view)
            entry.view.margin = popup.visibleFrame.minX - popup.frame.minX
            entry.window.setFrame(localFrame(of: popup), display: true)
            if isNew { window.addChildWindow(entry.window, ordered: .above) }
        }
    }

    private func localFrame(of popup: Popup) -> CGRect {
        let size = popup.visibleFrame.size.scaled(by: scale), offset = popup.visibleOffset
        return CGRect(x: window.frame.minX + offset.x * scale,
                      y: window.frame.maxY - offset.y * scale - size.height, width: size.width, height: size.height)
    }

    private func updateTitle() {
        window.title = remote.title.isEmpty ? remote.app : "\(remote.title) — \(remote.app)"
    }

    /// Waits while a button is down: resizing mid-drag would shift the pointer's relative position.
    private func matchRemoteSize() {
        if let screen = window.contentView as? ScreenFrame {
            guard screen.screenSize != remote.frame.size else { return }
            screen.screenSize = remote.frame.size
            return showPart()
        }
        guard !window.inLiveResize, !view.isMouseDown, pendingSize == nil else { return }
        let isAnswering = space.map { ContinuousClock.now < $0.until } ?? false
        if let space, isAnswering || space.remote.map({ WindowRules.isAbout(remote.frame.size, $0) }) == true {
            // Its screen has no room for that much. In the shape of the space, its picture can be enlarged to fill it.
            if isAnswering, !space.shaped, enlarges(),
               let shaped = WindowRules.size(shapedLike: space.size.scaled(by: 1 / space.scale), within: remote.frame.size) {
                self.space?.shaped = true
                self.space?.until = .now + answerTime
                send(.resize(windowID: id, size: shaped, fills: false))
                // Stays as it is until the answer, instead of getting smaller in between. An app may refuse that shape, without an answer.
                shaping?.cancel()
                shaping = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(1500))
                    guard !Task.isCancelled, let self else { return }
                    shaping = nil
                    matchRemoteSize()
                }
                return
            }
            shaping?.cancel()
            shaping = nil
            scale = WindowRules.scale(for: remote.frame.size, in: space.size, full: space.scale, enlarges: space.shaped && enlarges())
            if isAnswering { self.space?.remote = remote.frame.size }
        } else if remote.frame.size != matchedSize {
            // It may have outgrown this screen, on a bigger one of its own. Once it fits again it's as big as before.
            let usual = scaleWhenItFits ?? fullScale
            fullScale = min(usual, Self.scale(showing: remote.frame.size, on: window.screen ?? .main))
            scaleWhenItFits = fullScale < usual ? usual : nil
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
        scaleWhenItFits = nil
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

    func windowDidMove(_ notification: Notification) { halo?.look(at: window.frame, on: window.screen) }

    /// Window managers resize without a drag. They may do it in steps, so wait for the last one.
    func windowDidResize(_ notification: Notification) {
        halo?.surround(window.frame, on: window.screen)
        // The remote screen keeps its size. Only the picture changes.
        guard !isMatchingRemote, !remote.isScreen else { return }
        guard !window.inLiveResize else { return followLiveResize() }
        pendingSize?.cancel()
        pendingSize = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            guard let self else { return }
            pendingSize = nil
            fill(window.frame.size, at: earlierScale ?? 1)
            earlierScale = nil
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

    /// Asks for exactly that size, so the remote window takes the shape of the space whatever screen it comes from. Keeping it
    /// scaled down would ask for more than its screen may have: a window from a wide screen would stay wide.
    private func fill(_ size: CGSize, at newScale: CGFloat) {
        scaleWhenItFits = nil
        fullScale = newScale
        scale = newScale
        space = (size, newScale, .now + answerTime, nil, false)
        send(.resize(windowID: id, size: size.scaled(by: 1 / newScale), fills: true))
    }

    private func sendSize() { send(.resize(windowID: id, size: window.frame.size.scaled(by: 1 / scale), fills: false)) }

    func windowDidDeminiaturize(_ notification: Notification) {
        (window as? FloatingWindow)?.takesKeyboard = true
        showHalo()
    }

    // It would stay behind while the window shrinks into the Dock.
    func windowWillMiniaturize(_ notification: Notification) { hideHalo() }
    func windowWillEnterFullScreen(_ notification: Notification) { hideHalo() }
    func windowDidExitFullScreen(_ notification: Notification) { showHalo() }

    func windowDidMiniaturize(_ notification: Notification) {
        guard let click = minimizeClick else { return }
        minimizeClick = nil
        press(click)
        Task { [weak self] in
            // A busy Mac sometimes misses a click.
            try? await Task.sleep(for: .seconds(3))
            if let self, remote.isOnScreen, window.isMiniaturized { press(click) }
        }
    }

    private func closeRemote(_ click: [ClientMessage]) {
        hideHalo()
        window.orderOut(nil)
        press(click)
        closing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.press(click)
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.reappear()
        }
    }

    private func reappear() {
        closing?.cancel()
        closing = nil
        show()
    }

    /// The remote window had to be in front for its click. Now it's the turn of the one in front here.
    private func refocusFront() {
        if let front = NSApp.keyWindow?.delegate as? RemoteWindowController, front !== self { front.send(.focus(windowID: front.id)) }
    }

    private func press(_ click: [ClientMessage]) {
        // Another window became key here meanwhile, and may cover the button there.
        send(.focus(windowID: id))
        click.forEach(send)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        halo?.isFocused = true
        onFocus()
        send(.focus(windowID: id))
    }

    func windowDidResignKey(_ notification: Notification) {
        halo?.isFocused = false
        // An open menu closes when you click elsewhere. The remote app can't see that click, so press Escape.
        if popups.values.contains(where: \.popup.isMenu) {
            for isDown in [true, false] { send(.key(KeyInput(windowID: id, keyCode: 53, isDown: isDown, modifiers: 0))) }
        }
        view.releaseInput()
    }

    func windowWillClose(_ notification: Notification) {
        pendingSize?.cancel()
        if closing != nil {
            closing?.cancel()
            closing = nil
            refocusFront()
        }
        updatePopups([])
        setHalo(nil)
        onClose()
    }
}

extension CGSize {
    fileprivate func scaled(by factor: CGFloat) -> CGSize { CGSize(width: width * factor, height: height * factor) }
}
