import AppKit
import ApplicationServices
import DriftCore

/// Replays the client's mouse and keyboard on this Mac, and moves its windows.
final class RemoteControl {
    private struct TitleBarDrag {
        var id: CGWindowID
        var start: CGRect
        /// The client moves its own window now, so the rest of the drag is not replayed here.
        var isHandedOver = false
    }

    private(set) var focusedID: CGWindowID?
    /// Events go into this login session, not in at the hardware level: that belongs to whoever is on the
    /// physical screen, who may be another user when this session is in the background.
    private static let tap = CGEventTapLocation.cgSessionEventTap
    private let source = CGEventSource(stateID: .combinedSessionState)
    private var mapper = PointerMapper()
    private var drag: TitleBarDrag?
    /// Key pressed on the client -> key pressed here. They differ when the layouts do.
    private var heldKeys: [UInt16: UInt16] = [:]
    private var heldButtons: Set<Int> = []
    private var lastPoint = CGPoint.zero

    // MARK: Mouse

    /// Returns true when the user turned out to be dragging the window by its title bar.
    func handle(_ input: MouseInput, in window: WindowTarget) async -> Bool {
        if input.phase == .down { await focus(window) }
        if let drag, drag.isHandedOver, input.phase != .down { return false }
        guard let frame = WindowInfo.frame(of: window.id) else { return false }

        let point = mapper.location(for: input, frame: frame)
        switch input.phase {
        case .down:
            heldButtons.insert(input.button)
            drag = input.button == 0 && !window.isPopup ? TitleBarDrag(id: window.id, start: frame) : nil
        case .up: heldButtons.remove(input.button)
        case .move, .drag: break
        }
        postMouse(input.phase, button: input.button, at: point, clickCount: input.clickCount, modifiers: input.modifiers)
        return input.phase == .drag && handOverDrag(of: window)
    }

    /// Puts the remote window back where it was and lets the client move its own window instead.
    /// That way the window isn't confined to the remote screen, and moving it has no lag.
    func handOverDrag(of window: WindowTarget) -> Bool {
        guard let start = drag?.start, drag?.id == window.id, drag?.isHandedOver == false,
              let current = WindowInfo.frame(of: window.id), WindowRules.isMoved(from: start, to: current) else { return false }
        drag?.isHandedOver = true
        mapper = PointerMapper()
        if heldButtons.remove(0) != nil { postMouse(.up, button: 0, at: lastPoint, clickCount: 1, modifiers: 0) }
        if let element = Accessibility.window(pid: window.pid, frame: current, title: window.title) {
            Accessibility.set(position: start.origin, of: element)
        }
        return true
    }

    func handle(_ input: ScrollInput, in window: WindowTarget) {
        guard let frame = WindowInfo.frame(of: window.id),
              let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                  wheel1: Int32(input.deltaY.rounded().clamped(to: -10_000...10_000)),
                                  wheel2: Int32(input.deltaX.rounded().clamped(to: -10_000...10_000)), wheel3: 0) else { return }
        event.location = PointerMapper.point(input.position, in: frame)
        event.flags = CGEventFlags(rawValue: input.modifiers)
        event.post(tap: Self.tap)
    }

    // MARK: Keyboard

    func handle(_ input: KeyInput, in window: WindowTarget) async {
        guard input.isDown else {
            // The client may send a key-up twice around Command shortcuts, or for a key it kept for itself.
            guard let key = heldKeys.removeValue(forKey: input.keyCode) else { return }
            return postKey(key, isDown: false, modifiers: input.modifiers)
        }
        await focus(window)
        let flags = CGEventFlags(rawValue: input.modifiers)
        let isShortcut = !flags.isDisjoint(with: [.maskCommand, .maskControl])
        var key = input.keyCode
        if isShortcut, let characters = input.characters, let mapped = KeyboardLayout.current()?.keyCode(for: characters) {
            key = mapped
        }
        heldKeys[input.keyCode] = key
        postKey(key, isDown: true, modifiers: input.modifiers, text: isShortcut ? nil : input.characters)
    }

    /// Nothing may stay pressed after the client loses focus or disconnects.
    func releaseAll() {
        for key in heldKeys.values { postKey(key, isDown: false, modifiers: 0) }
        for button in heldButtons { postMouse(.up, button: button, at: lastPoint, clickCount: 1, modifiers: 0) }
        heldKeys = [:]
        heldButtons = []
        mapper = PointerMapper()
        drag = nil
        focusedID = nil
    }

    // MARK: Windows

    func focus(_ window: WindowTarget) async {
        // Raising anything would close an open menu.
        guard !window.isPopup else { return }
        let isInFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid
        guard focusedID != window.id || !isInFront else { return }
        if let element = element(for: window) {
            if Accessibility.value(kAXMinimizedAttribute, of: element) as? Bool == true {
                Accessibility.set(kAXMinimizedAttribute, of: element, to: kCFBooleanFalse)
            }
            AXUIElementPerformAction(element, kAXRaiseAction as CFString)
            Accessibility.set(kAXMainAttribute, of: element, to: kCFBooleanTrue)
        }
        Accessibility.set(kAXFrontmostAttribute, of: Accessibility.app(window.pid), to: kCFBooleanTrue)
        focusedID = window.id
        // Give the window server time to reorder, or the first click lands on the window that was on top.
        try? await Task.sleep(for: .milliseconds(60))
    }

    func resize(_ window: WindowTarget, to size: CGSize) {
        guard size.width >= 1, size.height >= 1, let element = element(for: window) else { return }
        Accessibility.set(size: size, of: element)
    }

    private func element(for window: WindowTarget) -> AXUIElement? {
        WindowInfo.frame(of: window.id).flatMap { Accessibility.window(pid: window.pid, frame: $0, title: window.title) }
    }

    // MARK: Events

    private func postMouse(_ phase: MouseInput.Phase, button: Int, at point: CGPoint, clickCount: Int, modifiers: UInt64) {
        let type: CGEventType = switch (phase, button) {
        case (.move, _): .mouseMoved
        case (.down, 0): .leftMouseDown
        case (.drag, 0): .leftMouseDragged
        case (.up, 0): .leftMouseUp
        case (.down, 1): .rightMouseDown
        case (.drag, 1): .rightMouseDragged
        case (.up, 1): .rightMouseUp
        case (.down, _): .otherMouseDown
        case (.drag, _): .otherMouseDragged
        case (.up, _): .otherMouseUp
        }
        guard let button = CGMouseButton(rawValue: UInt32(clamping: button)),
              let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button) else { return }
        event.setIntegerValueField(.mouseEventClickState, value: Int64(clickCount))
        event.flags = CGEventFlags(rawValue: modifiers)
        event.post(tap: Self.tap)
        lastPoint = point
    }

    /// `text` overrides what the key would type here, so the client's layout, accents and input methods win.
    private func postKey(_ keyCode: UInt16, isDown: Bool, modifiers: UInt64, text: String? = nil) {
        // One event carries at most 20 UTF-16 units.
        var rest = Array((text ?? "").utf16)
        repeat {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: isDown) else { return }
            event.flags = CGEventFlags(rawValue: modifiers)
            var chunk = Array(rest.prefix(20))
            if chunk.count == 20, UTF16.isLeadSurrogate(chunk[19]) { chunk.removeLast() }
            if !chunk.isEmpty { event.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk) }
            rest.removeFirst(chunk.count)
            event.post(tap: Self.tap)
        } while !rest.isEmpty
    }
}

extension Double {
    fileprivate func clamped(to range: ClosedRange<Double>) -> Double {
        isNaN ? 0 : Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}
