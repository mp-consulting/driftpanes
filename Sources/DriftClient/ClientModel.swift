import AppKit
import DriftCore
import Network
import Observation
import os

/// One connected Mac: its windows, and what goes to and from it. `Macs` has all of them.
@Observable
final class ClientModel {
    enum Phase: Equatable { case disconnected, connecting(String), connected(String) }

    private(set) var phase = Phase.disconnected { didSet { if phase != oldValue { onPhaseChange?() } } }
    let store: ConnectionStore
    private(set) var status: AgentStatus?
    /// There while the other Mac is locked.
    private(set) var lock: RemoteLock?
    @ObservationIgnored private var unlockedFrom: UInt32?
    private(set) var windows: [RemoteWindow] = []
    private(set) var floating: Set<UInt32> = []
    /// Nothing has arrived from the other Mac for a while, so what the windows show may be old.
    private(set) var isStalled = false
    /// Video and sound come straight from the other Mac, not through a tunnel.
    private(set) var isDirect = false
    private(set) var directSummary = ""
    /// Tests shorten it.
    @ObservationIgnored var stallTime = Duration.seconds(3)
    @ObservationIgnored private var pulse: Task<Void, Never>?
    @ObservationIgnored private let log = Logger(subsystem: "com.mpconsulting.Driftpane", category: "connection")
    /// By app name.
    private(set) var icons: [String: NSImage] = [:]
    private(set) var thumbnails: [UInt32: NSImage] = [:]
    /// What the launcher can open, and their icons by app ID.
    private(set) var apps: [InstalledApp] = []
    private(set) var appIcons: [String: NSImage] = [:]
    /// Thumbnails are only sent while the window list can be seen.
    @ObservationIgnored var isListVisible = false {
        didSet { if isListVisible != oldValue { watchThumbnails() } }
    }

    /// In pixels, following the slider above the window list.
    var thumbnailWidth = ThumbnailSize.pixels(forPoints: 0) {
        didSet { if isListVisible, thumbnailWidth != oldValue { watchThumbnails() } }
    }

    /// The app picked in the window list, or `nil` for all of them. Only its windows need new pictures.
    var listedApp: String? {
        didSet { if isListVisible, listedApp != oldValue { watchThumbnails() } }
    }

    /// Its pictures are big, whatever the slider says.
    @ObservationIgnored var overviewApp: String?
    @ObservationIgnored var isOverviewShown = false {
        didSet { if isOverviewShown != oldValue { watchThumbnails() } }
    }

    private func watchThumbnails() {
        let width = isOverviewShown ? ThumbnailSize.pixels(forPoints: .infinity) : isListVisible ? thumbnailWidth : nil
        peer?.send(.watchThumbnails(width: width, app: isOverviewShown ? overviewApp : listedApp))
    }

    /// Plays the sound of the apps with a floating window. Kept for the next time.
    var hearsApps: Bool {
        get { current?.hearsApps ?? UserDefaults.standard.object(forKey: "hearsApps") as? Bool ?? true }
        set {
            guard newValue != hearsApps else { return }
            change { $0.hearsApps = newValue }
            peer?.send(.streamSound(newValue))
            if !newValue { sound.stop() }
        }
    }

    var errorMessage: String?

    @ObservationIgnored var menus: MenuMirror?
    @ObservationIgnored var onPhaseChange: (() -> Void)?
    /// `dockIcons`, their color or the lock changed.
    @ObservationIgnored var onDockChange: (() -> Void)?
    /// One of its windows got the keyboard.
    @ObservationIgnored var onFocus: (() -> Void)?
    @ObservationIgnored let files = FileTransfers()
    @ObservationIgnored private lazy var sound = SoundPlayer()
    /// Tests listen here instead of making noise.
    @ObservationIgnored lazy var playSound: (Sound) -> Void = { [weak self] in self?.sound.play($0) }
    @ObservationIgnored private let sshExecutable: URL
    @ObservationIgnored private var tunnel: SSHTunnel?
    @ObservationIgnored lazy var screenSharing = ScreenSharing(sshExecutable: sshExecutable)
    private var current: SavedConnection?
    var id: UUID? { current?.id }
    var name: String { current?.name ?? "" }
    var isConnected: Bool { if case .connected = phase { true } else { false } }
    /// Follows the editor, also while connected.
    var color: ConnectionColor { store.connections.first { $0.id == id }?.color ?? current?.color ?? .blue }
    /// Around its windows here, `nil` for none. Follows the editor, too.
    private var halo: HaloStyle? {
        if let preview = store.haloPreview, preview.id == id { return preview.style }
        return (store.connections.first { $0.id == id } ?? current)?.halo
    }
    func updateHalos() { controllers.values.forEach { $0.setHalo(halo) } }

    /// For this connection and for the next time.
    private func change(_ change: (inout SavedConnection) -> Void) {
        guard let id else { return }
        if current != nil { change(&current!) }
        if var saved = store.connections.first(where: { $0.id == id }) {
            change(&saved)
            store.save(saved)
        }
    }

    /// Whether the window list shows its apps. Folding them away selects the Mac, or the selection would be out of sight.
    var isExpanded: Bool {
        get { current?.isCollapsed != true }
        set {
            guard newValue != isExpanded else { return }
            change { $0.isCollapsed = !newValue }
            if !newValue { listedApp = nil }
        }
    }

    /// Takes effect at once and is kept for the next time.
    var quality: StreamQuality {
        get { current?.quality ?? .standard }
        set {
            guard newValue != quality else { return }
            change { $0.quality = newValue }
            peer?.send(.quality(newValue))
        }
    }
    /// Whether the other Mac's own displays are black. Kept for the next time, too.
    var hidesScreen: Bool {
        get { current.map { $0.hidesScreen ?? true } == true && curtainEnd == nil }
        set {
            guard newValue != hidesScreen else { return }
            change { $0.hidesScreen = newValue }
            curtainEnd = nil
            peer?.send(.curtain(newValue))
        }
    }
    /// Why it isn't black although it should be.
    private(set) var curtainEnd: CurtainEnd?
    @ObservationIgnored private let clipboard: SharedClipboard
    /// The window that tells about copied files.
    @ObservationIgnored private weak var notedView: RemoteView?
    @ObservationIgnored private(set) var focusedID: UInt32?
    /// When the user opened an app there, until its window comes or they go on with another Mac.
    @ObservationIgnored private var openedAt: ContinuousClock.Instant?
    @ObservationIgnored private var peer: PeerConnection?
    @ObservationIgnored private(set) var controllers: [UInt32: RemoteWindowController] = [:]

    init(store: ConnectionStore = ConnectionStore(), clipboard: Clipboard = Clipboard(),
         sshExecutable: URL = URL(filePath: "/usr/bin/ssh")) {
        self.store = store
        self.sshExecutable = sshExecutable
        self.clipboard = SharedClipboard(clipboard, files: files)
        files.onProblem = { [weak self] problem in
            self?.errorMessage = problem
            NSSound.beep()
        }
        self.clipboard.show = { [weak self] in self?.showNote($0) }
    }

    private func showNote(_ note: String?) {
        let view = focusedID.flatMap { controllers[$0]?.view(for: $0) }
        if notedView !== view { notedView?.showNote(nil) }
        notedView = view
        view?.showNote(note)
    }

    // MARK: Connecting

    func connect(to connection: SavedConnection) {
        current = connection
        switch connection.route {
        case .network(let service):
            connect(name: connection.name, code: connection.code,
                    endpoint: .service(name: service, type: Service.bonjourType, domain: "local.", interface: nil))
        case .address(let host, let port):
            connect(name: connection.name, code: connection.code,
                    endpoint: .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? .any))
        case .ssh(let destination, let port, let agentPort):
            connectThroughSSH(connection, destination: destination, port: port, agentPort: agentPort ?? Service.defaultPort)
        }
    }

    /// The connected Mac's whole screen, in Screen Sharing.
    func shareScreen() {
        guard case .connected(let name) = phase else { return }
        Task {
            do { try await openScreenSharing() } catch {
                errorMessage = "Couldn't open Screen Sharing for \(name). \(error.localizedDescription)"
            }
        }
    }

    private func openScreenSharing() async throws {
        guard let current else { return }
        try await screenSharing.show(current, found: peer?.remoteEndpoint)
    }

    private func connectThroughSSH(_ connection: SavedConnection, destination: String, port: UInt16?, agentPort: UInt16) {
        disconnect()
        errorMessage = nil
        do {
            let tunnel = try SSHTunnel(destination: destination, port: port, agentPort: agentPort, executable: sshExecutable)
            self.tunnel = tunnel
            phase = .connecting(connection.name)
            Task {
                do {
                    let localPort = try await tunnel.open()
                    // The user may have cancelled meanwhile.
                    guard self.tunnel === tunnel else { return tunnel.close() }
                    openPeer(name: connection.name, code: connection.code,
                             endpoint: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: localPort)!))
                } catch {
                    guard self.tunnel === tunnel else { return }
                    disconnect()
                    errorMessage = "Couldn't connect to \(connection.name). \(error.localizedDescription)"
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func connect(name: String, code: String, endpoint: NWEndpoint) {
        disconnect()
        errorMessage = nil
        openPeer(name: name, code: code, endpoint: endpoint)
    }

    private func openPeer(name: String, code: String, endpoint: NWEndpoint) {
        guard let code = PairingCode(code) else {
            disconnect()
            errorMessage = "The pairing code for \(name) isn't valid. Edit the connection and enter it again."
            return
        }
        phase = .connecting(name)
        let peer = PeerConnection(NWConnection(to: endpoint, using: code.networkParameters()))
        self.peer = peer
        peer.start()
        Task { await receive(from: peer, name: name) }
        Task {
            try? await Task.sleep(for: .seconds(30))
            if peer === self.peer, phase == .connecting(name) { peer.close(reason: "No answer.") }
        }
    }

    func disconnect() {
        let old = peer
        // Cleared first, so closing the floating windows below sends nothing.
        peer = nil
        clipboard.use(nil)
        files.use(nil)
        if old != nil {
            sound.stop()
            // The next network may need less in reserve.
            sound = SoundPlayer()
        }
        old?.close()
        tunnel?.close()
        tunnel = nil
        controllers.values.forEach { $0.close() }
        controllers = [:]
        // The menus may belong to a window of another Mac.
        if focusedID != nil { unfocus() }
        floating = []
        windows = []
        listedApp = nil
        pulse?.cancel()
        isStalled = false
        isDirect = false
        lock = nil
        unlockedFrom = nil
        curtainEnd = nil
        onDockChange?()
        icons = [:]
        thumbnails = [:]
        apps = []
        appIcons = [:]
        status = nil
        phase = .disconnected
    }

    // MARK: Receiving

    private func receive(from peer: PeerConnection, name: String) async {
        for await event in peer.events {
            guard peer === self.peer else { return }
            switch event {
            case .ready:
                phase = .connected(name)
                files.use(peer)
                clipboard.use(peer)
                peer.send(.quality(quality))
                peer.send(.streamSound(hearsApps))
                if hidesScreen { peer.send(.curtain(true)) }
                watchForStalls(peer)
                peer.lookForDirectWay(usesInternet: isElsewhere(peer))
                if isListVisible { watchThumbnails() }
            case .packet(.video(let frame)):
                view(for: frame.windowID)?.show(frame)
            case .packet(.file(let chunk)):
                files.receive(chunk)
            case .packet(.sound(let moment)):
                if hearsApps { playSound(moment) }
            case .packet(.message(let message)):
                handle(message)
            case .closed(let reason):
                let wasConnecting = phase == .connecting(name)
                disconnect()
                errorMessage = wasConnecting
                    ? "Couldn't connect to \(name). Check the pairing code and that the agent is running. (\(reason ?? "connection refused"))"
                    : "Disconnected from \(name). \(reason ?? "")"
            }
        }
    }

    private func handle(_ message: Message) {
        switch message {
        case .status(let status):
            self.status = status
            clipboard.takesFiles = (status.version ?? 0) >= 11
            updateLock(status)
            for (id, controller) in controllers { if let view = controller.view(for: id) { apply(status, to: view) } }
        case .windows(let windows):
            self.windows = windows
            // Its last window is gone.
            if let listedApp, !windows.contains(where: { $0.app == listedApp }) { self.listedApp = nil }
            thumbnails = thumbnails.filter { id, _ in windows.contains { $0.id == id } }
            let byID = Dictionary(windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for (id, controller) in controllers {
                if let window = byID[id] { controller.update(window) } else { controller.close() }
            }
        case .appIcon(let app, let png):
            icons[app] = NSImage(data: png)
            onDockChange?()
        case .apps(let installed):
            apps = installed
        case .launcherIcon(let id, let png):
            appIcons[id] = NSImage(data: png)
        case .appFailed(let name, let reason):
            errorMessage = "\(name) didn't open. \(reason)"
        case .thumbnail(let id, let jpeg):
            guard windows.contains(where: { $0.id == id }), let picture = NSImage(data: jpeg) else { return }
            thumbnails[id] = picture
            controllers[id]?.view(for: id)?.showPreview(picture)
        case .videoFormat(let id, let sets, let pixelsPerPoint):
            view(for: id)?.setParameterSets(sets, pixelsPerPoint: pixelsPerPoint)
        case .cornerRadius(let id, let radius):
            controllers.values.first { $0.view(for: id) != nil }?.setCornerRadius(radius, for: id)
        case .popups(let popups):
            for (id, controller) in controllers { controller.updatePopups(popups.filter { $0.parentID == id }) }
        case .windowOpened(let id):
            guard controllers[id] == nil, let window = windows.first(where: { $0.id == id }) else { break }
            let isAwaited = openedAt.map { $0.duration(to: .now) < .seconds(40) } ?? false
            guard isAwaited || !controllers(of: window.app).isEmpty else { break }
            openedAt = nil
            // Whoever is typing somewhere else, maybe for another Mac, mustn't lose the keyboard to it.
            if isAwaited || hasFocusedWindow { float(window).show() } else { float(window).showInBackground(position: controllers.count - 1) }
        case .clicked(let id, let problem):
            view(for: id)?.clickAnswered(problem)
        case .unlockFailed(let problem):
            lock?.failed(problem)
        case .curtainEnded(let reason):
            curtainEnd = reason
            if reason == .escape { for (id, controller) in controllers { controller.view(for: id)?.tellUncovered() } }
        case .windowDragStarted(let id):
            controllers[id]?.startWindowDrag()
        case .windowZoomed(let id):
            controllers[id]?.zoom()
        case .menu(let id, let entries):
            if id == focusedID { menus?.show(entries) }
        case .streamFailed(let id, let reason):
            controllers[id]?.close()
            errorMessage = "The remote window stopped: \(reason)"
        case .clipboard(let content):
            clipboard.received(content)
        case .filesCopied(let id, let names, let size):
            clipboard.filesCopied(id, names: names, size: size)
        case .copiedPrivately:
            clipboard.copiedPrivately()
        case .fileDragStarted(let id, let windowID, let dragged):
            view(for: windowID)?.remoteDragStarted(id, files: dragged)
        case .filesDropped(let id, let problem):
            files.dropped(id, problem: problem)
        case .transferStarted(let id, let entries):
            files.started(id, entries: entries)
        case .transferFinished(let id, let problem):
            files.finished(id, problem: problem)
        case .takeFileDrag, .requestFile, .copyFiles, .requestCopiedFiles, .dropFiles, .dropDraggedFiles, .watchThumbnails, .quality, .unlock, .curtain, .startStream, .stopStream, .requestKeyframe, .focus, .resize, .resizing, .streamSound, .received, .ping, .pong, .direct, .requestApps, .openApp, .quitApp, .mouse, .scroll, .key, .releaseAllInput,
             .requestMenu, .performMenuItem:
            break
        }
    }

    /// Whether the other Mac is on another network, as far as can be told. Through SSH it could be anywhere.
    private func isElsewhere(_ peer: PeerConnection) -> Bool {
        switch current?.route {
        case .ssh: return true
        case .address:
            guard case .hostPort(.ipv4(let address), _) = peer.remoteEndpoint else { return false }
            let bytes = [UInt8](address.rawValue)
            return !(bytes[0] == 10 || bytes[0] == 127 || (bytes[0], bytes[1]) == (192, 168) || (bytes[0], bytes[1]) == (169, 254)
                || bytes[0] == 172 && (16...31).contains(bytes[1]))
        case .network, nil: return false
        }
    }

    private func apply(_ status: AgentStatus, to view: RemoteView) {
        view.expectsClickAnswers = (status.version ?? 0) >= 9
        // A whole screen shows the lock screen itself.
        view.lock = RemoteWindow.isScreen(view.windowID) ? nil : lock
        view.onUnlock = { [weak self, id = view.windowID] in self?.unlock(from: id) }
    }

    private func updateLock(_ status: AgentStatus) {
        let wasUnlocking = lock?.isInScreenSharing == true
        if status.isLocked != true {
            lock = nil
            // Screen Sharing is in front, and the user wants to go on where they were.
            if wasUnlocking {
                NSApp.activate()
                if let unlockedFrom { controllers[unlockedFrom]?.bringToFront() }
            }
            unlockedFrom = nil
        } else if let lock {
            if lock.since != status.lockedSince { lock.since = status.lockedSince }
        } else {
            lock = RemoteLock(name: name(for: status), since: status.lockedSince, user: status.user ?? "") { [weak self] in
                self?.peer?.send(.unlock(user: $0, password: $1))
            } openScreen: { [weak self] in try await self?.openScreenSharing() }
        }
        onDockChange?()
    }

    private func name(for status: AgentStatus) -> String { if case .connected(let name) = phase { name } else { status.name } }

    /// Opens the lock screen, where the user types the password. `id` is the window to come back to.
    func unlock(from id: UInt32? = nil) {
        unlockedFrom = id
        lock?.showScreen()
    }

    /// A window that doesn't change sends nothing, so its silence says nothing about the network.
    private func watchForStalls(_ peer: PeerConnection) {
        pulse?.cancel()
        pulse = Task { [weak self] in
            while !Task.isCancelled {
                peer.send(.ping)
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                let isStalled = peer.silence.map { $0 > stallTime } ?? false
                if isStalled != self.isStalled { self.isStalled = isStalled }
                if peer.isDirect != isDirect {
                    isDirect.toggle()
                    log.notice("Video and sound go \(self.isDirect ? "directly" : "through the main connection", privacy: .public)")
                }
                if let summary = peer.directSummary, summary != directSummary { directSummary = summary }
                for (id, controller) in controllers { controller.view(for: id)?.isStalled = isStalled }
            }
        }
    }

    // MARK: Floating windows

    /// The windows of one app, as the list shows them.
    struct WindowGroup: Identifiable, Equatable {
        var app: String
        var windows: [RemoteWindow]
        var id: String { app }
        var isScreen: Bool { windows.contains(where: \.isScreen) }
    }

    /// Whole screens first, then the apps by name.
    var groups: [WindowGroup] {
        let screens = windows.filter(\.isScreen)
        let apps = Dictionary(grouping: windows.filter { !$0.isScreen }, by: \.app).map { WindowGroup(app: $0.key, windows: $0.value) }
            .sorted { $0.app.localizedStandardCompare($1.app) == .orderedAscending }
        return (screens.isEmpty ? [] : [WindowGroup(app: screens[0].app, windows: screens)]) + apps
    }

    /// The remote app whose window has the keyboard here.
    var focusedApp: String? { windows.first { $0.id == focusedID && !$0.isScreen }?.app }

    /// What the overview shows for an app, or for all of them.
    func overview(of app: String?) -> [RemoteWindow] { groups.filter { !$0.isScreen && (app == nil || $0.app == app) }.flatMap(\.windows) }

    /// Opens it here first if need be.
    func bringToFront(_ window: RemoteWindow) {
        if let controller = controllers[window.id] { controller.bringToFront() } else { float(window).show() }
    }

    /// The remote Mac's main screen in a window here.
    func showWholeScreen() {
        if let screen = windows.first(where: \.isScreen) { bringToFront(screen) }
    }

    func toggle(_ window: RemoteWindow) {
        if let controller = controllers[window.id] { controller.close() } else { float(window).show() }
    }

    /// For many at once: they open behind the window list, so it stays within reach and the remote Mac doesn't raise each one.
    func setFloating(_ window: RemoteWindow, _ isFloating: Bool) {
        guard isFloating != (controllers[window.id] != nil) else { return }
        if isFloating { float(window).showInBackground(position: controllers.count - 1) } else { controllers[window.id]?.close() }
    }

    private func float(_ window: RemoteWindow) -> RemoteWindowController {
        let id = window.id
        let controller = RemoteWindowController(
            window,
            files: files,
            send: { [weak self] in
                guard let self, !clipboard.holds($0) else { return }
                peer?.send($0)
            },
            onFocus: { [weak self] in self?.focused(id) },
            onClose: { [weak self] in
                self?.controllers[id] = nil
                if self?.focusedID == id { self?.unfocus() }
                self?.floating.remove(id)
                self?.onDockChange?()
                self?.peer?.send(.stopStream(windowID: id))
            })
        controllers[id] = controller
        controller.setHalo(halo)
        if let status, let view = controller.view(for: id) { apply(status, to: view) }
        if let preview = thumbnails[id] { controller.view(for: id)?.showPreview(preview) }
        floating.insert(id)
        onDockChange?()
        peer?.send(.startStream(windowID: id))
        return controller
    }

    private func view(for id: UInt32) -> RemoteView? {
        controllers[id]?.view(for: id) ?? controllers.values.lazy.compactMap { $0.view(for: id) }.first
    }

    private func controllers(of app: String) -> [RemoteWindowController] {
        windows.filter { $0.app == app }.compactMap { controllers[$0.id] }
    }

    /// Of the apps with a window here.
    var dockIcons: [String: NSImage] { icons.filter { app, _ in windows.contains { $0.app == app && floating.contains($0.id) } } }

    /// Brings all of an app's windows forward, like a click on its Dock icon. Minimized ones only when there are no others.
    func activate(app: String) {
        let all = controllers(of: app)
        let visible = all.filter { !$0.window.isMiniaturized }
        for controller in visible.isEmpty ? Array(all.prefix(1)) : visible { controller.bringToFront() }
    }

    /// Asks each time, since apps come and go. The last list stays visible meanwhile.
    func loadApps() { peer?.send(.requestApps) }

    func open(_ app: InstalledApp) {
        openedAt = .now
        peer?.send(.openApp(id: app.id))
    }

    /// Quits the app on the remote Mac. Its windows here close when it's really gone: it may ask to save first.
    func quit(app: String) {
        guard let window = windows.first(where: { $0.app == app && floating.contains($0.id) }) else { return }
        peer?.send(.quitApp(windowID: window.id))
        activate(app: app)
    }

    func stopMirroring(app: String) { controllers(of: app).forEach { $0.close() } }

    var hasFocusedWindow: Bool { focusedID != nil }

    /// Stops mirroring the focused window. The remote window stays open.
    func stopMirroringFocused() { focusedID.flatMap { controllers[$0] }?.close() }

    /// Back to this app's own menus, for when its window list is in front.
    func unfocus() {
        focusedID = nil
        menus?.restoreLocalMenus()
    }

    /// A window of another Mac has the keyboard, and takes care of the menus.
    func loseFocus() {
        focusedID = nil
        openedAt = nil
    }

    private func focused(_ id: UInt32) {
        focusedID = id
        onFocus?()
        // The local clipboard is only sent when the user moves into a remote window.
        clipboard.entered()
        if RemoteWindow.isScreen(id) { menus?.showNone() } else { peer?.send(.requestMenu(windowID: id)) }
    }

    func refreshMenu() {
        if let focusedID, !RemoteWindow.isScreen(focusedID) { peer?.send(.requestMenu(windowID: focusedID)) }
    }

    func pickMenuItem(_ path: [Int], title: String) {
        if let focusedID { peer?.send(.performMenuItem(windowID: focusedID, path: path, title: title)) }
    }
}
