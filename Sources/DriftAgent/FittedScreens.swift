import CoreGraphics
import DriftCore

/// Gives displays of this Mac the size the client asks for while it shows their whole screen, but never under the eyes of someone who is using this Mac.
final class FittedScreens {
    private let peer: PeerConnection
    private let system: AgentSystem
    private let windows: FloatedWindows
    private let note: (ActivityEvent.Kind, String) -> Void
    /// The sizes the client asked for, by whole screen. They wait while someone here keeps the display as it is.
    private var wished: [CGWindowID: CGSize] = [:]
    /// The displays that have such a size now: never without a wish.
    private var fitted: [CGWindowID: CGDirectDisplayID] = [:]
    private var lastFit: ContinuousClock.Instant?
    /// A display changes its size.
    var onChange: () -> Void = {}

    init(peer: PeerConnection, system: AgentSystem, windows: FloatedWindows, note: @escaping (ActivityEvent.Kind, String) -> Void) {
        self.peer = peer
        self.system = system
        self.windows = windows
        self.note = note
        system.watchLocalInput(true)
    }

    func end() {
        forgetAll()
        system.watchLocalInput(false)
    }

    /// Every display gets its own size back.
    func forgetAll() { wished.keys.forEach(forget) }

    /// True if the windows have to be listed again.
    func ask(_ id: CGWindowID, for size: CGSize) -> Bool {
        guard windows.isStreaming(id), ScreenMode.isPossible(size), windows.catalog.display(id) != nil else { return false }
        wished[id] = size
        return follow(.asked, for: [id])
    }

    /// The client no longer wants another size, or no longer shows that screen.
    func forget(_ id: CGWindowID) {
        wished[id] = nil
        giveBack(id)
    }

    /// The client's pointer is over a window. True if the windows have to be listed again.
    func pointerMoved() -> Bool { wished.count > fitted.count && follow(.pointerMoved, for: wished.keys.sorted()) }

    /// Now and then: someone may have sat down at this Mac.
    func look() {
        if !fitted.isEmpty { _ = follow(.look, for: fitted.keys.sorted()) }
    }

    private func follow(_ moment: ScreenWish.Moment, for ids: [CGWindowID]) -> Bool {
        let isSomeoneHere = Presence.isThere(sinceInput: system.sinceLocalInput(), sinceChange: lastFit.map { .now - $0 })
        var isChanged = false
        for id in ids {
            switch ScreenWish.step(at: moment, isFitted: fitted[id] != nil, isSomeoneThere: isSomeoneHere) {
            case .fit: if fit(id) { isChanged = true }
            case .keep:
                giveBack(id)
                note(.screen, "Kept the size of the screen: someone is using this Mac")
                peer.send(.screenKept(windowID: id))
            case .wait: break
            }
        }
        return isChanged
    }

    /// False if there was nothing to try.
    private func fit(_ id: CGWindowID) -> Bool {
        guard windows.isStreaming(id) else {
            wished[id] = nil
            return false
        }
        guard let size = wished[id], let display = windows.catalog.display(id) else { return false }
        let isFitted = system.fitScreen(display.id, size)
        if isFitted {
            fitted[id] = display.id
            lastFit = .now
            onChange()
            note(.screen, "Changed the size of the screen")
        } else {
            wished[id] = nil
        }
        peer.send(.screenFitted(windowID: id, isFitted: isFitted))
        return true
    }

    private func giveBack(_ id: CGWindowID) {
        guard let display = fitted.removeValue(forKey: id) else { return }
        onChange()
        _ = system.fitScreen(display, nil)
        note(.screen, "Brought back the size of the screen")
    }
}
