import AppKit
import DriftCore
import Observation
import SwiftUI

/// ⌘Tab for the windows of all connected Macs, with a search. Opens over any app without activating this one.
final class WindowSwitcher: NSObject, NSWindowDelegate {
    private final class Panel: NSPanel {
        var onKey: (NSEvent) -> Bool = { _ in false }
        override var canBecomeKey: Bool { true }

        /// An input method in the middle of a word needs Return and the arrows itself.
        private var isComposing: Bool { (firstResponder as? NSTextView)?.hasMarkedText() == true }

        override func sendEvent(_ event: NSEvent) {
            if event.type == .keyDown, !isComposing, onKey(event) { return }
            super.sendEvent(event)
        }

        /// The menu bar may be the remote app's, so nothing gets that far: ⌘W would close a window there.
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard event.type == .keyDown, !event.modifierFlags.isDisjoint(with: [.command, .control]) else { return super.performKeyEquivalent(with: event) }
            if !isComposing, onKey(event) { return true }
            let edit = firstResponder as? NSTextView
            if !event.modifierFlags.contains(.command) {
                edit?.keyDown(with: event)
                return true
            }
            switch event.charactersIgnoringModifiers {
            case "a": edit?.selectAll(nil)
            case "c": edit?.copy(nil)
            case "v": edit?.pasteAsPlainText(nil)
            case "x": edit?.cut(nil)
            default: break
            }
            return true
        }
    }

    private let macs: Macs
    private var setHotKey: ((Bool) -> Void)?
    private(set) var panel: NSPanel?
    private(set) var list: SwitcherList?
    private var previous: NSWindow?

    init(macs: Macs) { self.macs = macs }

    /// Has the shortcut on while there are windows to switch to. Tests pass a stand-in for the real one.
    func start(setHotKey: @escaping (Bool) -> Void) {
        self.setHotKey = setHotKey
        macs.onConnectionsChange = { [weak self] in self?.connectionsChanged() }
        connectionsChanged()
    }

    private func connectionsChanged() {
        let isConnected = !macs.connected.isEmpty
        setHotKey?(isConnected)
        if !isConnected { close(goingBack: true) }
    }

    /// Opens it, or goes on to the next one.
    func advance() {
        if let list { return list.move(1) }
        guard !macs.connected.isEmpty, let screen = NSApp.keyWindow?.screen ?? .main else { return NSSound.beep() }
        previous = NSApp.keyWindow
        let list = SwitcherList(macs: macs, front: previous.flatMap(macs.window))
        let size = CGSize(width: SwitcherView.width, height: SwitcherView.height(rows: list.rows.count)), area = screen.visibleFrame
        let panel = Panel(contentRect: CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Switch Window"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .modalPanel
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.animationBehavior = .utilityWindow
        panel.delegate = self
        panel.onKey = { [weak self] in self?.handle($0) ?? false }
        let content = NSHostingController(rootView: SwitcherView(list: list) { [weak self] in self?.pick($0) })
        content.sizingOptions = []
        panel.contentViewController = content
        panel.setContentSize(size)
        (self.panel, self.list) = (panel, list)
        panel.makeKeyAndOrderFront(nil)
    }

    /// By key code, since ⌃ and ⌥ may still be down.
    private func handle(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 125: list?.move(1)
        case 126: list?.move(-1)
        case 48: list?.move(event.modifierFlags.contains(.shift) ? -1 : 1)
        case 36, 76: if let row = list?.selectedRow { pick(row) } else { NSSound.beep() }
        case 53: close(goingBack: true)
        default: return false
        }
        return true
    }

    private func pick(_ row: SwitcherRow) {
        close(goingBack: false)
        NSApp.activate()
        row.open()
    }

    private func close(goingBack: Bool) {
        guard let panel else { return }
        (self.panel, list) = (nil, nil)
        panel.close()
        // Without one, another app was in front, and still is.
        if goingBack, let previous, previous.isVisible { previous.makeKeyAndOrderFront(nil) }
        previous = nil
    }

    /// Something else was clicked, which has the keyboard now.
    func windowDidResignKey(_ notification: Notification) { close(goingBack: false) }
}

/// One line of the switcher. IDs and app names repeat on other Macs, so each has its Mac with it.
enum SwitcherRow: Identifiable {
    case window(ClientModel, RemoteWindow, Macs.WindowID)
    /// Without a window there.
    case app(ClientModel, InstalledApp, mac: UUID)
    case set(WindowSet, Macs)

    enum ID: Hashable { case window(Macs.WindowID), app(mac: UUID, id: String), set(WindowSet.ID) }

    var id: ID {
        switch self {
        case .window(_, _, let id): .window(id)
        case .app(_, let app, let mac): .app(mac: mac, id: app.id)
        case .set(let set, _): .set(set.id)
        }
    }

    func open() {
        switch self {
        case .window(let model, let window, _): model.bringToFront(window)
        case .app(let model, let app, _): model.open(app)
        case .set(let set, let macs): macs.open(set)
        }
    }

    var searched: WindowSearch.Entry {
        switch self {
        case .window(let model, let window, _): WindowSearch.Entry(title: window.title, app: window.app, mac: model.name)
        case .app(let model, let app, _): WindowSearch.Entry(title: "", app: app.name, mac: model.name, needsName: true)
        case .set(let set, _): WindowSearch.Entry(title: set.name, app: "", mac: "")
        }
    }
}

/// What the switcher shows, and which row is selected.
@Observable
final class SwitcherList {
    private let macs: Macs
    /// The window that had the keyboard.
    private let front: Macs.WindowID?
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            selected = nil
            // Apps are only found by searching, so their list isn't needed before.
            if oldValue.isEmpty { macs.connected.forEach { $0.refreshApps() } }
        }
    }
    /// `nil` until the user moves.
    private var selected: SwitcherRow.ID?

    init(macs: Macs, front: Macs.WindowID?) {
        self.macs = macs
        self.front = front
    }

    var hasSeveralMacs: Bool { macs.connected.count > 1 }

    /// Last used first, or the best match.
    var rows: [SwitcherRow] {
        guard !query.allSatisfy(\.isWhitespace) else { return windows }
        let all = windows + macs.windowSets.sets.map { SwitcherRow.set($0, macs) } + apps
        return WindowSearch.matches(all.map(\.searched), query).map { all[$0] }
    }

    /// Those never used here come last, the ones already open before the others.
    private var windows: [SwitcherRow] {
        let all = macs.connected.flatMap { model in
            model.groups.flatMap(\.windows).compactMap { window in
                model.id.map { (row: SwitcherRow.window(model, window, Macs.WindowID(mac: $0, window: window.id)), isOpen: model.floating.contains(window.id)) }
            }
        }
        return macs.recentWindows.sorted((all.filter(\.isOpen) + all.filter { !$0.isOpen }).map(\.row)) { $0.id }
    }

    /// A locked Mac can't open any.
    private var apps: [SwitcherRow] {
        macs.connected.filter { $0.lock == nil }.flatMap { model in
            let open = Set(model.windows.map(\.app))
            return model.apps.filter { !open.contains($0.name) }.compactMap { app in model.id.map { SwitcherRow.app(model, app, mac: $0) } }
        }
    }

    var selectedRow: SwitcherRow? { selectedRow(in: rows) }

    /// Like ⌘Tab, it starts with the window before the one in front.
    func selectedRow(in rows: [SwitcherRow]) -> SwitcherRow? {
        if let selected, let row = rows.first(where: { $0.id == selected }) { return row }
        if query.isEmpty, rows.count > 1, let front, rows[0].id == .window(front) { return rows[1] }
        return rows.first
    }

    /// Goes around at the ends.
    func move(_ step: Int) {
        let rows = rows
        guard let current = selectedRow(in: rows), let index = rows.firstIndex(where: { $0.id == current.id }) else { return }
        selected = rows[(index + step + rows.count) % rows.count].id
    }
}
