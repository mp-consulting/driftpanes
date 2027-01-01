import AppKit
import ApplicationServices
import DriftCore
import os
import ScreenCaptureKit

/// What a session does with this Mac's mouse, keyboard and windows. Tests only write it down.
protocol InputControl: AnyObject {
    var focusedID: CGWindowID? { get }
    var pressProblem: ClickProblem? { get }
    var pressPoint: CGPoint { get }
    func handle(_ input: MouseInput, in window: WindowTarget) async -> Bool
    func handle(_ input: ScrollInput, in window: WindowTarget) async
    func handle(_ input: KeyInput, in window: WindowTarget) async
    func handOverDrag(of window: WindowTarget) -> Bool
    func focus(_ window: WindowTarget) async
    func resize(_ window: WindowTarget, to size: CGSize) async
    func followResize(_ window: WindowTarget, to size: CGSize) async
    func reach(_ window: WindowTarget, at position: CGPoint) async -> CGPoint?
    func mouse(_ phase: MouseInput.Phase, at point: CGPoint)
    func cancelDrag(at point: CGPoint)
    func unlock(_ user: String, with password: String, on display: WindowCatalog.Display, without apps: [SCRunningApplication]) async -> UnlockProblem?
    func releaseAll()
}

/// Replays the client's mouse and keyboard on this Mac, and moves its windows.
final class RemoteControl: InputControl {
    private let log = Logger(subsystem: "com.mpconsulting.DriftpaneAgent", category: "session")
    private struct TitleBarDrag {
        var id: CGWindowID
        var start: CGRect
        var pressedAt: CGPoint
        /// The client moves its own window now, so the rest of the drag is not replayed here.
        var isHandedOver = false
    }

    /// A window following the client's resize. Through Accessibility, or by a corner held with the mouse.
    private struct LiveResize {
        var id: CGWindowID
        var element: AXUIElement?
        var grip: WindowRules.CornerGrip?
    }

    private(set) var focusedID: CGWindowID?
    private var live: LiveResize?
    /// The newest size for `live`. Older ones are skipped when the app is slow.
    private var liveSize: CGSize?
    private var liveTask: Task<Void, Never>?
    /// Events go into this login session, not in at the hardware level: that belongs to whoever is on the
    /// physical screen, who may be another user when this session is in the background.
    private static let tap = CGEventTapLocation.cgSessionEventTap
    private static let source = {
        let source = CGEventSource(stateID: .combinedSessionState)
        source?.userData = CurtainRules.replayedTag
        return source
    }()
    private var source: CGEventSource? { Self.source }
    /// Whether what is replayed can be told from what someone does here.
    static var tagsInput: Bool { source != nil }
    private var mapper = PointerMapper()
    private var drag: TitleBarDrag?
    /// Key pressed on the client -> key pressed here. They differ when the layouts do.
    private var heldKeys: [UInt16: UInt16] = [:]
    private var heldButtons: Set<Int> = []
    private var lastPoint = CGPoint.zero
    /// Why the last press wasn't passed on.
    private(set) var pressProblem: ClickProblem?
    /// The last window that didn't come to the top, and when.
    private var raiseFailure: (id: CGWindowID, time: ContinuousClock.Instant)?
    /// Where the left button went down.
    private(set) var pressPoint = CGPoint.zero

    // MARK: Mouse

    /// Returns true when the user turned out to be dragging the window by its title bar.
    func handle(_ input: MouseInput, in window: WindowTarget) async -> Bool {
        if input.phase == .down { pressProblem = nil }
        if window.screen == nil, input.phase == .down {
            await focus(window)
            // Not on a lock screen that came up meanwhile.
            guard !Permissions.isLocked else { return false }
            // Another window may still cover this one, and mustn't get the click.
            guard let frame = window.frame else {
                pressProblem = .windowGone
                return false
            }
            let mapper = mapper
            func point(in frame: CGRect) -> CGPoint {
                var copy = mapper
                return copy.location(for: input, frame: frame)
            }
            if !window.isPopup, !Self.isOnTop(window, at: point(in: frame), frame: frame), await !bringToTop(window, at: point) {
                pressProblem = .covered
                return false
            }
        } else if input.phase != .move, input.phase != .down, !heldButtons.contains(input.button) {
            // Belongs to a press that was never replayed.
            return false
        }
        if let drag, drag.isHandedOver, input.phase != .down { return false }
        guard let frame = window.frame else { return false }
        // Whatever gets clicked there comes forward, so no window can be counted on to be in front.
        if window.screen != nil { focusedID = nil }

        let point = mapper.location(for: input, frame: frame)
        switch input.phase {
        case .down:
            heldButtons.insert(input.button)
            if input.button == 0 { pressPoint = point }
            drag = input.button == 0 && !window.isPopup && window.screen == nil ? TitleBarDrag(id: window.id, start: frame, pressedAt: point) : nil
        case .up: heldButtons.remove(input.button)
        case .move, .drag: break
        }
        postMouse(input.phase, button: input.button, at: point, clickCount: input.clickCount, modifiers: input.modifiers)
        return input.phase == .drag && handOverDrag(of: window)
    }

    /// Puts the remote window back where it was and lets the client move its own window instead.
    /// That way the window isn't confined to the remote screen, and moving it has no lag.
    func handOverDrag(of window: WindowTarget) -> Bool {
        guard let start = drag?.start, let pressedAt = drag?.pressedAt, drag?.id == window.id, drag?.isHandedOver == false,
              let current = window.frame, WindowRules.isMoved(from: start, to: current) else { return false }
        drag?.isHandedOver = true
        mapper = PointerMapper()
        let element = element(for: window)
        if heldButtons.remove(0) != nil {
            // Without Accessibility, drag it back.
            if element == nil { postMouse(.drag, button: 0, at: pressedAt, clickCount: 1, modifiers: 0) }
            postMouse(.up, button: 0, at: lastPoint, clickCount: 1, modifiers: 0)
        }
        if let element { Accessibility.set(position: CGPoint(x: start.minX - window.rim, y: start.minY - window.rim), of: element) }
        return true
    }

    func handle(_ input: ScrollInput, in window: WindowTarget) async {
        guard let covered = window.frame else { return }
        if !Self.isReachable(window, at: PointerMapper.point(input.position, in: covered)) {
            // Scrolling sends dozens of these. When it didn't work, the rest mustn't wait for it, too.
            guard raiseFailure.map({ $0.id != window.id || $0.time.duration(to: .now) > .seconds(2) }) ?? true else { return }
            // Another window gets the keyboard by that, so the next key has to ask for its own again.
            if focusedID != window.id { focusedID = nil }
            guard await bringToTop(window, at: { PointerMapper.point(input.position, in: $0) }) else { return }
        }
        // It may have moved on its way.
        guard let frame = window.frame, Self.isReachable(window, at: PointerMapper.point(input.position, in: frame)),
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
        // That takes a moment, and nothing may end up in the password field if the Mac was locked meanwhile.
        guard window.screen != nil || !Permissions.isLocked else { return }
        let flags = CGEventFlags(rawValue: input.modifiers)
        let isShortcut = !flags.isDisjoint(with: [.maskCommand, .maskControl])
        var key = input.keyCode
        if isShortcut, let characters = input.characters, let mapped = KeyboardLayout.current()?.keyCode(for: characters) {
            key = mapped
        }
        heldKeys[input.keyCode] = key
        postKey(key, isDown: true, modifiers: input.modifiers, text: isShortcut ? nil : input.characters)
    }

    /// Types on the lock screen, and nowhere else: whatever is behind it must never get the password.
    func unlock(_ user: String, with password: String, on display: WindowCatalog.Display, without apps: [SCRunningApplication]) async -> UnlockProblem? {
        guard Permissions.canControl, Permissions.canCapture else { return .notAllowed }
        guard Permissions.isLocked else { return nil }
        guard let user = Users.fullName(of: user) else { return .noSuchUser }
        releaseAll()
        guard let display = display.source else { return .notFound }
        let problem = await showPasswordField(of: user, on: display, without: apps)
        guard Permissions.isLocked else { return nil }
        if let problem { return problem }
        // Anything left from an earlier try.
        for _ in 0..<40 { guard await lockScreenKey(51) else { return nil } }
        let layout = KeyboardLayout.current()
        for character in password {
            // The lock screen may go by the key or by the text, so both say the same.
            let stroke = layout?.stroke(for: character)
            guard await lockScreenKey(stroke?.keyCode ?? 0, modifiers: stroke?.modifiers ?? [], text: String(character)) else { return nil }
        }
        guard await lockScreenKey(36) else { return nil }
        for _ in 0..<60 {
            try? await Task.sleep(for: .milliseconds(100))
            if !Permissions.isLocked { return nil }
            if !Permissions.isOnScreen { return .otherSession }
        }
        return .stillLocked
    }

    /// Goes from wherever the lock screen is to the password field of this user. Returns why if it doesn't get there.
    private func showPasswordField(of user: String, on display: SCDisplay, without apps: [SCRunningApplication]) async -> UnlockProblem? {
        let users = Users.all.map(\.name)
        var way = LockScreenWay(to: user, among: users)
        // A busy Mac takes seconds to read each picture. The client waits longer than this (`RemoteLock.patience`).
        let end = ContinuousClock.now + .seconds(75)
        search: for _ in 0..<18 where ContinuousClock.now < end {
            guard !Task.isCancelled, Permissions.isLocked else { return .notFound }
            guard let picture = await Thumbnail.picture(of: display, without: apps) else {
                // The screen may still be coming on.
                way.missed()
                try? await Task.sleep(for: .milliseconds(1000))
                continue
            }
            let labels = await LockScreen.read(picture, users: users)
            let move = way.next(seeing: labels)
            // Not what is written there: that's names.
            log.notice("Lock screen: \(move.rawValue, privacy: .public), \(labels.count) texts, \(picture.width)×\(picture.height)")
            guard Permissions.isLocked else { return .notFound }
            switch move {
            case .type: return nil
            case .giveUp: break search
            case .wait: break
            case .click: clickLockScreen(way.target, of: display)
            case .clearAndClickBeside:
                for _ in 0..<40 { guard await lockScreenKey(51) else { return .notFound } }
                clickLockScreen(Self.beside, of: display)
            case .clickBeside: clickLockScreen(Self.beside, of: display)
            case .escape: guard await lockScreenKey(53) else { return .notFound }
            }
            try? await Task.sleep(for: .milliseconds(move == .wait ? 250 : 1000))
        }
        return way.wasRefused ? .switchRefused : way.wasUnclear ? .unclear : .notFound
    }

    private static let beside = CGPoint(x: 0.2, y: 0.5)

    private func clickLockScreen(_ point: CGPoint, of display: SCDisplay) {
        let point = CGPoint(x: display.frame.minX + point.x * display.frame.width, y: display.frame.minY + point.y * display.frame.height)
        for phase in [MouseInput.Phase.move, .down, .up] { postMouse(phase, button: 0, at: point, clickCount: 1, modifiers: 0) }
    }

    /// False once the Mac isn't locked any more.
    private func lockScreenKey(_ key: UInt16, modifiers: CGEventFlags = [], text: String? = nil) async -> Bool {
        guard !Task.isCancelled, Permissions.isLocked else { return false }
        postKey(key, isDown: true, modifiers: modifiers.rawValue, text: text)
        postKey(key, isDown: false, modifiers: modifiers.rawValue)
        try? await Task.sleep(for: .milliseconds(12))
        return true
    }

    /// Nothing may stay pressed after the client loses focus or disconnects.
    func releaseAll() {
        for key in heldKeys.values { postKey(key, isDown: false, modifiers: 0) }
        for button in heldButtons { postMouse(.up, button: button, at: lastPoint, clickCount: 1, modifiers: 0) }
        heldKeys = [:]
        heldButtons = []
        mapper = PointerMapper()
        drag = nil
        live = nil
        liveSize = nil
        focusedID = nil
    }

    // MARK: Windows

    func focus(_ window: WindowTarget) async {
        // Raising anything would close an open menu.
        guard !window.isPopup, window.screen == nil else { return }
        let isInFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid
        // A minimized window can still be the one that had focus last.
        let isOnScreen = WindowInfo.onScreen().contains { $0.id == window.id }
        guard focusedID != window.id || !isInFront || !isOnScreen else { return }
        if let element = element(for: window) {
            if Accessibility.value(kAXMinimizedAttribute, of: element) as? Bool == true {
                Accessibility.set(kAXMinimizedAttribute, of: element, to: kCFBooleanFalse)
            }
            AXUIElementPerformAction(element, kAXRaiseAction as CFString)
            Accessibility.set(kAXMainAttribute, of: element, to: kCFBooleanTrue)
            Accessibility.set(kAXFrontmostAttribute, of: Accessibility.app(window.pid), to: kCFBooleanTrue)
        } else {
            if !isOnScreen { await WindowServer.restore(window) }
            await WindowServer.raise(window)
        }
        let isNew = focusedID != window.id
        focusedID = window.id
        // Give the window server time to reorder, or the first click lands on the window that was on top.
        try? await Task.sleep(for: .milliseconds(60))
        // Keys go to the app in front, and a busy one takes a while to get there. Once per window: some never do.
        for _ in 0..<20 where isNew && NSWorkspace.shared.frontmostApplication?.processIdentifier != window.pid {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Puts the window on top of all others and waits until it's there: an app that has just started or is busy takes a second.
    /// False if something else still covers it at `point`, which gets the window's frame.
    private func bringToTop(_ window: WindowTarget, at point: (CGRect) -> CGPoint) async -> Bool {
        let start = ContinuousClock.now
        await WindowServer.raise(window)
        var hasAskedAgain = false
        while true {
            guard let frame = window.frame else { return false }
            let place = point(frame)
            switch RaiseRules.next(isOnTop: Self.isOnTop(window, at: place, frame: frame), isReachable: Self.isReachable(window, at: place),
                                   waited: start.duration(to: .now), hasAskedAgain: hasAskedAgain) {
            case .done:
                raiseFailure = nil
                // The Mac may have been locked meanwhile, and the lock screen lies above everything.
                return !Permissions.isLocked
            case .giveUp:
                raiseFailure = (window.id, .now)
                log.notice("A window didn't come to the top")
                return false
            case .askAgain:
                hasAskedAgain = true
                // Its app may already be active, with another app's window still above it.
                if let element = element(for: window) { AXUIElementPerformAction(element, kAXRaiseAction as CFString) }
                await WindowServer.raise(window)
            case .wait: break
            }
            try? await Task.sleep(for: .milliseconds(40))
        }
    }

    /// Follows a resize that is still going on. `resize` ends it.
    func followResize(_ window: WindowTarget, to size: CGSize) async {
        guard size.width >= 1, size.height >= 1 else { return }
        if live?.id != window.id {
            await endLiveResize()
            guard await beginLiveResize(window) else { return }
        }
        guard let live else { return }
        guard let element = live.element else {
            guard let grip = live.grip else { return }
            return mouse(.drag, at: grip.target(for: size))
        }
        liveSize = size
        guard liveTask == nil else { return }
        liveTask = Task {
            while let size = liveSize {
                liveSize = nil
                Accessibility.set(size: size, of: element)
                // Lets newer sizes in.
                try? await Task.sleep(for: .milliseconds(5))
            }
            liveTask = nil
        }
    }

    private func beginLiveResize(_ window: WindowTarget) async -> Bool {
        await focus(window)
        guard heldButtons.isEmpty, let frame = WindowInfo.frame(of: window.id) else { return false }
        var resize = LiveResize(id: window.id, element: element(for: window))
        if resize.element == nil, let grip = WindowRules.CornerGrip(frame: frame, screen: Self.screen) {
            let handle = grip.handle, probe = CGPoint(x: handle.x - 8, y: handle.y - 8)
            // Raising takes a third of a second, so only if needed.
            if !Self.isOnTop(window, at: probe, frame: frame) { _ = await bringToTop(window) { _ in probe } }
            if Self.isReachable(window, at: probe), !Permissions.isLocked {
                resize.grip = grip
                mouse(.move, at: handle)
                try? await Task.sleep(for: .milliseconds(30))
                heldButtons.insert(0)
                mouse(.down, at: handle)
                // Apps count from the first movement, so that one goes nowhere.
                try? await Task.sleep(for: .milliseconds(15))
                mouse(.drag, at: handle)
                try? await Task.sleep(for: .milliseconds(15))
            }
        }
        live = resize
        return true
    }

    private func endLiveResize() async {
        guard let ended = live else { return }
        live = nil
        liveSize = nil
        await liveTask?.value
        guard ended.grip != nil, heldButtons.remove(0) != nil else { return }
        try? await Task.sleep(for: .milliseconds(40))
        mouse(.up, at: lastPoint)
        try? await Task.sleep(for: .milliseconds(60))
    }

    /// Without the menu bar and the Dock: an edge below the Dock can't be grabbed, the Dock would get the click.
    private static var screen: CGRect { screens.first ?? CGDisplayBounds(CGMainDisplayID()) }

    /// The usable part of every display, the main one first. Global points from the top left.
    private static var screens: [CGRect] {
        let all = NSScreen.screens
        guard let main = all.first else { return [] }
        return all.map { CGRect(x: $0.visibleFrame.minX, y: main.frame.maxY - $0.visibleFrame.maxY, width: $0.visibleFrame.width, height: $0.visibleFrame.height) }
    }

    func resize(_ window: WindowTarget, to size: CGSize) async {
        guard size.width >= 1, size.height >= 1 else { return }
        if live?.id == window.id, live?.grip != nil { await followResize(window, to: size) }
        await endLiveResize()
        if let element = element(for: window) {
            if let frame = WindowInfo.frame(of: window.id), let screen = Self.screens.first(where: { $0.contains(CGPoint(x: frame.midX, y: frame.midY)) }) {
                let origin = WindowRules.origin(of: frame, for: size, screen: screen)
                if origin != frame.origin { Accessibility.set(position: origin, of: element) }
            }
            return Accessibility.set(size: size, of: element)
        }
        // Following along may already have done it.
        if let frame = WindowInfo.frame(of: window.id), WindowRules.edgeDrags(from: frame, to: size, screen: Self.screen).isEmpty { return }
        await focus(window)
        await WindowServer.raise(window)
        // A busy app can miss the last movement, so look and correct.
        var failures = 0
        for _ in 0..<4 {
            guard heldButtons.isEmpty, let frame = WindowInfo.frame(of: window.id) else { return }
            let steps = WindowRules.edgeDrags(from: frame, to: size, screen: Self.screen)
            for step in steps {
                guard let now = WindowInfo.frame(of: window.id) else { return }
                await dragEdge(step, of: now, window: window)
            }
            if steps.isEmpty { return }
            // The app won't go any further, unless it was just too busy to notice.
            if WindowInfo.frame(of: window.id)?.size == frame.size {
                failures += 1
                if failures == 2 { return }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    /// Resizes the way a person would. Slow enough for the app to follow, and it always lets go.
    private func dragEdge(_ step: WindowRules.EdgeDrag, of frame: CGRect, window: WindowTarget) async {
        let start = step.handle(of: frame)
        guard !Permissions.isLocked, Self.isReachable(window, at: step.probe(of: frame)) else { return }
        let end = CGPoint(x: start.x + step.offset.dx, y: start.y + step.offset.dy)
        postMouse(.move, button: 0, at: start, clickCount: 1, modifiers: 0)
        try? await Task.sleep(for: .milliseconds(60))
        postMouse(.down, button: 0, at: start, clickCount: 1, modifiers: 0)
        let first = CGPoint(x: start.x + step.runUp.dx, y: start.y + step.runUp.dy)
        for index in 0...6 {
            try? await Task.sleep(for: .milliseconds(15))
            let part = CGFloat(index) / 6
            postMouse(.drag, button: 0, at: CGPoint(x: first.x + (end.x - first.x) * part, y: first.y + (end.y - first.y) * part),
                      clickCount: 1, modifiers: 0)
        }
        // Still holding the edge, look where it is and put it right.
        var point = end
        for _ in 0..<5 {
            try? await Task.sleep(for: .milliseconds(80))
            guard let now = WindowInfo.frame(of: window.id) else { break }
            let rest = step.correction(from: frame, now: now)
            let next = CGPoint(x: min(max(point.x + rest.dx, Self.screen.minX), Self.screen.maxX - 1),
                               y: min(max(point.y + rest.dy, Self.screen.minY), Self.screen.maxY - 1))
            guard abs(rest.dx) >= 1 || abs(rest.dy) >= 1, next != point else { break }
            point = next
            postMouse(.drag, button: 0, at: point, clickCount: 1, modifiers: 0)
        }
        postMouse(.up, button: 0, at: point, clickCount: 1, modifiers: 0)
        try? await Task.sleep(for: .milliseconds(80))
    }

    /// True when the topmost ordinary window at `point` belongs to the window's app.
    static func isReachable(_ window: WindowTarget, at point: CGPoint) -> Bool {
        window.isPopup || window.screen != nil || topWindow(at: point, for: window)?.pid == window.pid
    }

    /// Its own overlays, such as the window buttons, count as part of it.
    private static func isOnTop(_ window: WindowTarget, at point: CGPoint, frame: CGRect) -> Bool {
        guard let top = topWindow(at: point, for: window) else { return false }
        return top.id == window.id || (top.pid == window.pid && WindowRules.isOverlay(top.frame, on: frame))
    }

    private static func topWindow(at point: CGPoint, for window: WindowTarget) -> WindowInfo? {
        WindowInfo.top(of: WindowInfo.onScreen(), at: point, for: window.id)
    }

    private func element(for window: WindowTarget) -> AXUIElement? {
        WindowInfo.frame(of: window.id).flatMap { Accessibility.window(pid: window.pid, frame: $0, title: window.title) }
    }

    // MARK: File drags

    /// Brings the window forward and returns the global point, or `nil` if something else covers it.
    func reach(_ window: WindowTarget, at position: CGPoint) async -> CGPoint? {
        guard !Permissions.isLocked else { return nil }
        await focus(window)
        if !window.isPopup, window.screen == nil, await !bringToTop(window, at: { PointerMapper.point(position, in: $0) }) { return nil }
        guard let frame = window.frame else { return nil }
        let point = PointerMapper.point(position, in: frame)
        return Self.isReachable(window, at: point) ? point : nil
    }

    /// The left button at a global point, for drags that don't come straight from the client's mouse.
    func mouse(_ phase: MouseInput.Phase, at point: CGPoint) {
        postMouse(phase, button: 0, at: point, clickCount: 1, modifiers: 0)
    }

    /// Escape ends a drag without a drop. The button comes up where the drag began, so nothing else gets it.
    func cancelDrag(at point: CGPoint) {
        for isDown in [true, false] { postKey(53, isDown: isDown, modifiers: 0) }
        postMouse(.drag, button: 0, at: point, clickCount: 1, modifiers: 0)
        postMouse(.up, button: 0, at: point, clickCount: 1, modifiers: 0)
        heldButtons.remove(0)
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
