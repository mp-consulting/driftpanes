import AppKit
import AVFoundation
import DriftCore

/// Shows one remote window's video and reports input over it.
final class RemoteView: NSView {
    private let windowID: UInt32
    private let isPopup: Bool
    private let send: (Message) -> Void
    private let videoLayer = AVSampleBufferDisplayLayer()
    private var builder = SampleBuilder()
    private var isWaitingForKeyframe = true
    private var modifiers = ModifierTracker()
    private var pressedButtons: Set<Int> = []
    /// Set once the agent reports a title bar drag; the pointer then moves the local window.
    private var isDraggingWindow = false
    private var dragStart = (mouse: CGPoint.zero, window: CGPoint.zero)
    private var dragMouse = CGPoint.zero
    /// The key press being interpreted by the input method, until it produces something to send.
    private var pendingKey: NSEvent?
    private var markedText = ""

    var isMouseDown: Bool { !pressedButtons.isEmpty }

    init(windowID: UInt32, isPopup: Bool = false, send: @escaping (Message) -> Void) {
        self.windowID = windowID
        self.isPopup = isPopup
        self.send = send
        super.init(frame: .zero)
        videoLayer.videoGravity = .resize
        videoLayer.backgroundColor = NSColor.windowBackgroundColor.cgColor
        videoLayer.cornerCurve = .continuous
        videoLayer.masksToBounds = true
        layer = videoLayer
        wantsLayer = true
        // Pop-ups never become key, but menus need the pointer to highlight their items.
        let activity: NSTrackingArea.Options = isPopup ? .activeInActiveApp : .activeInKeyWindow
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .inVisibleRect, activity], owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used from a nib") }

    // MARK: Video

    func setParameterSets(_ sets: [Data]) {
        do { try builder.setParameterSets(sets) } catch { recover() }
    }

    func show(_ frame: VideoFrame) {
        let renderer = videoLayer.sampleBufferRenderer
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
            if !frame.isKeyframe { return recover() }
        }
        guard frame.isKeyframe || !isWaitingForKeyframe else { return }
        do {
            renderer.enqueue(try builder.sample(from: frame.data))
            isWaitingForKeyframe = false
        } catch {
            recover()
        }
    }

    private func recover() {
        guard !isWaitingForKeyframe else { return }
        isWaitingForKeyframe = true
        send(.requestKeyframe(windowID: windowID))
    }

    // MARK: Focus

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { !isPopup }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { isPopup }

    func setCornerRadius(_ radius: CGFloat) {
        videoLayer.cornerRadius = radius
        window?.invalidateShadow()
    }

    func releaseInput() {
        pressedButtons = []
        isDraggingWindow = false
        inputContext?.discardMarkedText()
        markedText = ""
        modifiers.reset()
        send(.releaseAllInput)
    }

    // MARK: Mouse

    override func mouseMoved(with event: NSEvent) { mouse(.move, event) }
    override func mouseDown(with event: NSEvent) { mouse(.down, event) }
    override func mouseDragged(with event: NSEvent) { mouse(.drag, event) }
    override func mouseUp(with event: NSEvent) { mouse(.up, event) }
    override func rightMouseDown(with event: NSEvent) { mouse(.down, event) }
    override func rightMouseDragged(with event: NSEvent) { mouse(.drag, event) }
    override func rightMouseUp(with event: NSEvent) { mouse(.up, event) }
    override func otherMouseDown(with event: NSEvent) { mouse(.down, event) }
    override func otherMouseDragged(with event: NSEvent) { mouse(.drag, event) }
    override func otherMouseUp(with event: NSEvent) { mouse(.up, event) }

    /// The agent saw its window move, so this is a title bar drag. Catch up with the pointer and follow it.
    func startWindowDrag() {
        isDraggingWindow = true
        followPointer()
        if !pressedButtons.contains(0) { isDraggingWindow = false }
    }

    private func followPointer() {
        window?.setFrameOrigin(CGPoint(x: dragStart.window.x + dragMouse.x - dragStart.mouse.x,
                                       y: dragStart.window.y + dragMouse.y - dragStart.mouse.y))
    }

    /// Returns true when the event moved the local window and must not reach the remote one.
    private func trackWindowDrag(_ phase: MouseInput.Phase, _ event: NSEvent) -> Bool {
        guard event.buttonNumber == 0, phase != .move, let window else { return false }
        dragMouse = window.convertPoint(toScreen: event.locationInWindow)
        if phase == .down {
            isDraggingWindow = false
            dragStart = (dragMouse, window.frame.origin)
        }
        guard isDraggingWindow else { return false }
        followPointer()
        if phase == .up {
            isDraggingWindow = false
            pressedButtons.remove(0)
        }
        return true
    }

    private func mouse(_ phase: MouseInput.Phase, _ event: NSEvent) {
        if trackWindowDrag(phase, event) { return }
        let position = normalized(event)
        // Moves outside the picture would steer the remote cursor onto other windows.
        if phase == .move, !(0...1).contains(position.x) || !(0...1).contains(position.y) { return }
        switch phase {
        case .down: pressedButtons.insert(event.buttonNumber)
        case .up: pressedButtons.remove(event.buttonNumber)
        case .move, .drag: break
        }
        send(.mouse(MouseInput(
            windowID: windowID, phase: phase, button: phase == .move ? 0 : event.buttonNumber, position: position,
            clickCount: phase == .down || phase == .up ? event.clickCount : 1, modifiers: flags(event))))
    }

    override func scrollWheel(with event: NSEvent) {
        // Notched wheels report lines, trackpads report points.
        let unit = event.hasPreciseScrollingDeltas ? 1.0 : 10.0
        let x = event.scrollingDeltaX * unit, y = event.scrollingDeltaY * unit
        guard x != 0 || y != 0 else { return }
        send(.scroll(ScrollInput(windowID: windowID, position: normalized(event), deltaX: x, deltaY: y, modifiers: flags(event))))
    }

    private func normalized(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: point.x / max(bounds.width, 1), y: point.y / max(bounds.height, 1))
    }

    // MARK: Keyboard

    /// Shortcuts go out as they are. Everything else passes through the input method first,
    /// so accents, dead keys and Asian input produce the text this Mac's keyboard would.
    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.isDisjoint(with: [.command, .control]) else { return sendShortcut(event) }
        pendingKey = event
        let wasComposing = hasMarkedText()
        let isHandled = inputContext?.handleEvent(event) ?? false
        // Still pending and not part of a composition: nobody used it, so send the bare key.
        if pendingKey != nil, !isHandled || !(wasComposing || hasMarkedText()) { sendPendingKey() }
        pendingKey = nil
    }

    override func keyUp(with event: NSEvent) { sendKey(event, isDown: false) }

    override func flagsChanged(with event: NSEvent) {
        let flags = CGEventFlags(rawValue: flags(event))
        guard let isDown = modifiers.isDown(keyCode: event.keyCode, flags: flags) else { return }
        sendKey(event, isDown: isDown)
    }

    /// Runs before the local menus, so Command shortcuts (Command-Q included) go to the remote app.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.firstResponder === self,
              !event.modifierFlags.isDisjoint(with: [.command, .control]) else { return false }
        sendShortcut(event)
        return true
    }

    private func sendShortcut(_ event: NSEvent) {
        sendKey(event, isDown: true, characters: event.charactersIgnoringModifiers)
        // AppKit never delivers key-up while Command is held.
        if event.modifierFlags.contains(.command) { sendKey(event, isDown: false) }
    }

    private func sendPendingKey(text: String? = nil) {
        guard let event = pendingKey else { return }
        pendingKey = nil
        sendKey(event, isDown: true, characters: text)
    }

    private func sendKey(_ event: NSEvent, isDown: Bool, characters: String? = nil) {
        send(.key(KeyInput(windowID: windowID, keyCode: event.keyCode, isDown: isDown, modifiers: flags(event), characters: characters)))
    }

    /// `NSEvent` and `CGEvent` use the same bits for these flags.
    private func flags(_ event: NSEvent) -> UInt64 {
        UInt64(event.modifierFlags.intersection(.deviceIndependentFlagsMask).rawValue)
    }
}

// MARK: Input methods

extension RemoteView: @preconcurrency NSTextInputClient {
    func insertText(_ string: Any, replacementRange: NSRange) {
        markedText = ""
        let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        guard !text.isEmpty else { return }
        if pendingKey != nil { return sendPendingKey(text: text) }
        // No key behind it: the emoji picker, dictation, or a second piece of the same composition.
        for isDown in [true, false] {
            send(.key(KeyInput(windowID: windowID, keyCode: 0, isDown: isDown, modifiers: 0, characters: isDown ? text : nil)))
        }
    }

    /// Return, Tab, Delete, arrows and so on: the remote app decides what they do.
    override func doCommand(by selector: Selector) { sendPendingKey() }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        markedText = (string as? NSAttributedString)?.string ?? string as? String ?? ""
    }

    func unmarkText() { markedText = "" }
    func hasMarkedText() -> Bool { !markedText.isEmpty }
    func markedRange() -> NSRange { hasMarkedText() ? NSRange(location: 0, length: markedText.utf16.count) : NSRange(location: NSNotFound, length: 0) }
    func selectedRange() -> NSRange { NSRange(location: markedText.utf16.count, length: 0) }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    /// Where input method windows appear. The remote caret's position isn't known, so use the pointer.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        NSRect(origin: NSEvent.mouseLocation, size: NSSize(width: 1, height: 16))
    }
}
