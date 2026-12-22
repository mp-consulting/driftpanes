import AppKit
import CoreVideo
import DriftCore

/// Shows one remote window's video and reports input over it.
final class RemoteView: NSView {
    private let windowID: UInt32
    private let isPopup: Bool
    private let files: FileTransfers
    private let send: (Message) -> Void
    private let progressLabel = CATextLayer()
    /// Files being dragged inside the remote window. They become a drag of this Mac once the pointer leaves it.
    private var remoteDrag: (id: UInt32, files: [DraggedFile])?
    private var takenDragID: UInt32?
    private let videoLayer = CALayer()
    private let cornerMask = CAShapeLayer()
    private var cornerRadius: CGFloat = 0
    /// Local points per remote point.
    var scale: CGFloat { didSet { if scale != oldValue { placeVideo() } } }
    /// The size of the current video in remote points, like the next two.
    private var pictureSize: CGSize?
    private var pixelsPerPoint = 1.0
    /// The part of the picture the remote window fills, while it is being resized.
    private var contentSize: CGSize?
    var isResizing = false { didSet { if isResizing != oldValue { placeVideo() } } }
    private let decoder = HEVCDecoder()
    /// Kept, or the decoder would draw the next picture into it.
    private var shownPicture: DecodedPicture?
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

    init(windowID: UInt32, isPopup: Bool = false, scale: CGFloat, files: FileTransfers, send: @escaping (Message) -> Void) {
        self.windowID = windowID
        self.isPopup = isPopup
        self.scale = scale
        self.files = files
        self.send = send
        super.init(frame: .zero)
        videoLayer.contentsGravity = .resize
        videoLayer.backgroundColor = NSColor.windowBackgroundColor.cgColor
        let host = CALayer()
        host.addSublayer(videoLayer)
        host.mask = cornerMask
        host.backgroundColor = NSColor.windowBackgroundColor.cgColor
        layer = host
        wantsLayer = true
        progressLabel.isHidden = true
        progressLabel.fontSize = 13
        progressLabel.alignmentMode = .center
        progressLabel.foregroundColor = .white
        progressLabel.backgroundColor = CGColor(gray: 0.1, alpha: 0.85)
        progressLabel.cornerRadius = 11
        host.addSublayer(progressLabel)
        registerForDraggedTypes([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        // Pop-ups never become key, but menus need the pointer to highlight their items.
        let activity: NSTrackingArea.Options = isPopup ? .activeInActiveApp : .activeInKeyWindow
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .inVisibleRect, activity], owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used from a nib") }

    // MARK: Video

    func setParameterSets(_ sets: [Data], pixelsPerPoint: Double) {
        do {
            try decoder.setParameterSets(sets)
            self.pixelsPerPoint = max(pixelsPerPoint, 0.1)
        } catch { recover() }
    }

    func show(_ frame: VideoFrame) {
        guard frame.isKeyframe || !isWaitingForKeyframe else { return }
        do {
            let content = frame.content, pixelsPerPoint = pixelsPerPoint
            try decoder.decode(frame.data) { [weak self] picture in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        guard let picture else { return self.recover() }
                        self.show(picture, content: content, pixelsPerPoint: pixelsPerPoint)
                    }
                }
            }
            isWaitingForKeyframe = false
        } catch {
            recover()
        }
    }

    private func show(_ picture: DecodedPicture, content: VideoFrame.Content?, pixelsPerPoint: Double) {
        func points(_ width: Int, _ height: Int) -> CGSize { CGSize(width: Double(width) / pixelsPerPoint, height: Double(height) / pixelsPerPoint) }
        shownPicture = picture
        pictureSize = points(CVPixelBufferGetWidth(picture.buffer), CVPixelBufferGetHeight(picture.buffer))
        contentSize = content.map { points(Int($0.width), Int($0.height)) }
        // The picture and its place change together, or edges would flicker while resizing.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.contents = picture.surface
        placeVideo()
        CATransaction.commit()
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
        cornerRadius = radius
        needsLayout = true
    }

    /// While the user resizes, the picture always fills the window: the remote one is only a moment behind, so it hardly stretches.
    /// After a window manager's jump it can be far off for a second. Then the picture keeps its size.
    private func placeVideo() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let pictureSize else { return videoLayer.frame = bounds }
        let isFollowing = contentSize != nil || isResizing
        let picture = CGRect(origin: .zero, size: CGSize(width: pictureSize.width * scale, height: pictureSize.height * scale))
        videoLayer.frame = isFollowing || picture.isClose(to: bounds)
            ? WindowRules.placement(of: pictureSize, showing: contentSize ?? pictureSize, in: bounds.size) : picture
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        placeVideo()
        progressLabel.contentsScale = window?.backingScaleFactor ?? 2
        progressLabel.frame = CGRect(x: bounds.midX - 80, y: bounds.maxY - 40, width: 160, height: 22)
        cornerMask.frame = bounds
        let radius = min(cornerRadius, bounds.width / 2, bounds.height / 2)
        cornerMask.path = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        CATransaction.commit()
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
        if phase == .drag, beginLocalDrag(event) { return }
        if phase == .down || phase == .up { remoteDrag = nil }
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
        // Left to this app's own menu.
        if Shortcut.isOverview(event) { return false }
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

// MARK: Dragging files

extension RemoteView: NSDraggingSource {
    func remoteDragStarted(_ id: UInt32, files: [DraggedFile]) {
        if isMouseDown { remoteDrag = (id, files) }
    }

    /// Returns true once the drag belongs to this Mac.
    private func beginLocalDrag(_ event: NSEvent) -> Bool {
        let point = convert(event.locationInWindow, from: nil)
        guard let drag = remoteDrag, event.buttonNumber == 0, !bounds.contains(point) else { return false }
        remoteDrag = nil
        pressedButtons.remove(0)
        takenDragID = drag.id
        send(.takeFileDrag(id: drag.id))
        let items = drag.files.enumerated().map { index, file in
            let promise = RemoteFilePromise(dragID: drag.id, index: index, file: file, transfers: files)
            let item = NSDraggingItem(pasteboardWriter: promise.provider())
            item.setDraggingFrame(CGRect(x: point.x - 16 + CGFloat(index * 4), y: point.y - 16 + CGFloat(index * 4), width: 32, height: 32),
                                  contents: promise.icon)
            return item
        }
        beginDraggingSession(with: items, event: event, source: self)
        return true
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) { takenDragID = nil }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        (sender.draggingSource as? RemoteView)?.takenDragID != nil || !localFiles(sender).isEmpty ? .copy : []
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { .copy }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let point = convert(sender.draggingLocation, from: nil)
        let position = CGPoint(x: point.x / max(bounds.width, 1), y: point.y / max(bounds.height, 1))
        // From one remote window to another: the files are already there.
        if let dragID = (sender.draggingSource as? RemoteView)?.takenDragID {
            send(.dropDraggedFiles(dragID: dragID, windowID: windowID, position: position))
            return true
        }
        let dropped = localFiles(sender)
        guard !dropped.isEmpty else { return false }
        files.upload(dropped, to: windowID, at: position) { [weak self] in self?.showProgress($0) }
        return true
    }

    private func localFiles(_ sender: any NSDraggingInfo) -> [URL] {
        sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    private func showProgress(_ part: Double?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        progressLabel.isHidden = part == nil
        if let part { progressLabel.string = part < 1 ? "Copying… \(Int(part * 100))%" : "Dropping…" }
        CATransaction.commit()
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

extension CGRect {
    /// Video has even dimensions, so a point or two is no difference.
    fileprivate func isClose(to other: CGRect) -> Bool { abs(width - other.width) <= 2 && abs(height - other.height) <= 2 }
}
