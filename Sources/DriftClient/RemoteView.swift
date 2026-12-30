import AppKit
import CoreImage
import CoreVideo
import DriftCore
import SwiftUI

/// Shows one remote window's video and reports input over it.
final class RemoteView: NSView {
    let windowID: UInt32
    private let isPopup: Bool
    /// Hangs from the top of the screen, where it works while another app is in front.
    private let isInMenuBar: Bool
    private let files: FileTransfers
    private let send: (ClientMessage) -> Void
    private let progressLabel = CATextLayer()
    private var noteTimer: Task<Void, Never>?
    /// For tests.
    var note: String? { progressLabel.isHidden ? nil : progressLabel.string as? String }
    private let waiting = WaitingOverlay()
    /// Whether the other Mac has gone silent.
    var isStalled = false { didSet { if isStalled != oldValue { updateWaiting() } } }
    var waitingReason: WaitingOverlay.Reason? { waiting.reason }
    /// Set while the other Mac shows its lock screen. Nothing is sent to it then.
    var lock: RemoteLock? { didSet { if lock !== oldValue { updateWaiting() } } }
    private var lockCard: NSHostingView<LockCard>?
    /// Asks to unlock the other Mac, and to come back to this window after that.
    var onUnlock: (() -> Void)?
    /// The password field takes the keyboard while it's there.
    private func focusAfterUnlocking() { if window?.firstResponder !== self { window?.makeFirstResponder(self) } }
    /// Agents before version 9 don't answer clicks.
    var expectsClickAnswers = false
    private var clickState: WaitingOverlay.Reason?
    private var clickTimer: Task<Void, Never>?
    /// Files being dragged inside the remote window. They become a drag of this Mac once the pointer leaves it.
    private var remoteDrag: (id: UInt32, files: [DraggedFile])?
    private var takenDrag: (id: UInt32, files: [DraggedFile])?
    private let videoLayer = CALayer()
    private let cornerMask = CAShapeLayer()
    private var cornerRadius: CGFloat = 0
    /// What the picture has around it that isn't shown, in the other Mac's points.
    var margin: CGFloat = 0 {
        didSet {
            guard margin != oldValue else { return }
            // Until the real one is known. Only macOS's own menus have a margin.
            if cornerRadius == 0 { cornerRadius = WindowRules.menuCornerRadius * scale }
            needsLayout = true
        }
    }
    /// Local points per remote point.
    var scale: CGFloat { didSet { if scale != oldValue { placeVideo() } } }
    /// The size of the current video in remote points, like the next two.
    private var pictureSize: CGSize?
    private var pixelsPerPoint = 1.0
    /// The part of the picture the remote window fills, while it is being resized.
    private var contentSize: CGSize?
    /// The agent sends windows of an odd size a pixel bigger or smaller, not stretched (from version 23).
    var hasExactPictures = false { didSet { if hasExactPictures != oldValue { placeVideo() } } }
    var isResizing = false { didSet { if isResizing != oldValue { placeVideo() } } }
    private let decoder = HEVCDecoder()
    /// Kept, or the decoder would draw the next picture into it.
    private var shownPicture: DecodedPicture?
    private var isWaitingForKeyframe = true
    /// Whether there is nothing to see yet, not even a preview. For tests.
    var isEmpty: Bool { videoLayer.contents == nil }
    private var modifiers = ModifierTracker()
    private var pressedButtons: Set<Int> = []
    /// Set once the agent reports a title bar drag; the pointer then moves the local window.
    private var isDraggingWindow = false
    private var dragStart = (mouse: CGPoint.zero, window: CGPoint.zero)
    private var dragMouse = CGPoint.zero
    /// The key press being interpreted by the input method, until it produces something to send.
    private var pendingKey: NSEvent?
    private var markedText = ""

    /// Gets a click on the remote window's red or yellow button, to pass on once this window is out of the way.
    var onButton: ((WindowButton, [ClientMessage]) -> Void)?
    /// The press on one of them, until it's released.
    private var buttonPress: (button: WindowButton, input: ClientMessage)?

    var isMouseDown: Bool { !pressedButtons.isEmpty }

    init(windowID: UInt32, isPopup: Bool = false, isInMenuBar: Bool = false, scale: CGFloat, files: FileTransfers, send: @escaping (ClientMessage) -> Void) {
        self.windowID = windowID
        self.isPopup = isPopup
        self.isInMenuBar = isInMenuBar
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
        // Menus come and go too fast for it.
        if !isPopup {
            host.addSublayer(waiting.layer)
            updateWaiting()
        }
        progressLabel.isHidden = true
        progressLabel.fontSize = 13
        progressLabel.alignmentMode = .center
        progressLabel.foregroundColor = .white
        progressLabel.backgroundColor = CGColor(gray: 0.1, alpha: 0.85)
        progressLabel.cornerRadius = 11
        host.addSublayer(progressLabel)
        if !isInMenuBar { registerForDraggedTypes([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }) }
        // Pop-ups never become key, but menus need the pointer to highlight their items.
        let activity: NSTrackingArea.Options = isInMenuBar ? .activeAlways : isPopup ? .activeInActiveApp : .activeInKeyWindow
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
        let isFirst = shownPicture == nil
        shownPicture = picture
        if isFirst, tellsUncovered { tellUncovered() } else if isFirst { updateWaiting() }
        pictureSize = points(CVPixelBufferGetWidth(picture.buffer), CVPixelBufferGetHeight(picture.buffer))
        contentSize = content.map { points(Int($0.width), Int($0.height)) }
        // The picture and its place change together, or edges would flicker while resizing.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.contents = picture.surface
        placeVideo()
        CATransaction.commit()
    }

    /// Stands in until the video starts, which takes seconds when the remote Mac is busy.
    func showPreview(_ image: NSImage) {
        guard shownPicture == nil, let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        // Blurred, so nobody takes it for the window itself.
        let sharp = CIImage(cgImage: picture)
        let blurred = sharp.clampedToExtent().applyingGaussianBlur(sigma: Double(picture.width) / 120)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.contents = Self.imageContext.createCGImage(blurred, from: sharp.extent) ?? picture
        CATransaction.commit()
    }

    private static let imageContext = CIContext()

    private func updateWaiting() {
        guard !isPopup else { return }
        waiting.show(isStalled ? .stalled : lock != nil ? .locked : shownPicture == nil ? .loading : clickState)
        updateLockCard()
    }

    private func updateLockCard() {
        guard let lock, waiting.reason == .locked else {
            guard let lockCard else { return }
            lockCard.removeFromSuperview()
            self.lockCard = nil
            return focusAfterUnlocking()
        }
        let card = LockCard(lock: lock, isCompact: bounds.width < 290 || bounds.height < 340, openScreen: { [weak self] in self?.onUnlock?() },
                            minimize: { [weak self] in self?.window?.miniaturize(nil) }, close: { [weak self] in self?.window?.close() })
        if let lockCard { lockCard.rootView = card } else {
            let view = NSHostingView(rootView: card)
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            NSLayoutConstraint.activate([view.centerXAnchor.constraint(equalTo: centerXAnchor), view.centerYAnchor.constraint(equalTo: centerYAnchor)])
            // Above the dimming.
            view.layer?.zPosition = 1
            lockCard = view
        }
    }

    /// The remote window's buttons and title bar don't work, but this window still has to get out of the way.
    private func lockedShortcut(_ event: NSEvent) {
        switch (event.modifierFlags.intersection([.command, .control, .option]), event.charactersIgnoringModifiers) {
        case (.command, "w"): window?.close()
        case (.command, "m"): window?.miniaturize(nil)
        default: NSSound.beep()
        }
    }

    /// Says so when a click takes longer than it should.
    private func clickSent() {
        guard expectsClickAnswers else { return }
        show(nil, then: .clicking, after: .milliseconds(400))
    }

    /// The other Mac has passed on the click, or not.
    func clickAnswered(_ problem: ClickProblem?) { show(problem.map { .failed($0) }, then: nil, after: .seconds(4)) }

    func tellUncovered() { show(.uncovered, then: nil, after: .seconds(8)) }
    /// The other Mac's screen was visible already when this window opened. It says so with its first picture: until then it says that it's loading.
    var tellsUncovered = false

    private func show(_ state: WaitingOverlay.Reason?, then next: WaitingOverlay.Reason?, after time: Duration) {
        clickTimer?.cancel()
        clickState = state
        updateWaiting()
        guard state != next else { return clickTimer = nil }
        clickTimer = Task { [weak self] in
            try? await Task.sleep(for: time)
            guard !Task.isCancelled, let self else { return }
            clickState = next
            updateWaiting()
        }
    }

    private func recover() {
        guard !isWaitingForKeyframe else { return }
        isWaitingForKeyframe = true
        send(.requestKeyframe(windowID: windowID))
    }

    // MARK: Focus

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { !isPopup || isInMenuBar }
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
        guard margin == 0 else { return videoLayer.frame = bounds.insetBy(dx: -margin * scale, dy: -margin * scale) }
        guard let pictureSize else { return videoLayer.frame = bounds }
        let isFollowing = contentSize != nil || isResizing
        let picture = CGRect(origin: .zero, size: CGSize(width: pictureSize.width * scale, height: pictureSize.height * scale))
        let keepsSize = hasExactPictures && !isPopup && !isFollowing && WindowRules.keepsSize(picture.size, in: bounds.size, pixel: scale / pixelsPerPoint)
        videoLayer.frame = !keepsSize && (isFollowing || picture.isClose(to: bounds))
            ? WindowRules.placement(of: pictureSize, showing: contentSize ?? pictureSize, in: bounds.size) : picture
    }

    override func layout() {
        super.layout()
        if lock != nil { updateLockCard() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        placeVideo()
        waiting.place(in: bounds, contentsScale: window?.backingScaleFactor ?? 2)
        progressLabel.contentsScale = window?.backingScaleFactor ?? 2
        placeNote()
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
        if lock != nil {
            if phase == .down, event.buttonNumber == 0 { window?.performDrag(with: event) }
            // What was pressed before still has to be let go.
            if phase != .up || !pressedButtons.contains(event.buttonNumber) { return }
        }
        if trackWindowDrag(phase, event) { return }
        if phase == .drag, beginLocalDrag(event) { return }
        if phase == .down || phase == .up { remoteDrag = nil }
        let position = normalized(event)
        // Moves outside the picture would steer the remote cursor onto other windows.
        if phase == .move, !bounds.contains(convert(event.locationInWindow, from: nil)) { return }
        let input = ClientMessage.mouse(MouseInput(
            windowID: windowID, phase: phase, button: phase == .move ? 0 : event.buttonNumber, position: position,
            clickCount: phase == .down || phase == .up ? event.clickCount : 1, modifiers: flags(event)))
        if trackButton(phase, event, input, at: position) { return }
        switch phase {
        case .down: pressedButtons.insert(event.buttonNumber)
        case .up: pressedButtons.remove(event.buttonNumber)
        case .move, .drag: break
        }
        send(input)
        if phase == .down { clickSent() }
    }

    /// Returns true for a click on the red or yellow button. Sent right away, this window would show the remote one shrinking
    /// and only then follow it.
    private func trackButton(_ phase: MouseInput.Phase, _ event: NSEvent, _ input: ClientMessage, at position: CGPoint) -> Bool {
        guard let onButton, event.buttonNumber == 0 else { return false }
        switch phase {
        case .down:
            buttonPress = nil
            // Option-click is for all of the app's windows, which only the app can do.
            guard event.modifierFlags.isDisjoint(with: [.option, .command, .control, .shift]), let button = button(at: position) else { return false }
            buttonPress = (button, input)
            return true
        case .drag, .move:
            return buttonPress != nil
        case .up:
            guard let press = buttonPress else { return false }
            buttonPress = nil
            // Like any button, it does nothing when the pointer leaves it first.
            if button(at: position) == press.button { onButton(press.button, [press.input, input]) }
            return true
        }
    }

    private func button(at position: CGPoint) -> WindowButton? {
        guard let shownPicture, let size = contentSize ?? pictureSize else { return nil }
        let buffer = shownPicture.buffer
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer), rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        return WindowButtons.button(at: CGPoint(x: position.x * size.width, y: position.y * size.height)) { point in
            let x = Int(point.x * pixelsPerPoint), y = Int(point.y * pixelsPerPoint)
            guard point.x >= 0, point.y >= 0, x < width, y < height else { return nil }
            let pixel = base + y * rowBytes + x * 4
            return WindowButtons.Color(red: pixel[2], green: pixel[1], blue: pixel[0])
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard lock == nil else { return }
        // Notched wheels report lines, trackpads report points.
        let unit = event.hasPreciseScrollingDeltas ? 1.0 : 10.0
        let x = event.scrollingDeltaX * unit, y = event.scrollingDeltaY * unit
        guard x != 0 || y != 0 else { return }
        send(.scroll(ScrollInput(windowID: windowID, position: normalized(event), deltaX: x, deltaY: y, modifiers: flags(event))))
    }

    private func normalized(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return normalized(point)
    }

    /// In the whole picture, of which this may only show the middle.
    private func normalized(_ point: CGPoint) -> CGPoint {
        let picture = bounds.insetBy(dx: -margin * scale, dy: -margin * scale)
        return CGPoint(x: (point.x - picture.minX) / max(picture.width, 1), y: (point.y - picture.minY) / max(picture.height, 1))
    }

    // MARK: Keyboard

    /// Shortcuts go out as they are. Everything else passes through the input method first,
    /// so accents, dead keys and Asian input produce the text this Mac's keyboard would.
    override func keyDown(with event: NSEvent) {
        guard lock == nil else { return lockedShortcut(event) }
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
        if Shortcut.isOverview(event) || Shortcut.isSwitcher(event) { return false }
        if lock != nil, event.type == .keyDown, event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock) == .command,
           let edit = window?.firstResponder as? NSText {
            // The menu bar belongs to the remote app, so nothing else would paste from a password manager.
            switch event.charactersIgnoringModifiers {
            case "v": edit.paste(nil)
            case "a": edit.selectAll(nil)
            case "w", "m": lockedShortcut(event)
            default: return false
            }
            return true
        }
        guard event.type == .keyDown, window?.firstResponder === self,
              !event.modifierFlags.isDisjoint(with: [.command, .control]) else { return false }
        sendShortcut(event)
        return true
    }

    private func sendShortcut(_ event: NSEvent) {
        guard lock == nil else { return lockedShortcut(event) }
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
        takenDrag = drag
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

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) { takenDrag = nil }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        (sender.draggingSource as? RemoteView)?.takenDrag != nil || !localFiles(sender).isEmpty ? .copy : []
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { .copy }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let point = convert(sender.draggingLocation, from: nil)
        let position = normalized(point)
        if let source = sender.draggingSource as? RemoteView, let drag = source.takenDrag {
            if source.files === files {
                // From one window to another of the same Mac: the files are already there.
                send(.dropDraggedFiles(dragID: drag.id, windowID: windowID, position: position))
            } else {
                copy(drag.id, drag.files, from: source.files, to: position)
            }
            return true
        }
        let dropped = localFiles(sender)
        guard !dropped.isEmpty else { return false }
        files.upload(dropped, to: windowID, at: position) { [weak self] in self?.showProgress($0) }
        return true
    }

    /// From one remote Mac to another, by way of this one.
    private func copy(_ dragID: UInt32, _ dragged: [DraggedFile], from other: FileTransfers, to position: CGPoint) {
        showProgress(0)
        Task {
            let folder = URL.temporaryDirectory.appending(path: "Driftpanes-\(UUID().uuidString)")
            do {
                var copies: [URL] = []
                for (index, file) in dragged.enumerated() {
                    // A folder each, since two may have the same name.
                    let place = folder.appending(path: "\(index)")
                    try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
                    let copy = place.appending(path: file.safeName)
                    try await other.download(dragID: dragID, index: index, to: copy)
                    copies.append(copy)
                }
                files.upload(copies, to: windowID, at: position) { part in
                    self.showProgress(part)
                    if part == nil { try? FileManager.default.removeItem(at: folder) }
                }
            } catch {
                showProgress(nil)
                try? FileManager.default.removeItem(at: folder)
                other.onProblem("The files couldn't be copied to the other Mac. \(error.localizedDescription)")
            }
        }
    }

    private func localFiles(_ sender: any NSDraggingInfo) -> [URL] {
        sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    private func showProgress(_ part: Double?) {
        showNote(part.map { $0 < 1 ? "Copying… \(Int($0 * 100))%" : "Dropping…" })
    }

    /// Goes away by itself when nothing follows.
    func showNote(_ note: String?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        progressLabel.isHidden = note == nil
        if let note { progressLabel.string = note }
        placeNote()
        CATransaction.commit()
        noteTimer?.cancel()
        guard let note, !note.contains("…") else { return }
        noteTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { self?.showNote(nil) }
        }
    }

    private func placeNote() {
        let text = progressLabel.string as? String ?? ""
        let width = min(max(160, (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width + 32), bounds.width)
        progressLabel.frame = CGRect(x: bounds.midX - width / 2, y: bounds.maxY - 40, width: width, height: 22)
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
