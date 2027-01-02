import AppKit
import Network
import DriftCore
import Observation

/// One connected Mac: what it has, and what goes to and from it. `Macs` has all of them. `AgentLink` is the way there,
/// `ConnectionSettings` what is saved about it, and `FloatingWindows` its windows here.
@Observable
final class ClientModel {
    enum Phase: Equatable { case disconnected, connecting(String), connected(String) }

    private(set) var phase = Phase.disconnected { didSet { if phase != oldValue { onPhaseChange?() } } }
    private(set) var status: AgentStatus?
    /// There while the other Mac is locked.
    private(set) var lock: RemoteLock?
    @ObservationIgnored private var unlockedFrom: UInt32?
    /// The screen that was opened here only to unlock it.
    @ObservationIgnored private var lockScreenID: UInt32?
    /// Opens the windows of someone else logged in there.
    @ObservationIgnored var onOpenUser: ((MacUser) -> Void)?
    private(set) var windows: [RemoteWindow] = []
    /// By app name.
    private(set) var icons: [String: NSImage] = [:]
    private(set) var thumbnails: [UInt32: NSImage] = [:]
    /// What the launcher can open, and their icons by app ID.
    private(set) var apps: [InstalledApp] = []
    private(set) var appIcons: [String: NSImage] = [:]
    var errorMessage: String? { didSet { if errorMessage != nil { onAttention?() } } }
    /// There's something to see in the window list, which may be closed or behind other windows.
    @ObservationIgnored var onAttention: (() -> Void)?

    @ObservationIgnored private let activity: ActivityLog
    private let link: AgentLink
    private let settings: ConnectionSettings
    private let floats: FloatingWindows
    @ObservationIgnored let files = FileTransfers()
    @ObservationIgnored private let clipboard: SharedClipboard
    @ObservationIgnored lazy var screenSharing = ScreenSharing(sshExecutable: sshExecutable)
    @ObservationIgnored private let sshExecutable: URL
    @ObservationIgnored private lazy var sound = SoundPlayer()
    /// Tests listen here instead of making noise.
    @ObservationIgnored lazy var playSound: (Sound) -> Void = { [weak self] in self?.sound.play($0) }
    let microphone = Microphone()
    /// It's about to be turned on. Only one Mac gets it.
    @ObservationIgnored var onMicrophone: (() -> Void)?
    /// When the user opened an app there, until its window comes or they go on with another Mac.
    @ObservationIgnored private var openedAt: ContinuousClock.Instant?
    /// Until then a window may come forward by itself.
    @ObservationIgnored var recentTime = Duration.seconds(40)

    @ObservationIgnored var menus: MenuMirror?
    @ObservationIgnored var notifier: (any Notifying)?
    @ObservationIgnored var onPhaseChange: (() -> Void)?
    /// `dockIcons`, their color or the lock changed.
    @ObservationIgnored var onDockChange: (() -> Void)?
    /// One of its windows got the keyboard.
    @ObservationIgnored var onFocus: (() -> Void)?

    init(store: ConnectionStore = ConnectionStore(), clipboard: Clipboard = Clipboard(),
         sshExecutable: URL = URL(filePath: "/usr/bin/ssh"), agent: URL? = AgentInstaller.bundledAgent, activity: ActivityLog = ActivityLog()) {
        self.activity = activity
        self.sshExecutable = sshExecutable
        self.agent = agent
        link = AgentLink(sshExecutable: sshExecutable)
        settings = ConnectionSettings(store: store)
        floats = FloatingWindows(files: files)
        self.clipboard = SharedClipboard(clipboard, files: files)
        files.onProblem = { [weak self] problem in
            self?.errorMessage = problem
            self?.note(.problem, "Files couldn't be copied")
            NSSound.beep()
        }
        files.onDone = { [weak self] in self?.note(.files, "\($1 ? "Sent" : "Received") \(ActivityEvent.items($0))") }
        self.clipboard.show = { [weak self] in self?.floats.showNote($0) }
        link.onEvent = { [weak self] in self?.handle($0) }
        microphone.peer = { [weak self] in self?.link.peer }
        microphone.note = { [weak self] in self?.note(.connection, $0) }
        microphone.onProblem = { [weak self] in
            guard let self else { return }
            errorMessage = $0.explanation(for: name)
        }
        link.onStall = { [weak self] in self?.stalled($0) }
        floats.send = { [weak self] in
            guard let self, !self.clipboard.holds($0) else { return }
            link.send($0)
        }
        floats.onStart = { [weak self] controller in
            guard let self, fitsScreen, RemoteWindow.isScreen(controller.id) else { return }
            link.send(.fitScreen(windowID: controller.id, size: controller.localScreenSize))
        }
        floats.prepare = { [weak self] in self?.prepare($0) }
        floats.onChange = { [weak self] in self?.onDockChange?() }
        floats.onFocus = { [weak self] in self?.focused($0) }
        floats.onFocusLost = { [weak self] in self?.menus?.restoreLocalMenus() }
    }

    /// For the activity log. No titles, file names or typed text.
    private func note(_ kind: ActivityEvent.Kind, _ text: String) { activity.add(kind, text, mac: name) }

    @ObservationIgnored private var wasStalled = false
    /// The connection went while the microphone was on. Said once it's back, because trying again clears what was said before.
    @ObservationIgnored private var hasLostMicrophone = false

    private func stalled(_ isStalled: Bool) {
        floats.forEachView { $0.isStalled = isStalled }
        updateStrips()
        if isStalled { if microphone.cut(.interrupted) { hasLostMicrophone = true } } else { hasLostMicrophone = false }
        guard isStalled != wasStalled else { return }
        wasStalled = isStalled
        if isStalled { note(.problem, "Stopped answering") } else { note(.connection, "Answers again") }
    }

    var store: ConnectionStore { settings.store }
    var id: UUID? { settings.id }
    var name: String { settings.name }
    var savedConnection: SavedConnection? { settings.latest }
    var isConnected: Bool { if case .connected = phase { true } else { false } }
    var color: ConnectionColor { settings.color }
    var isStalled: Bool { link.isStalled }
    var isDirect: Bool { link.isDirect }
    var directSummary: String { link.directSummary }
    var stallLimit: Int {
        get { link.stallLimit }
        set { link.stallLimit = newValue }
    }
    var stallTime: Duration {
        get { link.stallTime }
        set { link.stallTime = newValue }
    }

    // MARK: Pictures for the window list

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
        link.send(.watchThumbnails(width: width, app: isOverviewShown ? overviewApp : listedApp))
    }

    // MARK: Settings, which take effect at once

    /// Plays the sound of the apps with a floating window.
    var hearsApps: Bool {
        get { settings.hearsApps }
        set {
            guard newValue != hearsApps else { return }
            settings.change { $0.hearsApps = newValue }
            link.send(.streamSound(newValue))
            if !newValue { sound.stop() }
        }
    }

    /// Whether the window list shows its apps. Folding them away selects the Mac, or the selection would be out of sight.
    var isExpanded: Bool {
        get { settings.isExpanded }
        set {
            guard newValue != isExpanded else { return }
            settings.change { $0.isCollapsed = !newValue }
            if !newValue { listedApp = nil }
        }
    }

    var quality: StreamQuality {
        get { settings.quality }
        set {
            guard newValue != quality else { return }
            settings.change { $0.quality = newValue }
            link.send(.quality(newValue))
        }
    }

    /// Whether the other Mac's own displays are black.
    var hidesScreen: Bool {
        get { settings.hidesScreen && curtainEnd == nil }
        set {
            if newValue != hidesScreen { hideScreen(newValue) }
        }
    }
    private func hideScreen(_ hides: Bool) {
        settings.change { $0.hidesScreen = hides }
        curtainEnd = nil
        link.send(.curtain(hides))
    }
    /// Whether its login session has a display as big as this Mac's screen, so its windows can get as big as the space they have here.
    var givesRoom: Bool {
        get { settings.givesRoom }
        set {
            if newValue != givesRoom { settings.change { $0.givesRoom = newValue } }
            updateRoom()
        }
    }
    /// What it was asked for last on this connection, `nil` for its own displays.
    private var askedRoom: ClientMessage?
    /// It said that it can't make one, after trying for some minutes. Not asked again on this connection, until the user turns it on anew.
    private var isRoomRefused = false
    /// The user has heard so. Once is enough, also when it's refused again the next time.
    private var saidRoomRefused = false

    /// Asks for a display like the biggest screen here, or for its own again, when that isn't what it has. Only a screen with twice the pixels
    /// can show a sharp display's.
    func updateRoom() {
        if !givesRoom { (isRoomRefused, saidRoomRefused) = (false, false) }
        var wanted: ClientMessage?
        if isConnected, givesRoom, !isRoomRefused, let screen = NSScreen.screens.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) {
            wanted = .roomyScreen(size: screen.frame.size, isSharp: screen.backingScaleFactor >= 2)
        }
        guard wanted != askedRoom else { return }
        askedRoom = wanted
        link.send(wanted ?? .roomyScreen(size: nil, isSharp: false))
    }
    /// Why it isn't black although it should be.
    private(set) var curtainEnd: CurtainEnd? {
        didSet { floats.isUncovered = curtainEnd == .escape }
    }
    /// Whoever pressed Esc there may have left since: it holds only this long for a connection that comes back by itself.
    @ObservationIgnored var escapeLasts = CurtainRules.escapeLasts
    @ObservationIgnored private var escapedAt = ContinuousClock.now

    /// The editor is about to save this. What isn't here follows the saved connection by itself, or waits for the next time, like the address.
    func apply(_ edited: SavedConnection) {
        // Until it's connected, the name tells which attempt this is. With another address it may be another Mac's, and the lock card would ask
        // for that one's password.
        if isConnected, edited.route == settings.current?.route { settings.rename(edited.name) }
        quality = edited.quality ?? .standard
        // Someone there may have ended the black screen, so `hidesScreen` can't tell. It only comes back if the user changed this.
        let hides = edited.hidesScreen ?? true
        if hides != settings.hidesScreen { hideScreen(hides) }
        givesRoom = edited.givesRoom ?? false
    }

    /// Whether its menu bar icons slide out at the top of the screen.
    var showsMenuBar: Bool {
        get { settings.showsMenuBar }
        set {
            guard newValue != showsMenuBar else { return }
            settings.change { $0.showsMenuBar = newValue }
            updateStrips()
        }
    }
    /// Whether its Dock slides out where this Mac's own is.
    var showsDock: Bool {
        get { settings.showsDock }
        set {
            guard newValue != showsDock else { return }
            settings.change { $0.showsDock = newValue }
            updateStrips()
        }
    }
    /// Whether its display takes the shape of this Mac's while its whole screen is open here.
    var fitsScreen: Bool {
        get { settings.fitsScreen }
        set {
            guard newValue != fitsScreen else { return }
            settings.change { $0.fitsScreen = newValue }
            for controller in controllers.values where RemoteWindow.isScreen(controller.id) {
                controller.isFitted = newValue
                link.send(.fitScreen(windowID: controller.id, size: newValue ? controller.localScreenSize : nil))
            }
        }
    }

    /// Whether what pops up there shows up here, too. Turning it on asks macOS for permission first.
    var showsNotifications: Bool {
        get { settings.showsNotifications }
        set {
            guard newValue != showsNotifications else { return }
            guard newValue else { return setNotifications(false) }
            // The user may have gone on to another connection by the time they answer.
            Task { [id] in
                let isAllowed = await notifier?.askPermission() ?? false
                guard id == self.id else { return }
                if isAllowed { setNotifications(true) } else { errorMessage = Notifier.deniedHint }
            }
        }
    }
    @ObservationIgnored private var watchesNotifications = false

    private func setNotifications(_ isOn: Bool) {
        settings.change { $0.showsNotifications = isOn }
        updateNotifications()
    }

    /// The editor can change it, too.
    func updateNotifications() {
        let isWanted = isConnected && showsNotifications
        guard isWanted != watchesNotifications else { return }
        watchesNotifications = isWanted
        link.send(.watchNotifications(isWanted))
    }

    private func show(_ notification: RemoteNotification) {
        guard showsNotifications, let id else { return }
        let notification = notification.limited
        notifier?.post(LocalNotification(mac: id, app: notification.app, bundleID: notification.bundleID, title: notification.title,
                                         subtitle: notification.origin(mac: name), body: notification.body,
                                         icon: icons[notification.app] ?? notification.bundleID.flatMap { appIcons[$0] }))
    }

    /// Clicked before the list of apps was there.
    @ObservationIgnored private var notifiedApp: (name: String, bundleID: String?)?

    /// A click on a notification: the app's windows come forward, or it's opened there.
    func openNotified(app name: String, bundleID: String?) {
        let app = apps.first { $0.id == bundleID } ?? apps.first { $0.name == name }
        let name = app?.name ?? name
        if !controllers(of: name).isEmpty {
            activate(app: name)
        } else if let app {
            open(app)
        } else if let window = windows.first(where: { $0.app == name && !$0.isScreen }) {
            bringToFront(window)
        } else if apps.isEmpty, !name.isEmpty {
            notifiedApp = (name, bundleID)
            loadApps()
        }
    }

    @ObservationIgnored private(set) var menuBar: MenuBarStrip?
    @ObservationIgnored private(set) var dockStrip: DockStrip?
    /// An app was chosen there, and its windows are in front.
    @ObservationIgnored var onDockDone: (() -> Void)?
    /// One of them came or went.
    @ObservationIgnored var onStripChange: (() -> Void)?

    func updateStrips() {
        let isWanted = isConnected && showsMenuBar && (status?.version ?? 0) >= 14
        if isWanted != (menuBar != nil) {
            menuBar?.close()
            menuBar = isWanted ? MenuBarStrip(files: files) { [weak self] in self?.link.send($0) } : nil
            onStripChange?()
        }
        menuBar?.use(name: name, color: color)
        let wantsDock = isConnected && showsDock && (status?.version ?? 0) >= 17
        if wantsDock != (dockStrip != nil) {
            dockStrip?.close()
            dockStrip = wantsDock ? DockStrip { [weak self] in self?.refreshApps() } open: { [weak self] in self?.openFromDock($0) } : nil
            if let dockStrip {
                dockStrip.sections = { [weak self] in self?.dockMenu(of: $0) ?? [] }
                dockStrip.choose = { [weak self] in self?.choose($0, of: $1) }
                for (id, icon) in appIcons { dockStrip.setIcon(icon, for: id) }
                dockStrip.show(apps)
                // Before it's needed, so it's there at once.
                refreshApps()
            }
            onStripChange?()
        }
        let problem: StripProblem? = isStalled ? .stalled : lock != nil ? .locked : nil
        menuBar?.problem = problem
        dockStrip?.use(name: name, color: color)
        dockStrip?.problem = problem
    }

    /// Every icon comes again with the list, so not each time the Dock slides out.
    func refreshApps() {
        guard appsAskedAt.map({ $0.duration(to: .now) > .seconds(10) }) ?? true else { return }
        loadApps()
    }

    /// Like a click in the Dock: what is here already comes forward, the rest is opened there.
    private func openFromDock(_ app: InstalledApp) {
        if controllers(of: app.name).isEmpty {
            dockStrip?.startsOpening(app.id)
            open(app)
        } else {
            activate(app: app.name)
            onDockDone?()
        }
    }

    // MARK: The window list's menu of an app

    /// Like in the other Mac's Dock. An app that isn't in its list can only be quit through a window that is here.
    func menu(ofApp name: String) -> [[DockMenu.Item]] {
        if let app = apps.first(where: { $0.name == name }) { return dockMenu(of: app) }
        let app = InstalledApp(id: "", name: name, isRunning: true)
        let sections = DockMenu.sections(for: app, windows: windows, here: floating, takesCommands: false)
        return controllers(of: name).isEmpty ? sections : sections + [[DockMenu.Item(title: "Quit", choice: .quit)]]
    }

    func choose(_ choice: DockMenu.Choice, ofApp name: String) {
        if choice == .quit, takesCommands, !controllers(of: name).isEmpty { return quit(app: name) }
        choose(choice, of: apps.first { $0.name == name } ?? InstalledApp(id: "", name: name, isRunning: true))
    }

    /// What a locked or silent Mac wouldn't do.
    var takesCommands: Bool { isConnected && !isStalled && lock == nil }

    private func dockMenu(of app: InstalledApp) -> [[DockMenu.Item]] {
        DockMenu.sections(for: app, windows: windows, here: floating, takesCommands: (status?.version ?? 0) >= 18)
    }

    private func choose(_ choice: DockMenu.Choice, of app: InstalledApp) {
        guard takesCommands else { return }
        switch choice {
        case .window(let id):
            if let window = windows.first(where: { $0.id == id }) { bringToFront(window) }
        case .showAll:
            for window in windows where window.app == app.name && !window.isScreen { setFloating(window, true) }
            activate(app: app.name)
        case .open:
            dockStrip?.startsOpening(app.id)
            open(app)
        case .newWindow:
            dockStrip?.startsOpening(app.id)
            openedAt = .now
            link.send(.newWindow(appID: app.id))
        case .quit:
            link.send(.quitRunningApp(appID: app.id))
            // It may ask to save first.
            activate(app: app.name)
        }
        // Whether it runs has changed, so the next look needs a new list.
        if choice == .open || choice == .quit { appsAskedAt = nil }
        onDockDone?()
    }

    private func view(for id: UInt32) -> RemoteView? { menuBar?.view(for: id) ?? floats.view(for: id) }

    func updateHalos() { controllers.values.forEach { $0.setHalo(settings.halo) } }

    // MARK: Connecting

    func connect(to connection: SavedConnection) {
        disconnect()
        attempt(connection)
        guard phase != .disconnected, !settings.wakeAddresses.isEmpty else { return }
        wakeUntil = .now + wakeTime
        wake()
    }

    private func attempt(_ connection: SavedConnection) {
        tearDown()
        // Another address may be another Mac, where nobody pressed Esc.
        if connection.route != settings.current?.route { curtainEnd = nil }
        settings.use(connection)
        errorMessage = nil
        guard let key = connection.peerKey else {
            reconnect = nil
            errorMessage = "The pairing code for \(connection.name) isn't valid. Edit the connection and enter it again."
            return
        }
        do {
            try link.open(connection.route, key: key)
            phase = .connecting(connection.name)
        } catch {
            reconnect = nil
            errorMessage = error.localizedDescription
        }
    }

    /// For a Mac that was connected before: keeps trying for a while, since the network may not be there yet.
    func reconnect(to connection: SavedConnection) {
        disconnect()
        reconnect = Reconnect(unit: reconnectUnit)
        attempt(connection)
        if phase != .disconnected { wake() }
    }

    func disconnect() {
        if isConnected { note(.connection, "Disconnected") }
        (reconnect, lossMessage, requestedPlaces) = (nil, nil, nil)
        (agentVersion, hasLostMicrophone, isKeptFromLocalNetwork) = (0, false, false)
        stopWaking()
        tearDown()
        curtainEnd = nil
    }

    // MARK: Waking it

    /// Tests never send anything on the real network.
    /// Only macOS can keep the app from the local network, so tests say that it did.
    @ObservationIgnored var isKept: (PeerConnection) -> Bool {
        get { link.isKept }
        set { link.isKept = newValue }
    }
    @ObservationIgnored var sendWake: @Sendable ([Data]) -> Void = { WakeSender.send($0) }
    /// How long to go on trying, from the first attempt. Tests shorten it.
    @ObservationIgnored var wakeTime = Duration.seconds(45)
    @ObservationIgnored private var wakeUntil: ContinuousClock.Instant?
    @ObservationIgnored private var waking: Task<Void, Never>?
    /// The first attempt has failed, so it may be asleep.
    private(set) var isWaking = false

    /// Sends what wakes the Mac a few times, as any may get lost. Returns at once, and does nothing without its addresses.
    private func wake() {
        let packets = settings.wakeAddresses.compactMap(WakeOnLAN.packet)
        waking?.cancel()
        guard !packets.isEmpty else { return }
        waking = Task.detached { [sendWake] in
            for pause in [0, 1, 2] {
                try? await Task.sleep(for: .seconds(pause))
                guard !Task.isCancelled else { return }
                sendWake(packets)
            }
        }
    }

    private func stopWaking() {
        waking?.cancel()
        wakeUntil = nil
        isWaking = false
    }

    /// There while a lost connection is being brought back.
    private var reconnect: Reconnect?
    var isReconnecting: Bool { reconnect != nil && !isConnected }
    /// The last attempt didn't get onto the local network, and the next one won't either until the user allows it: no reason to stop trying, but one to say so.
    private(set) var isKeptFromLocalNetwork = false
    @ObservationIgnored private var retrying: Task<Void, Never>?
    /// What to say if that doesn't work.
    @ObservationIgnored private var lossMessage: String?
    @ObservationIgnored private var connectedAt = SuspendingClock.now
    /// Tests shorten it.
    @ObservationIgnored var reconnectUnit = Duration.seconds(1)
    /// As it said last. A connection that breaks right away hasn't heard it.
    @ObservationIgnored private var agentVersion = 0
    /// Older agents don't say that another client took over. Coming back to one of them could take the connection from that client.
    private var mayReconnect: Bool { agentVersion >= 18 || link.hasGivenUp }

    private func tearDown() {
        // Before the windows close. An attempt that failed has none to remember.
        if hasPlacedWindows { settings.keep(floats.places) }
        hasPlacedWindows = false
        // What was in the way may be gone the next time: the window server has no display to give for minutes after one went away.
        (askedRoom, isRoomRefused) = (nil, false)
        awaited = nil
        retrying?.cancel()
        retrying = nil
        asking?.cancel()
        asking = nil
        agentUpdate?.cancel()
        agentUpdate = nil
        (hasAskedForKey, awaitsKey) = (false, false)
        let wasOpen = link.peer != nil
        wasStalled = false
        // First, so closing the floating windows below sends nothing.
        link.close()
        microphone.turnOff()
        clipboard.use(nil)
        files.use(nil)
        if wasOpen {
            sound.stop()
            // The next network may need less in reserve.
            sound = SoundPlayer()
        }
        menuBar?.close()
        dockStrip?.close()
        (menuBar, dockStrip, appsAskedAt) = (nil, nil, nil)
        floats.closeAll()
        (watchesNotifications, notifiedApp) = (false, nil)
        windows = []
        listedApp = nil
        lock = nil
        opening = OpeningApps()
        (openedEarly, shownUnannounced) = (nil, [:])
        show(nil as SystemPrompt?)
        (unlockedFrom, lockScreenID) = (nil, nil)
        // Whoever pressed Esc there is likely still at that Mac when this one comes back by itself.
        if curtainEnd != .escape || !CurtainRules.holds(escapeFor: escapedAt.duration(to: .now), lasts: escapeLasts) { curtainEnd = nil }
        onDockChange?()
        icons = [:]
        thumbnails = [:]
        apps = []
        appIcons = [:]
        status = nil
        phase = .disconnected
    }

    private func start(_ peer: PeerConnection) {
        phase = .connected(name)
        isKeptFromLocalNetwork = false
        connectedAt = .now
        lossMessage = nil
        if case .ssh = settings.current?.route { note(.connection, "Connected through SSH") } else { note(.connection, "Connected") }
        if case .network = settings.current?.route, case .hostPort(let host, _) = peer.remoteEndpoint { settings.keep(address: "\(host)") }
        files.use(peer)
        clipboard.use(peer)
        retryUntil = nil
        stopWaking()
        if let key = settings.current?.key { peer.send(.usesKey(id: key.id, isReturning: reconnect == nil ? nil : true)) }
        peer.send(.quality(quality))
        peer.send(.streamSound(hearsApps))
        if hidesScreen { peer.send(.curtain(true)) } else if settings.hidesScreen, curtainEnd == .escape { note(.screen, "Left the screen there visible after someone's Esc") }
        updateRoom()
        updateNotifications()
        if isListVisible { watchThumbnails() }
        if hasLostMicrophone { errorMessage = MicrophoneProblem.interrupted.explanation(for: name) }
        hasLostMicrophone = false
    }

    private func ended(_ reason: String?) {
        let wasConnecting = phase == .connecting(name), isPaired = settings.current?.key != nil, isTunnel = link.peer == nil
        // Before the link closes and forgets it.
        let isKept = link.wasKeptFromLocalNetwork
        if isKept, !isKeptFromLocalNetwork { note(.problem, "macOS keeps Driftpanes from the local network") }
        isKeptFromLocalNetwork = isKept
        let mayBeAsleep = wakeUntil.map { .now < $0 } == true && !link.wasRefused
        if wasConnecting, mayBeAsleep || retryUntil.map({ .now < $0 }) == true, let current = settings.current {
            tearDown()
            if mayBeAsleep {
                isWaking = true
                wake()
            }
            phase = .connecting(current.name)
            agentUpdate = Task {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                agentUpdate = nil
                attempt(current)
            }
            return
        }
        if isConnected {
            if microphone.state != .off { hasLostMicrophone = true }
            // One that ends right away each time isn't asked again and again.
            let isNew = reconnect == nil || connectedAt.duration(to: .now) > reconnectUnit * 60
            if !mayReconnect { reconnect = nil } else if isNew { reconnect = Reconnect(unit: reconnectUnit) }
            lossMessage = "Disconnected from \(name). \(reason ?? "")"
            if reconnect != nil { note(.problem, "Lost the connection. \(reason ?? "")".trimmingCharacters(in: .whitespaces)) }
        }
        // It is awake then, but doesn't know this Mac any more. That error says more than the loss.
        let wasRefused = link.wasRefused
        if !wasRefused, let pause = reconnect?.next(), let latest = settings.latest {
            let hadWindows = !floats.places.isEmpty
            retry(latest, after: pause)
            // They are all gone now, and only the window list says why.
            if hadWindows { onAttention?() }
            return
        }
        let loss = wasRefused ? nil : lossMessage
        (reconnect, lossMessage) = (nil, nil)
        stopWaking()
        note(.problem, "\(wasConnecting ? "Couldn't connect." : "Lost the connection.") \(reason ?? "")".trimmingCharacters(in: .whitespaces))
        tearDown()
        if !isKept, loss == nil, !isTunnel, !wasRefused { return explainNoAgent(isPaired: isPaired, reason: reason) }
        errorMessage = if isKept { "Couldn't connect to \(name). \(LocalNetwork.explanation)" }
            else if let loss { loss }
            else if isTunnel { "Couldn't connect to \(name). \(reason ?? "")" }
            else { NoAgent.refusal(name: name, isPaired: isPaired, reason: reason) }
    }

    /// No agent answered: most often because nobody has logged in there since that Mac started. Through SSH it is there, and can be asked.
    private func explainNoAgent(isPaired: Bool, reason: String?) {
        let name = name
        func explain(_ screen: NoAgent.Screen?) {
            if screen == .nobody { note(.problem, "Nobody is logged in there") }
            errorMessage = NoAgent.explanation(name: name, isPaired: isPaired, screen: screen, reason: reason)
            // Not where Screen Sharing would have nowhere to go.
            if case .network = settings.current?.route, knownEndpoint == nil { return }
            screenOffer = errorMessage
        }
        guard case .ssh(let destination, let port, _) = settings.current?.route else { return explain(nil) }
        // Still trying, as far as anyone can see: it takes a few seconds.
        phase = .connecting(name)
        asking = Task { [sshExecutable] in
            let answer = await SSHTunnel.answer(to: NoAgent.question, on: destination, port: port, executable: sshExecutable)
            // The user may have tried again meanwhile, or given up.
            guard !Task.isCancelled else { return }
            phase = .disconnected
            explain(answer.flatMap(NoAgent.screen))
        }
    }

    private func retry(_ connection: SavedConnection, after pause: Duration) {
        tearDown()
        phase = .connecting(connection.name)
        retrying = Task {
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            retrying = nil
            // Without waking it: someone may just have put it to sleep. The editor may have changed the connection meanwhile.
            attempt(settings.latest ?? connection)
            if phase == .disconnected { stopWaking() }
        }
    }

    /// Coming back would take the connection from the other client, and that one would do the same.
    private func replaced() {
        note(.connection, "Another Mac took over")
        let name = name
        (reconnect, lossMessage) = (nil, nil)
        tearDown()
        errorMessage = "Another Mac has connected to \(name). It can only be connected to one at a time."
    }

    // MARK: Pairing

    /// Tests against real agents turn it off: it would use up the code of the real app.
    @ObservationIgnored var pairs = true
    @ObservationIgnored private var hasAskedForKey = false
    /// Until the first answer. The agent has no reason to send another.
    @ObservationIgnored private var awaitsKey = false

    /// Exchanges the pairing code for a key that belongs to this connection only. Only if that can be saved.
    private func pairIfNeeded(_ status: AgentStatus) {
        guard pairs, !hasAskedForKey, (status.version ?? 0) >= 12, settings.isSaved, let current = settings.current, current.key == nil else { return }
        (hasAskedForKey, awaitsKey) = (true, true)
        link.send(.pair(id: current.id, name: Host.current().localizedName ?? "Mac", code: current.code))
    }

    private func paired(_ key: Data) {
        guard awaitsKey else { return }
        awaitsKey = false
        // The agent gives up the code once it hears this, so the key must be safe by then.
        if let id, settings.pair(with: key) {
            link.send(.usesKey(id: id))
            note(.pairing, "Paired")
        }
    }

    // MARK: The agent's version

    @ObservationIgnored private let agent: URL?
    private var agentUpdate: Task<Void, Never>?
    @ObservationIgnored private var retryUntil: ContinuousClock.Instant?
    var isUpdatingAgent: Bool { agentUpdate != nil && !isWaking }

    enum VersionProblem { case agentIsOlder, clientIsOlder }
    /// Of the agent there, compared with this app.
    var versionProblem: VersionProblem? {
        guard let status else { return nil }
        return Self.versionProblem(of: status, client: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
    }

    static func versionProblem(of status: AgentStatus, client: String?) -> VersionProblem? {
        let version = status.version ?? 0
        if version != AgentStatus.currentVersion { return version < AgentStatus.currentVersion ? .agentIsOlder : .clientIsOlder }
        guard let agent = status.appVersion.flatMap(AppVersion.init), let client = client.flatMap(AppVersion.init), agent != client else { return nil }
        // They understand each other. The app updates itself, so only the agent needs a hint, and not for every trial version.
        return agent.release < client.release ? .agentIsOlder : nil
    }

    /// Over SSH this app can put its own agent there.
    var canUpdateAgent: Bool {
        guard case .ssh = settings.current?.route else { return false }
        return agent != nil && versionProblem == .agentIsOlder && !hasUpdatedAgent
    }

    /// It was updated over SSH, and yet the one here is as old as before: someone else's, from another copy of the app.
    var isAgentUpdatedElsewhere: Bool { hasUpdatedAgent && versionProblem == .agentIsOlder }
    private var hasUpdatedAgent = false

    /// Replaces the agent and connects again.
    func updateAgent() {
        guard canUpdateAgent, let agent, let current = settings.current, case .ssh(let destination, let port, _) = current.route else { return }
        disconnect()
        phase = .connecting(current.name)
        agentUpdate = Task {
            do {
                let installed = try await AgentInstaller.install(agent, on: destination, port: port, sshExecutable: sshExecutable)
                guard !Task.isCancelled else { return }
                agentUpdate = nil
                hasUpdatedAgent = true
                note(.app, "Updated the agent")
                // It is open, but may not listen yet.
                retryUntil = .now + .seconds(15)
                if let current = settings.current, current.key == nil, current.isFor(installed.userID) { settings.change { $0.code = installed.code.value } }
                if let current = settings.current { attempt(current) }
            } catch {
                guard !Task.isCancelled else { return }
                disconnect()
                note(.problem, "The agent couldn't be updated")
                errorMessage = "The agent on \(current.name) couldn't be updated. \(error.localizedDescription)"
            }
        }
    }

    // MARK: Receiving

    private func handle(_ event: PeerConnection.Event) {
        switch event {
        case .ready: if let peer = link.peer { start(peer) }
        case .packet(.video(let frame)) where frame.windowID == RemoteWindow.menuBarID: menuBar?.show(frame)
        case .packet(.video(let frame)): view(for: frame.windowID)?.show(frame)
        case .packet(.file(let chunk)): files.receive(chunk)
        case .packet(.sound(let moment)): if hearsApps { playSound(moment) }
        case .packet(.message(.agent(let message))): handle(message)
        case .packet(.message(.shared(let message))): handle(message)
        case .packet(.message): break
        case .closed(let reason): ended(reason)
        }
    }

    private func handle(_ message: SharedMessage) {
        switch message {
        case .clipboard(let content): clipboard.received(content)
        case .transferStarted(let id, let entries): files.started(id, entries: entries)
        case .transferFinished(let id, let problem): files.finished(id, problem: problem)
        }
    }

    private func handle(_ message: AgentMessage) {
        switch message {
        case .status(let status):
            self.status = status
            agentVersion = status.version ?? 0
            pairIfNeeded(status)
            settings.keep(userID: status.users?.first(where: \.isCurrent)?.id)
            if let addresses = status.wakeAddresses { settings.keep(wakeAddresses: addresses) }
            clipboard.takesFiles = (status.version ?? 0) >= 11
            updateLock(status)
            floats.forEachView { apply(status, to: $0) }
            updateStrips()
        case .notification(let notification): show(notification)
        case .paired(let key):
            paired(key)
        case .replaced:
            replaced()
        case .windows(let windows):
            self.windows = windows
            // Its last window is gone.
            if let listedApp, !windows.contains(where: { $0.app == listedApp }) { self.listedApp = nil }
            thumbnails = thumbnails.filter { id, _ in windows.contains { $0.id == id } }
            floats.update(windows)
            placeWindows()
            if let id = openedEarly, windows.contains(where: { $0.id == id }) { windowOpened(id) }
        case .appIcon(let app, let png):
            icons[app] = NSImage(data: png)
            onDockChange?()
        case .apps(let installed):
            apps = installed
            dockStrip?.show(installed)
            if let notifiedApp, !installed.isEmpty {
                self.notifiedApp = nil
                openNotified(app: notifiedApp.name, bundleID: notifiedApp.bundleID)
            }
            openAwaited()
        case .launcherIcon(let id, let png):
            appIcons[id] = NSImage(data: png)
            dockStrip?.setIcon(appIcons[id], for: id)
        case .appFailed(let name, let reason):
            dockStrip?.finishedOpening()
            opening.failed(name)
            awaited?.places.removeAll { $0.app == name }
            errorMessage = "\(name) didn't open a window. \(reason)"
            note(.problem, "\(name) didn't open a window")
        case .thumbnail(let id, let jpeg):
            guard windows.contains(where: { $0.id == id }), let picture = NSImage(data: jpeg) else { return }
            thumbnails[id] = picture
            controllers[id]?.view(for: id)?.showPreview(picture)
        case .videoFormat(let id, let sets, let pixelsPerPoint):
            view(for: id)?.setParameterSets(sets, pixelsPerPoint: pixelsPerPoint)
        case .cornerRadius(let id, let radius):
            if let view = menuBar?.view(for: id) { view.setCornerRadius(radius * view.scale) } else { floats.setCornerRadius(radius, for: id) }
        case .popups(let popups):
            floats.updatePopups(popups)
            menuBar?.updatePopups(popups)
        case .menuBar(let icons):
            menuBar?.resized(to: icons)
        case .windowOpened(let id):
            windowOpened(id)
        case .appCameForward(let id):
            guard let window = windows.first(where: { $0.id == id }) else { return }
            // By now the user may be typing somewhere else.
            if hasFocusedWindow { bringToFront(window) } else if controllers[id] == nil { floats.openInBackground(window) }
        case .clicked(let id, let problem):
            floats.view(for: id)?.clickAnswered(problem)
        case .unlockFailed(let problem):
            lock?.failed(problem)
        case .systemPrompt(let prompt):
            show(prompt)
        case .curtainEnded(let reason):
            (curtainEnd, escapedAt) = (reason, .now)
            note(.screen, reason == .escape ? "Someone there ended the black screen with Esc" : "The screen there couldn't be made black")
            if reason == .escape { floats.forEachView { $0.tellUncovered() } }
        case .microphoneState(let state):
            microphone.answered(state)
        case .roomyScreenMade(let isMade):
            guard !isMade, givesRoom, !isRoomRefused else { return }
            (isRoomRefused, askedRoom) = (true, nil)
            note(.problem, "No screen as big as this Mac's could be made there")
            // Once, not after every time the connection comes back.
            guard !saidRoomRefused else { return }
            saidRoomRefused = true
            errorMessage = "\(name) couldn't make a screen as big as this Mac's, so its windows stay within its own screen. It's asked again the next time it connects."
        case .screenFitted(_, let isFitted):
            guard !isFitted, fitsScreen else { return }
            fitsScreen = false
            errorMessage = "The display of \(name) has no size in the shape of this Mac's."
        case .roomyScreenHeld:
            note(.screen, "Someone is using \(name): no screen as big as this Mac's for now")
        case .screenKept:
            note(.screen, "Someone is using \(name): its display keeps its size")
        case .windowDragStarted(let id):
            controllers[id]?.startWindowDrag()
        case .windowZoomed(let id):
            controllers[id]?.zoom()
        case .menu(let id, let entries):
            if id == focusedID { menus?.show(entries) }
        case .streamFailed(let id, let reason):
            controllers[id]?.close()
            errorMessage = "The remote window stopped: \(reason)"
            note(.problem, "A window stopped: \(reason)")
        case .filesCopied(let id, let names, let size):
            clipboard.filesCopied(id, names: names, size: size)
        case .copiedPrivately:
            clipboard.copiedPrivately()
        case .fileDragStarted(let id, let windowID, let dragged):
            view(for: windowID)?.remoteDragStarted(id, files: dragged)
        case .filesDropped(let id, let problem):
            files.dropped(id, problem: problem)
        }
    }

    /// A window the agent announced before the list that has it: its list goes out a moment after it's made.
    @ObservationIgnored private var openedEarly: UInt32?
    /// Apps whose sign went because a window of theirs came without the agent's word, and since when.
    @ObservationIgnored private var shownUnannounced: [String: ContinuousClock.Instant] = [:]

    private func windowOpened(_ id: UInt32) {
        guard let window = windows.first(where: { $0.id == id }) else { return openedEarly = id }
        openedEarly = nil
        // One whose sign went with another window is still the one that was asked for, as long as the agent looks for it.
        let wasShown = shownUnannounced.removeValue(forKey: window.app).map { $0.duration(to: .now) < OpeningApps.patience } ?? false
        let wasOpening = opening.opened(windowOf: window.app, hadWindows: !controllers(of: window.app).isEmpty) || wasShown
        let isRecent = openedAt.map { $0.duration(to: .now) < recentTime } ?? false || menuBar?.awaitsWindow == true
        let isAwaited = isRecent || wasOpening
        if openedAt != nil { dockStrip?.finishedOpening() }
        if controllers[id] != nil {
            // The app was asked for, and is here already.
            if openedAt != nil, isAwaited { bringToFront(window) }
            return openedAt = nil
        }
        guard isAwaited || !controllers(of: window.app).isEmpty else { return }
        openedAt = nil
        // Whoever is typing somewhere else, maybe for another Mac, mustn't lose the keyboard to it.
        // So does whoever has gone on to something else because it took so long.
        if isRecent || hasFocusedWindow || (isAwaited && NSApp.isActive) { floats.open(window).show() } else { floats.openInBackground(window) }
    }

    // MARK: Prompts of macOS there

    @ObservationIgnored private(set) var promptPanel: PromptPanel?

    /// The user may have closed the form. Then only another prompt opens it again.
    private func show(_ prompt: SystemPrompt?) {
        if let prompt, let promptPanel, promptPanel.model.prompt.id == prompt.id { return promptPanel.model.update(prompt) }
        let hadKeyboard = hasFocusedWindow && NSApp.isActive
        promptPanel?.close()
        promptPanel = nil
        guard let prompt else { return }
        let model = RemotePrompt(mac: name, prompt: prompt) { [weak self] in self?.link.send(.answerPrompt(id: prompt.id, values: $0, button: $1)) }
        promptPanel = PromptPanel(model, over: focusedID.flatMap { controllers[$0]?.window }, takesKeyboard: hadKeyboard)
    }

    // MARK: Lock

    private func apply(_ status: AgentStatus, to view: RemoteView) {
        view.expectsClickAnswers = (status.version ?? 0) >= 9
        view.hasExactPictures = (status.version ?? 0) >= 23
        // A whole screen shows the lock screen itself.
        view.lock = RemoteWindow.isScreen(view.windowID) ? nil : lock
        view.onUnlock = { [weak self, id = view.windowID] in self?.unlock(from: id) }
    }

    private func updateLock(_ status: AgentStatus) {
        if (status.isLocked == true) != (lock != nil) { note(.screen, lock == nil ? "Locked" : "Unlocked") }
        if status.isLocked == true { microphone.cut(.lockedMeanwhile) }
        if status.isLocked != true {
            lock = nil
            if let lockScreenID, let screen = controllers[lockScreenID] {
                // Only from there: the user may be typing in another window by now.
                let wasInFront = screen.window.isKeyWindow
                screen.close()
                if wasInFront, let unlockedFrom { controllers[unlockedFrom]?.bringToFront() }
            }
            (unlockedFrom, lockScreenID) = (nil, nil)
        } else if let lock {
            if lock.since != status.lockedSince { lock.since = status.lockedSince }
            if lock.logins != status.logins ?? [] { lock.logins = status.logins ?? [] }
        } else {
            lock = RemoteLock(name: name, since: status.lockedSince, user: status.user ?? "", logins: status.logins ?? []) { [weak self] in
                self?.link.send(.unlock(user: $0, password: $1))
            } openScreen: { [weak self] in self?.showLockScreen() == true } openWindows: { [weak self] name in
                guard let self, let user = users.first(where: { $0.name == name && !$0.isCurrent && $0.port != nil }) else { return }
                onOpenUser?(user)
            }
        }
        let withAgent = Set(users.filter { !$0.isCurrent && $0.port != nil }.map(\.name))
        if let lock, lock.usersWithAgent != withAgent { lock.usersWithAgent = withAgent }
        onDockChange?()
    }

    /// In a window like any other: a whole screen takes mouse and keyboard also while it's locked.
    private func showLockScreen() -> Bool {
        guard let screen = windows.first(where: \.isScreen) else { return false }
        if controllers[screen.id] == nil { lockScreenID = screen.id }
        floats.bringToFront(screen)
        return true
    }

    /// Opens the lock screen, where the user types the password. `id` is the window to come back to.
    func unlock(from id: UInt32? = nil) {
        unlockedFrom = id
        lock?.showScreen()
    }

    // MARK: Others who use that Mac

    /// Everyone with an account there.
    var users: [MacUser] { status?.users ?? [] }

    func route(to user: MacUser) -> SavedConnection.Route? { settings.current?.route.leading(to: user) }

    /// The error that Screen Sharing is an answer to: no agent answered there, and it is a way to log in or to open one.
    @ObservationIgnored private var screenOffer: String?
    var offersScreenSharing: Bool { errorMessage != nil && errorMessage == screenOffer }
    /// Asking that Mac whether anyone is logged in, before saying why it couldn't be connected to.
    @ObservationIgnored private var asking: Task<Void, Never>?
    /// Where that Mac is or last was, if it's one found by name: only ever where its agent answered with the right key.
    private var knownEndpoint: NWEndpoint? {
        link.peer?.remoteEndpoint ?? settings.latest?.address.map { .hostPort(host: NWEndpoint.Host($0), port: .any) }
    }

    /// That Mac's whole screen, in Screen Sharing. Also for one where no agent answered: there it may be the only way in.
    func shareScreen() {
        Task {
            do { try await openScreenSharing() } catch {
                errorMessage = "Couldn't open Screen Sharing for \(name). \(error.localizedDescription)"
            }
        }
    }

    private func openScreenSharing() async throws {
        guard let current = settings.current else { return }
        try await screenSharing.show(current, found: knownEndpoint)
    }

    // MARK: Bringing windows back

    /// Of its open windows, from back to front.
    var places: [WindowPlace] { floats.places }
    /// From a window set, until the first list of windows arrives.
    @ObservationIgnored private var requestedPlaces: [WindowPlace]?
    /// Windows of apps that are being opened there for a set. `opened` has the apps already asked for.
    @ObservationIgnored private var awaited: (places: [WindowPlace], opened: Set<String>, until: ContinuousClock.Instant)?
    /// The first list has come, so what is open here counts from now on.
    @ObservationIgnored private var hasPlacedWindows = false

    /// Opens windows where they were, and the apps there that have none. Waits for the connection if need be.
    func open(_ places: [WindowPlace]) {
        guard hasPlacedWindows else { return requestedPlaces = places }
        for match in WindowPlace.matches(places, in: windows) { floats.openInBackground(match.window, at: match.place) }
        let rest = places.filter { place in !windows.contains { $0.app == place.app } }
        guard !rest.isEmpty else { return }
        awaited = (rest, [], .now + .seconds(45))
        // The agent opens apps from the list it sent.
        if apps.isEmpty { loadApps() } else { openAwaited() }
    }

    private func openAwaited() {
        guard var waiting = awaited else { return }
        for app in Set(waiting.places.map(\.app)).subtracting(waiting.opened) {
            waiting.opened.insert(app)
            if let app = apps.first(where: { $0.name == app }) { link.send(.openApp(id: app.id)) }
        }
        awaited = waiting
    }

    /// After every list of windows. The first one of a connection brings back those from before.
    private func placeWindows() {
        if !hasPlacedWindows, !windows.isEmpty {
            hasPlacedWindows = true
            if let requested = requestedPlaces {
                requestedPlaces = nil
                open(requested)
            } else {
                for match in WindowPlace.matches(settings.latest?.places ?? [], in: windows, replacesMinimized: false) { floats.openInBackground(match.window, at: match.place) }
            }
        }
        guard let waiting = awaited else { return }
        guard .now < waiting.until, !waiting.places.isEmpty else { return awaited = nil }
        for match in WindowPlace.matches(waiting.places, in: windows.filter { controllers[$0.id] == nil }) {
            if let index = awaited?.places.firstIndex(of: match.place) { awaited?.places.remove(at: index) }
            floats.openInBackground(match.window, at: match.place)
        }
    }

    // MARK: Floating windows

    var floating: Set<UInt32> { floats.ids }
    var controllers: [UInt32: RemoteWindowController] { floats.controllers }
    var focusedID: UInt32? { floats.focusedID }
    var hasFocusedWindow: Bool { focusedID != nil }

    private func prepare(_ controller: RemoteWindowController) {
        if let window = windows.first(where: { $0.id == controller.id }) { note(.window, window.isScreen ? "Showed the whole screen" : "Showed a window of \(window.app)") }
        // Not every window comes with a word from the agent, and the sign must not outlast it.
        if let app = windows.first(where: { $0.id == controller.id })?.app, opening.apps.contains(where: { $0.name == app }) {
            opening.shown(windowOf: app)
            shownUnannounced[app] = .now
            dockStrip?.finishedOpening()
        }
        controller.setHalo(settings.halo)
        controller.onFit = { [weak self] in self?.fitsScreen = $0 }
        (controller.isFitted, controller.macName) = (fitsScreen, name)
        controller.enlarges = { [settings] in settings.fillsSpaces }
        guard let view = controller.view(for: controller.id) else { return }
        if let status { apply(status, to: view) }
        if let preview = thumbnails[controller.id] { view.showPreview(preview) }
    }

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

    func bringToFront(_ window: RemoteWindow) { floats.bringToFront(window) }

    /// The remote Mac's main screen in a window here.
    func showWholeScreen() {
        if let screen = windows.first(where: \.isScreen) { bringToFront(screen) }
    }

    func toggle(_ window: RemoteWindow) { floats.toggle(window) }

    /// For many at once: they open behind the window list, so it stays within reach and the remote Mac doesn't raise each one.
    func setFloating(_ window: RemoteWindow, _ isFloating: Bool) {
        guard isFloating != (controllers[window.id] != nil) else { return }
        if isFloating { floats.openInBackground(window) } else { controllers[window.id]?.close() }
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
    func loadApps() {
        appsAskedAt = .now
        link.send(.requestApps)
    }
    @ObservationIgnored private var appsAskedAt: ContinuousClock.Instant?

    func open(_ app: InstalledApp) {
        openedAt = .now
        link.send(.openApp(id: app.id))
        opening.start(app.id, name: app.name)
        shownUnannounced[app.name] = nil
        openingTimers[app.id]?.cancel()
        openingTimers[app.id] = Task { [weak self] in
            // One that runs already is here before that, and a sign would only flash.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.showsOpening.insert(app.id)
            self?.updateOpening()
            // The agent gives up before that, and says why.
            try? await Task.sleep(for: self?.openingPatience ?? .zero)
            guard !Task.isCancelled, let self else { return }
            opening.stop(app.id)
            dockStrip?.finishedOpening()
            errorMessage = "\(app.name) is taking very long to open on \(name). Its window will be in the list once it's there."
        }
    }

    /// Apps without a window here yet.
    @ObservationIgnored private(set) var opening = OpeningApps() { didSet { if opening != oldValue { updateOpening() } } }
    @ObservationIgnored var openingPatience = OpeningApps.patience
    @ObservationIgnored private var openingTimers: [String: Task<Void, Never>] = [:]
    /// Those that take long enough to say so.
    @ObservationIgnored private var showsOpening: Set<String> = []

    private func updateOpening() {
        let ids = Set(opening.apps.map(\.id)), mac = ObjectIdentifier(self)
        for (id, timer) in openingTimers where !ids.contains(id) {
            timer.cancel()
            openingTimers[id] = nil
        }
        showsOpening.formIntersection(ids)
        OpeningSign.shared.show(opening.apps.filter { showsOpening.contains($0.id) }.map {
            OpeningSign.Row(id: .init(mac: mac, app: $0.id), app: $0.name, mac: name, icon: appIcons[$0.id])
        }, of: mac)
    }

    /// Quits the app on the remote Mac. Its windows here close when it's really gone: it may ask to save first.
    func quit(app: String) {
        guard let window = windows.first(where: { $0.app == app && floating.contains($0.id) }) else { return }
        link.send(.quitApp(windowID: window.id))
        activate(app: app)
    }

    func stopMirroring(app: String) { controllers(of: app).forEach { $0.close() } }

    /// Stops mirroring the focused window. The remote window stays open.
    func stopMirroringFocused() { focusedID.flatMap { controllers[$0] }?.close() }

    /// Back to this app's own menus, for when its window list is in front.
    func unfocus() {
        floats.forgetFocus()
        menus?.restoreLocalMenus()
    }

    /// A window of another Mac has the keyboard, and takes care of the menus.
    func loseFocus() {
        floats.forgetFocus()
        (openedAt, notifiedApp) = (nil, nil)
    }

    private func focused(_ id: UInt32) {
        onFocus?()
        // The local clipboard is only sent when the user moves into a remote window.
        clipboard.entered()
        if RemoteWindow.isScreen(id) { menus?.showNone() } else { link.send(.requestMenu(windowID: id)) }
    }

    func refreshMenu() {
        if let focusedID, !RemoteWindow.isScreen(focusedID) { link.send(.requestMenu(windowID: focusedID)) }
    }

    func pickMenuItem(_ path: [Int], title: String) {
        if let focusedID { link.send(.performMenuItem(windowID: focusedID, path: path, title: title)) }
    }
}
