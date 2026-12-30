import AppKit
import DriftCore
import Observation

/// The windows of one Mac that are open here.
@Observable
final class FloatingWindows {
    private(set) var ids: Set<UInt32> = []
    @ObservationIgnored private(set) var controllers: [UInt32: RemoteWindowController] = [:]
    @ObservationIgnored private(set) var focusedID: UInt32?
    /// The window that tells about copied files.
    @ObservationIgnored private weak var notedView: RemoteView?
    @ObservationIgnored private let files: FileTransfers

    @ObservationIgnored var send: (ClientMessage) -> Void = { _ in }
    /// Before a new one shows anything.
    @ObservationIgnored var prepare: (RemoteWindowController) -> Void = { _ in }
    /// Its video has been asked for.
    @ObservationIgnored var onStart: (RemoteWindowController) -> Void = { _ in }
    /// One opened or closed.
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored var onFocus: (UInt32) -> Void = { _ in }
    /// The one with the keyboard has closed.
    @ObservationIgnored var onFocusLost: () -> Void = {}

    init(files: FileTransfers) { self.files = files }

    /// Someone at the other Mac ended the black screen. Windows that open from then on say so.
    var isUncovered = false

    @discardableResult
    func open(_ window: RemoteWindow, at place: WindowPlace? = nil) -> RemoteWindowController {
        let id = window.id
        let controller = RemoteWindowController(
            window,
            files: files,
            send: { [weak self] in self?.send($0) },
            onFocus: { [weak self] in
                self?.focusedID = id
                self?.onFocus(id)
            },
            onClose: { [weak self] in self?.closed(id) })
        controllers[id] = controller
        controller.view(for: id)?.tellsUncovered = isUncovered
        prepare(controller)
        ids.insert(id)
        onChange()
        send(.startStream(windowID: id))
        // First, because a whole screen can take the shape of the screen it's on here.
        if let place { controller.showInBackground(at: place) }
        onStart(controller)
        return controller
    }

    private func closed(_ id: UInt32) {
        controllers[id] = nil
        ids.remove(id)
        if focusedID == id { loseFocus() }
        onChange()
        send(.stopStream(windowID: id))
    }

    /// Opens it here first if need be.
    func bringToFront(_ window: RemoteWindow) {
        if let controller = controllers[window.id] { controller.bringToFront() } else { open(window).show() }
    }

    func toggle(_ window: RemoteWindow) {
        if let controller = controllers[window.id] { controller.close() } else { open(window).show() }
    }

    /// Behind the others, without the keyboard.
    func openInBackground(_ window: RemoteWindow) { open(window).showInBackground(position: controllers.count - 1) }

    /// The same where it was before. One that is open already goes there.
    func openInBackground(_ window: RemoteWindow, at place: WindowPlace) {
        if let controller = controllers[window.id] { controller.showInBackground(at: place) } else { open(window, at: place) }
    }

    /// Of the open windows, from back to front. Minimized ones come first.
    var places: [WindowPlace] {
        guard !controllers.isEmpty else { return [] }
        let front = Dictionary(NSApplication.shared.orderedWindows.enumerated().map { (ObjectIdentifier($1), $0) }, uniquingKeysWith: min)
        func depth(_ controller: RemoteWindowController) -> (Int, UInt32) { (front[ObjectIdentifier(controller.window)] ?? .max, controller.id) }
        return controllers.values.sorted { depth($0) > depth($1) }.compactMap(\.place)
    }

    func closeAll() {
        controllers.values.forEach { $0.close() }
        controllers = [:]
        ids = []
        // The menus may belong to a window of another Mac.
        if focusedID != nil { loseFocus() }
    }

    private func loseFocus() {
        focusedID = nil
        onFocusLost()
    }

    func forgetFocus() { focusedID = nil }

    // MARK: What arrives for them

    /// Also of a pop-up.
    func view(for id: UInt32) -> RemoteView? {
        controllers[id]?.view(for: id) ?? controllers.values.lazy.compactMap { $0.view(for: id) }.first
    }

    /// Without pop-ups.
    func forEachView(_ body: (RemoteView) -> Void) { for (id, controller) in controllers { controller.view(for: id).map(body) } }

    /// Those that are gone there close here.
    func update(_ windows: [RemoteWindow]) {
        let byID = Dictionary(windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (id, controller) in controllers {
            if let window = byID[id] { controller.update(window) } else { controller.close() }
        }
    }

    func updatePopups(_ popups: [Popup]) {
        for (id, controller) in controllers { controller.updatePopups(popups.filter { $0.parentID == id }) }
    }

    func setCornerRadius(_ radius: Double, for id: UInt32) {
        controllers.values.first { $0.view(for: id) != nil }?.setCornerRadius(radius, for: id)
    }

    /// In the window with the keyboard. `nil` takes it away.
    func showNote(_ note: String?) {
        let view = focusedID.flatMap { controllers[$0]?.view(for: $0) }
        if notedView !== view { notedView?.showNote(nil) }
        notedView = view
        view?.showNote(note)
    }
}
