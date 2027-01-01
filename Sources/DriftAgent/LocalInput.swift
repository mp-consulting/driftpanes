import AppKit
import DriftCore

/// When this Mac's own keyboard, mouse or trackpad were last used. Only the time is kept, never what it was.
final class LocalInput {
    static let shared = LocalInput()
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var watchers = 0
    private var last: ContinuousClock.Instant?

    /// `nil` if nobody was seen, or if the displays show another user's session.
    var sinceLast: Duration? {
        // Again, in case Accessibility was allowed meanwhile.
        if watchers > 0, tap == nil { start() }
        // The session is asked only when it matters.
        guard let last, .now - last < Presence.stay, Permissions.isOnScreen else { return nil }
        return .now - last
    }

    /// Once per session, and once more when it ends.
    func watch(_ isOn: Bool) {
        watchers = max(0, watchers + (isOn ? 1 : -1))
        if watchers > 0 { start() } else { stop() }
    }

    private func start() {
        // Without its tag, what the agent replays would look like someone here.
        guard tap == nil, Permissions.canControl, RemoteControl.tagsInput else { return }
        let callback: CGEventTapCallBack = { _, type, event, info in
            let input = Unmanaged<LocalInput>.fromOpaque(info!).takeUnretainedValue()
            let tag = event.getIntegerValueField(.eventSourceUserData)
            // Taps of the main run loop are called on the main thread.
            MainActor.assumeIsolated { input.sees(type, tag: tag) }
            return Unmanaged.passUnretained(event)
        }
        let kinds: [CGEventType] = [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown, .mouseMoved, .leftMouseDragged, .scrollWheel]
        // Listening holds up nothing, but macOS would ask for Input Monitoring if that isn't allowed. Accessibility is enough for the other kind.
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: CGPreflightListenEventAccess() ? .listenOnly : .defaultTap,
                                          eventsOfInterest: kinds.reduce(0) { $0 | 1 << CGEventMask($1.rawValue) }, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        self.tap = tap
        tapSource = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), tapSource, .commonModes)
        // What was before the tap: the hardware's own count, which may include what the agent replayed for an earlier client.
        let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
        last = idle >= 0 && idle < Double(Presence.stay.components.seconds) ? .now - .seconds(idle) : nil
    }

    private func stop() {
        if let tap { CFMachPortInvalidate(tap) }
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        (tap, tapSource, last) = (nil, nil, nil)
    }

    private func sees(_ type: CGEventType, tag: Int64) {
        // macOS turns off a tap that was slow once.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        // What the client does arrives here too.
        if tag != CurtainRules.replayedTag { last = .now }
    }
}
