import AppKit
import DriftCore
import Observation

/// Someone on the other Mac, as seen from here.
enum UserAccess {
    /// Whose windows the list shows.
    case shown
    /// Theirs are here, too.
    case connected
    case paired
    /// Their agent doesn't know this Mac yet.
    case needsCode
    /// Their agent isn't running.
    case unavailable
}

/// All connected Macs. Each has a `ClientModel` of its own; this holds what they share: the window list, the menu bar,
/// the Dock icons and the keyboard.
@Observable
final class Macs {
    let store: ConnectionStore
    let activity: ActivityLog
    /// Also those that have just ended, until their message was read.
    private var sessions: [ClientModel] = []
    private var picked: ClientModel?
    /// The connection list is shown, although there are connected Macs.
    var isChoosing = false { didSet { updateVisible() } }

    /// The connection whose settings are open over the window list. Here, because they stay open when the connection ends, as while the agent is updated.
    var edited: ConnectionDraft?

    @ObservationIgnored var isListVisible = false { didSet { updateVisible() } }
    @ObservationIgnored var menus: MenuMirror? { didSet { connectMenus() } }
    @ObservationIgnored var dock: DockIcons?
    /// A Mac came or went.
    @ObservationIgnored var onConnectionsChange: (() -> Void)?
    struct WindowID: Hashable { var mac: UUID, window: UInt32 }
    /// Which windows had the keyboard, for the switcher. Kept when a Mac is gone, since it may come back.
    private(set) var recentWindows = Recency<SwitcherRow.ID>()
    @ObservationIgnored var notifier: (any Notifying)? { didSet { sessions.forEach { $0.notifier = notifier } } }
    /// Outlive their connection, because Screen Sharing may still be using the tunnel.
    @ObservationIgnored private var screenSharing: [UUID: ScreenSharing] = [:]
    @ObservationIgnored private let sshExecutable: URL
    @ObservationIgnored private let makeClipboard: () -> Clipboard
    let windowSets: WindowSets
    /// `nil` in tests, which then keep nothing.
    @ObservationIgnored private let defaults: UserDefaults?

    /// Every Mac gets a clipboard reader of its own, so what was copied reaches each of them, also from one to another.
    private var screenChange: NSObjectProtocol?

    init(store: ConnectionStore = ConnectionStore(), sshExecutable: URL = URL(filePath: "/usr/bin/ssh"), activity: ActivityLog = ActivityLog(),
         windowSets: WindowSets = WindowSets(), defaults: UserDefaults? = nil, makeClipboard: @escaping () -> Clipboard = { Clipboard() }) {
        self.store = store
        self.activity = activity
        self.sshExecutable = sshExecutable
        self.makeClipboard = makeClipboard
        self.windowSets = windowSets
        self.defaults = defaults
        store.onChange = { [weak self] in
            self?.updateDock()
            self?.sessions.forEach {
                $0.updateHalos()
                $0.updateStrips()
                $0.updateNotifications()
                $0.updateRoom()
            }
        }
        // Another screen here may be the biggest now.
        screenChange = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sessions.forEach { $0.updateRoom() } }
        }
        store.onHaloPreview = { [weak self] in self?.sessions.forEach { $0.updateHalos() } }
    }

    /// Connected, or about to be.
    var active: [ClientModel] { sessions.filter { $0.phase != .disconnected } }
    var connected: [ClientModel] { sessions.filter(\.isConnected) }
    /// The one in the window list.
    var shown: ClientModel? { active.first { $0 === picked } ?? active.first }
    /// The one a command is for: whose window has the keyboard, or else the one in the window list.
    var target: ClientModel? { connected.first(where: \.hasFocusedWindow) ?? connected.first { $0 === shown } ?? connected.first }

    @ObservationIgnored var onAttention: (() -> Void)?
    /// The user went on to something that is in the window list.
    @ObservationIgnored var onShowList: (() -> Void)?

    func session(for connection: SavedConnection) -> ClientModel? { active.first { $0.id == connection.id } }

    func editSettings(of model: ClientModel) { edited = model.savedConnection.map(ConnectionDraft.init) }

    /// From the editor.
    func saveEdited(_ connection: SavedConnection) {
        session(for: connection)?.apply(connection)
        store.saveEdited(connection)
    }

    // MARK: Several people on one Mac

    /// Someone whose agent doesn't know this Mac yet.
    struct Introduction: Identifiable {
        let id = UUID()
        let user: MacUser
        let mac: String
        /// All but the code.
        var connection: SavedConnection
    }

    /// Their code is asked for.
    var introduction: Introduction?

    /// Opens that user's windows, next to those of the one who is connected.
    func open(_ user: MacUser, on model: ClientModel) {
        guard !user.isCurrent, let current = model.savedConnection, let route = model.route(to: user) else { return }
        let name = store.connections.first { $0.id == current.macID }?.name ?? current.name
        var connection = store.connection(for: user, besides: current, route: route) ?? {
            var new = SavedConnection(name: ConnectionStore.name(of: user.name, on: name), route: route, code: "", color: store.unusedColor)
            (new.mac, new.userID) = (current.macID, user.id)
            (new.quality, new.hidesScreen, new.haloSize) = (current.quality, current.hidesScreen, current.haloSize)
            return new
        }()
        // The Mac may have another address by now, or the agent another port. What the user entered stays.
        let hasMoved = connection.mac != nil && connection.route != route
        if hasMoved { connection.route = route }
        guard connection.key != nil else {
            introduction = Introduction(user: user, mac: name, connection: connection)
            return
        }
        if hasMoved { store.save(connection) }
        connect(to: connection)
    }

    /// What picking a user in the menu would do.
    func access(to user: MacUser, on model: ClientModel) -> UserAccess {
        if user.isCurrent { return .shown }
        guard let current = model.savedConnection, let route = model.route(to: user) else { return .unavailable }
        guard let connection = store.connection(for: user, besides: current, route: route), connection.key != nil else { return .needsCode }
        return session(for: connection)?.isConnected == true ? .connected : .paired
    }

    /// With the code from that user's agent.
    func finish(_ introduction: Introduction, code: PairingCode) {
        self.introduction = nil
        var connection = introduction.connection
        connection.code = code.value
        guard store.save(connection) else { return }
        connect(to: connection)
    }

    /// Goes to the Mac if it's connected already.
    func connect(to connection: SavedConnection) { connect(to: connection, keepsTrying: false) }

    private func connect(to connection: SavedConnection, keepsTrying: Bool) {
        if let open = session(for: connection) { return show(open) }
        sessions.removeAll { $0.phase == .disconnected }
        let model = ClientModel(store: store, clipboard: makeClipboard(), sshExecutable: sshExecutable, activity: activity)
        let sharing = screenSharing[connection.id] ?? ScreenSharing(sshExecutable: sshExecutable)
        screenSharing[connection.id] = sharing
        model.screenSharing = sharing
        add(model)
        if keepsTrying { model.reconnect(to: connection) } else { model.connect(to: connection) }
        show(model)
    }

    func add(_ model: ClientModel) {
        sessions.append(model)
        model.menus = menus
        model.notifier = notifier
        model.onPhaseChange = { [weak self] in
            self?.updateVisible()
            self?.updateDock()
            self?.updateEdge()
            self?.onConnectionsChange?()
        }
        model.onAttention = { [weak self] in self?.onAttention?() }
        model.onOpenUser = { [weak self, weak model] user in
            guard let self, let model else { return }
            open(user, on: model)
            onShowList?()
        }
        model.onStripChange = { [weak self] in self?.updateEdge() }
        model.onDockDone = { [weak self] in self?.dockEdge.dismiss() }
        model.onDockChange = { [weak self] in self?.updateDock() }
        model.onFocus = { [weak self, weak model] in
            // Only one window has the keyboard. The menus are about to change anyway.
            self?.sessions.forEach { if $0 !== model { $0.loseFocus() } }
            if let mac = model?.id, let window = model?.focusedID { self?.recentWindows.used(.window(WindowID(mac: mac, window: window))) }
        }
        model.onMicrophone = { [weak self, weak model] in
            self?.sessions.forEach { if $0 !== model { $0.usesMicrophone = false } }
        }
        updateVisible()
    }

    /// The remote window that a window here shows.
    func window(_ window: NSWindow) -> WindowID? {
        for model in connected {
            if let mac = model.id, let id = model.controllers.first(where: { $0.value.window === window })?.key { return WindowID(mac: mac, window: id) }
        }
        return nil
    }

    func show(_ model: ClientModel) {
        picked = model
        isChoosing = false
    }

    static let reconnectsKey = "reconnectsAtLaunch"
    private static let lastMacsKey = "lastMacs"

    /// To the Macs that were connected when the app quit, unless the user doesn't want that.
    func reconnectAtLaunch() {
        guard let defaults, defaults.object(forKey: Self.reconnectsKey) as? Bool ?? true else { return }
        for id in defaults.stringArray(forKey: Self.lastMacsKey) ?? [] {
            if let connection = store.connections.first(where: { $0.id.uuidString == id }) { connect(to: connection, keepsTrying: true) }
        }
    }

    /// When the app quits.
    func disconnectAll() {
        // The one in the window list last, so that it's there again.
        let last = active.filter { $0 !== shown } + [shown].compactMap(\.self)
        defaults?.set(last.compactMap { $0.id?.uuidString }, forKey: Self.lastMacsKey)
        sessions.forEach { $0.disconnect() }
        screenSharing.values.forEach { $0.stop() }
    }

    /// Several can fail at once, when the network goes.
    var errorMessage: String? {
        get {
            let messages = ([store.errorMessage] + sessions.map(\.errorMessage)).compactMap(\.self)
            return messages.isEmpty ? nil : messages.joined(separator: "\n\n")
        }
        set {
            guard newValue == nil else { return }
            store.errorMessage = nil
            sessions.forEach { $0.errorMessage = nil }
        }
    }

    /// The Mac whose error says that no agent answered there: Screen Sharing is a way to log in.
    var screenOffer: ClientModel? { sessions.first(where: \.offersScreenSharing) }

    /// Pictures are only sent for what can be seen.
    private func updateVisible() {
        for session in sessions { session.isListVisible = isListVisible && !isChoosing && session === shown }
    }

    // MARK: Menu bars and Docks at the edges of the screen

    @ObservationIgnored private lazy var topEdge = StripEdge(StripEdge.top) { [weak self] in self?.connected.compactMap(\.menuBar) ?? [] }
    @ObservationIgnored private lazy var dockEdge = StripEdge(StripEdge.dock) { [weak self] in self?.connected.compactMap(\.dockStrip) ?? [] }
    private func updateEdge() {
        topEdge.isOn = connected.contains { $0.menuBar != nil }
        dockEdge.isOn = connected.contains { $0.dockStrip != nil }
    }

    // MARK: Window sets

    var hasOpenWindows: Bool { connected.contains { !$0.floating.isEmpty } }

    /// What is open now, on all Macs.
    func saveWindows(as name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = connected.compactMap { model in model.id.map { WindowSet.Part(mac: $0, places: model.places) } }.filter { !$0.places.isEmpty }
        guard !name.isEmpty, !parts.isEmpty else { return }
        change { try windowSets.save(WindowSet(name: name, parts: parts)) }
    }

    func delete(_ set: WindowSet) { change { try windowSets.delete(set) } }

    private func change(_ change: () throws -> Void) {
        do { try change() } catch { store.errorMessage = "Couldn't save the window sets: \(error.localizedDescription)" }
    }

    /// Connects to its Macs if need be. Those that aren't in the connection list any more are left out.
    func open(_ set: WindowSet) {
        for part in set.parts {
            guard let connection = store.connections.first(where: { $0.id == part.mac }) else { continue }
            if session(for: connection) == nil { connect(to: connection) }
            session(for: connection)?.open(part.places)
        }
    }

    // MARK: Dock

    private func updateDock() {
        var icons: [DockIcons.Key: DockIcons.Icon] = [:]
        for session in connected {
            guard let id = session.id else { continue }
            let badge = DockIcons.Badge(color: session.color, isLocked: session.lock != nil)
            for (app, picture) in session.dockIcons { icons[DockIcons.Key(mac: id, app: app)] = DockIcons.Icon(picture: picture, badge: badge, mac: session.name) }
        }
        dock?.show(icons)
    }

    func activate(_ key: DockIcons.Key) { session(for: key)?.activate(app: key.app) }
    func quit(_ key: DockIcons.Key) { session(for: key)?.quit(app: key.app) }
    func stopMirroring(_ key: DockIcons.Key) { session(for: key)?.stopMirroring(app: key.app) }
    private func session(for key: DockIcons.Key) -> ClientModel? { connected.first { $0.id == key.mac } }

    // MARK: Notifications

    /// A click on one from that Mac. False if it isn't connected any more.
    func openNotified(mac: UUID, app: String, bundleID: String?) -> Bool {
        guard let session = connected.first(where: { $0.id == mac }) else { return false }
        session.openNotified(app: app, bundleID: bundleID)
        return true
    }

    // MARK: Menus

    var hasFocusedWindow: Bool { sessions.contains(where: \.hasFocusedWindow) }
    func unfocus() { sessions.first(where: \.hasFocusedWindow)?.unfocus() }
    func stopMirroringFocused() { sessions.first(where: \.hasFocusedWindow)?.stopMirroringFocused() }

    private func connectMenus() {
        sessions.forEach { $0.menus = menus }
        menus?.onOpen = { [weak self] in self?.sessions.first(where: \.hasFocusedWindow)?.refreshMenu() }
        menus?.onPick = { [weak self] path, title in self?.sessions.first(where: \.hasFocusedWindow)?.pickMenuItem(path, title: title) }
    }
}
