import AppKit
import Carbon
import DriftCore

/// Black over all displays of this Mac while it's used from another one. Captures leave it out, and clicks go through it.
///
/// It keeps people from reading along. It isn't a lock: Esc on this Mac takes it away.
final class Curtain {
    private var windows: [NSWindow] = []
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var watch: Timer?
    private var screenChange: (any NSObjectProtocol)?
    private let onEscape: () -> Void

    init(onEscape: @escaping () -> Void) { self.onEscape = onEscape }

    /// False if Esc couldn't be noticed: nobody may be left in front of a black screen without a way out.
    func show() -> Bool {
        guard tap == nil else { return true }
        let callback: CGEventTapCallBack = { _, type, event, info in
            let curtain = Unmanaged<Curtain>.fromOpaque(info!).takeUnretainedValue()
            // Taps of the main run loop are called on the main thread.
            let isUsed = MainActor.assumeIsolated { curtain.sees(type, keyCode: event.getIntegerValueField(.keyboardEventKeycode),
                                                                 tag: event.getIntegerValueField(.eventSourceUserData)) }
            return isUsed ? nil : Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: 1 << CGEventType.keyDown.rawValue, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        self.tap = tap
        tapSource = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), tapSource, .commonModes)
        // Taps see no keys while a password field has the focus, but the state of the keyboard still tells.
        watch = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                if IsSecureEventInputEnabled(), CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_Escape)) { self?.escape() }
            }
        }
        screenChange = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cover() }
        }
        cover()
        return true
    }

    func hide() {
        if let tap { CFMachPortInvalidate(tap) }
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        (tap, tapSource) = (nil, nil)
        watch?.invalidate()
        watch = nil
        screenChange.map(NotificationCenter.default.removeObserver)
        screenChange = nil
        windows.forEach { $0.close() }
        windows = []
    }

    private func sees(_ type: CGEventType, keyCode: Int64, tag: Int64) -> Bool {
        // macOS turns off a tap that was slow once.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        guard tap != nil, type == .keyDown, CurtainRules.isWayOut(keyCode: keyCode, tag: tag) else { return false }
        // Not from inside the tap's own callback.
        Task { escape() }
        return true
    }

    private func escape() {
        guard tap != nil else { return }
        hide()
        onEscape()
    }

    private func cover() {
        let old = windows
        windows = NSScreen.screens.map { screen in
            let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.backgroundColor = .black
            // Under a window that covers them completely, apps stop drawing and the client would see them frozen.
            window.alphaValue = 0.999
            window.level = NSWindow.Level(Int(CGShieldingWindowLevel()))
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            window.ignoresMouseEvents = true
            window.contentView = Self.notice()
            window.setFrame(screen.frame, display: true)
            window.orderFrontRegardless()
            return window
        }
        old.forEach { $0.close() }
    }

    static func notice() -> NSView {
        let label = NSTextField(labelWithString: "This Mac is being used from another Mac.\nPress Esc to show its screen.")
        label.alignment = .center
        label.font = .systemFont(ofSize: 17)
        label.textColor = NSColor(white: 0.55, alpha: 1)
        label.translatesAutoresizingMaskIntoConstraints = false
        let view = NSView()
        view.addSubview(label)
        NSLayoutConstraint.activate([label.centerXAnchor.constraint(equalTo: view.centerXAnchor), label.centerYAnchor.constraint(equalTo: view.centerYAnchor)])
        return view
    }
}
