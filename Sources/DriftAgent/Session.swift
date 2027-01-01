import AppKit
import DriftCore
import os

/// Everything that lives as long as one client's connection. Passes on what the client asks for, and tells it what changes here.
final class Session {
    let peer: PeerConnection
    private let name: String
    /// For the activity log. No titles, file names or typed text.
    private let note: (ActivityEvent.Kind, String) -> Void
    private let system: AgentSystem
    private let log = Logger(subsystem: "com.mpconsulting.DriftpaneAgent", category: "session")
    private let control: any InputControl
    private let clipboard: Clipboard
    private let windows: FloatedWindows
    private let popups: PopupTracker
    private let menuBar: FloatedMenuBar
    private let screens: FittedScreens
    private var hasRoomyScreen = false
    /// The big screen the client asked for last, also while there is none.
    private var wantedRoom: (size: CGSize, isSharp: Bool)?
    /// It waits, because someone is using this Mac.
    private var isRoomHeld = false
    private var roomMade: ContinuousClock.Instant?
    private var someoneIsHere: Bool { Presence.isThere(sinceInput: system.sinceLocalInput(), sinceChange: roomMade.map { .now - $0 }) }
    /// Asks again for a roomy screen that was refused.
    private var roomTries: Task<Void, Never>?
    /// Displays may be gone for a moment while one changes.
    private var screensSettle: ContinuousClock.Instant?
    private let resizer: WindowResizer
    private let pictures: WindowPictures
    private let launcher: AppLauncher
    private let sound: FloatedSound
    private let microphone: ClientMicrophone
    private let files: AgentFiles
    private let notifications: NotificationWatcher
    private let prompts: PromptWatcher
    private let lane = InputLane()
    private lazy var curtain = Curtain { [weak self] in self?.curtainEnded(.escape) }

    private var loop: Task<Void, Never>?
    private var isEnded: Bool { loop?.isCancelled != false }
    /// Keeps the remote Mac awake, so it doesn't lock halfway through.
    private let activity = ProcessInfo.processInfo.beginActivity(
        options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Driftpanes client connected")
    private var mediaWay = 0
    /// As of the last look, at most half a second ago.
    private var isLocked = false
    private var isRefreshing = false
    private var needsAnotherRefresh = false
    private var refreshes = 0
    private var sentWindows: [RemoteWindow]?
    /// The client waits for the list, so it is asked for once also while captures pause.
    private var needsAnswer = false
    private var sentStatus: AgentStatus?
    /// From a click until the app it may bring up has a window.
    private var handoff: AppHandoff?

    init(peer: PeerConnection, name: String, system: AgentSystem = AgentSystem(), note: @escaping (ActivityEvent.Kind, String) -> Void = { _, _ in }) {
        self.note = note
        self.peer = peer
        self.name = name
        self.system = system
        control = system.makeControl()
        clipboard = system.makeClipboard()
        windows = FloatedWindows(peer: peer, system: system)
        popups = PopupTracker(peer: peer, system: system, windows: windows)
        menuBar = FloatedMenuBar(peer: peer, system: system, windows: windows)
        resizer = WindowResizer(peer: peer, system: system, windows: windows, control: control)
        pictures = WindowPictures(peer: peer, windows: windows)
        launcher = AppLauncher(peer: peer, system: system, windows: windows, note: note)
        sound = FloatedSound(peer: peer, windows: windows)
        microphone = ClientMicrophone(peer: peer, system: system, note: note)
        files = AgentFiles(peer: peer, control: control, system: system, note: note)
        notifications = NotificationWatcher(peer: peer, system: system)
        prompts = PromptWatcher(peer: peer, system: system, windows: windows, note: note)
        screens = FittedScreens(peer: peer, system: system, windows: windows, note: note)
        screens.onChange = { [weak self] in self?.screensSettle = .now + .seconds(8) }
        loop = Task { [weak self] in
            var lastRefresh = ContinuousClock.now - .seconds(1)
            while !Task.isCancelled {
                guard let self else { return }
                if resizer.resizing == nil, ContinuousClock.now - lastRefresh >= .milliseconds(500) {
                    lastRefresh = .now
                    screens.look()
                    lookAtRoom()
                    await refresh()
                }
                files.lookForDrag()
                if !windows.isEmpty || menuBar.isOpen { await lookAtScreen() }
                sound.follow()
                microphone.follow()
                followMediaWay()
                // Menus have to appear quickly, but only matter while something is floating.
                try? await Task.sleep(for: .milliseconds(windows.isEmpty ? 250 : 40))
            }
        }
    }

    func end() {
        loop?.cancel()
        roomTries?.cancel()
        screens.end()
        removeRoomyScreen(isLeaving: true)
        menuBar.close()
        pictures.end()
        launcher.end()
        windows.end()
        sound.end()
        notifications.end()
        prompts.end()
        microphone.turnOff()
        control.releaseAll()
        // Again after whatever is still being replayed.
        lane.end { [control] in control.releaseAll() }
        curtain.hide()
        files.end()
        ProcessInfo.processInfo.endActivity(activity)
    }

    /// The last pictures may have been lost with the old way, and a window that doesn't change sends no others.
    private func followMediaWay() {
        guard peer.mediaWay != mediaWay else { return }
        mediaWay = peer.mediaWay
        log.notice("Video and sound go \(self.peer.isDirect ? "directly" : "through the main connection", privacy: .public)")
        windows.requestKeyframes()
    }

    // MARK: Requests from the client

    func handle(_ chunk: FileChunk) { files.receive(chunk) }

    func handle(_ sound: Sound) { microphone.play(sound) }

    func handle(_ message: SharedMessage) {
        switch message {
        case .clipboard(let content):
            files.somethingElseCopied()
            // In line with the keys: a ⌘V may follow.
            lane.run { [clipboard] in clipboard.write(content) }
        case .transferStarted(let id, let entries): files.started(id, entries: entries)
        case .transferFinished(let id, let problem): files.finished(id, problem: problem)
        }
    }

    func handle(_ message: ClientMessage) {
        switch message {
        // Everything that ends in a click, a key or a window that moves happens in order.
        case .mouse, .scroll, .key, .releaseAllInput, .closeMenus, .focus, .resize, .resizing, .performMenuItem, .startStream, .stopStream, .curtain, .fitScreen, .roomyScreen, .unlock,
             .takeFileDrag, .dropDraggedFiles, .quitApp, .quitRunningApp, .newWindow, .requestMenu, .answerPrompt:
            lane.run { [weak self] in await self?.replay(message) }
        case .dropFiles(let id, let windowID, let position):
            files.arrive(id) { [weak self, lane] in
                let files = $0
                return await lane.ask { await self?.drop(files, on: windowID, at: position) ?? false }
            }
        case .copyFiles(let id): files.copy(id, to: clipboard, in: lane)

        case .watchThumbnails(let width, let app): pictures.watch(width: width.map(ThumbnailSize.limited), app: app)
        case .quality(let quality): windows.use(quality)
        case .requestKeyframe(let id): windows.requestKeyframe(id)
        case .streamSound(let isOn): sound.isOn = isOn
        case .watchNotifications(let isOn): notifications.watch(isOn)
        case .microphone(let isOn): if isOn { microphone.turnOn() } else { microphone.turnOff() }
        case .requestApps: launcher.sendApps()
        case .openApp(let id):
            handoff = nil
            launcher.open(id)
        case .requestFile(let dragID, let index, let transferID): files.send(dragID: dragID, index: index, transferID: transferID)
        case .requestCopiedFiles(let id, let transferID): files.sendCopied(id, transferID: transferID)
        // `AgentServer` sees to these.
        case .pair, .usesKey: break
        }
    }

    /// One at a time, in the order they came.
    private func replay(_ message: ClientMessage) async {
        expectApp(after: message)
        // Whoever moves the pointer from afar is there, not here. Not before a click: it was aimed at the picture of the old size.
        if case .mouse(let input) = message, input.phase == .move {
            await roomPointerMoved()
            if screens.pointerMoved() { await refresh() }
        }
        switch message {
        case .mouse(let input):
            let problem = await click(input)
            if input.phase == .down { peer.send(.clicked(windowID: input.windowID, problem: problem)) }
        // Nothing meant for a window may end up in the lock screen's password field.
        case .scroll(let input) where isLocked && !RemoteWindow.isScreen(input.windowID): break
        case .key(let input) where input.isDown && isLocked && !RemoteWindow.isScreen(input.windowID): break
        // The menu bar takes keys only for what is open, and the wheel only over itself.
        case .scroll(let input) where RemoteWindow.isMenuBar(input.windowID) && !CGRect(x: 0, y: 0, width: 1, height: 1).contains(input.position): break
        case .key(let input) where input.isDown && RemoteWindow.isMenuBar(input.windowID) && !menuBar.takesKeys: break
        case .closeMenus: if !isLocked { await menuBar.closeMenus(with: control) }
        case .scroll(let input): if let window = windows.target(input.windowID) { await control.handle(input, in: window) }
        case .key(let input):
            guard let window = windows.target(input.windowID) else { return }
            if input.isDown, RemoteWindow.isMenuBar(input.windowID) { menuBar.pressed(input) }
            await control.handle(input, in: window)
        case .releaseAllInput:
            files.mouseReleased()
            control.releaseAll()
        case .focus(let id): if let window = windows.target(id) { await control.focus(window) }
        case .startStream(let id) where RemoteWindow.isMenuBar(id): menuBar.open()
        case .stopStream(let id) where RemoteWindow.isMenuBar(id): menuBar.close()
        case .startStream(let id):
            let isNew = !windows.isStreaming(id)
            await windows.start(id)
            if isNew, windows.isStreaming(id) {
                note(.window, RemoteWindow.isScreen(id) ? "Showed the whole screen" : "Showed a window of \(windows.catalog.listed.first { $0.id == id }?.app ?? "an app")")
            }
        case .stopStream(let id):
            windows.stop(id)
            screens.forget(id)
        case .fitScreen(let id, nil): screens.forget(id)
        // It already has the client's size, and only that one.
        case .fitScreen(let id, _?) where hasRoomyScreen: peer.send(.screenFitted(windowID: id, isFitted: true))
        case .fitScreen(let id, let size?): if screens.ask(id, for: size) { await refresh() }
        case .roomyScreen(let size, let isSharp): await roomyScreen(size, isSharp: isSharp)
        case .resize(let id, let size, let fills):
            guard let window = windows.target(id), window.screen == nil else { return }
            // An alert has the size it has.
            if window.rim == 0 { await resizer.resize(window, to: size, fills: fills) }
            // Always answer: if the app refused the size, the client must snap back.
            Task {
                try? await Task.sleep(for: .milliseconds(100))
                sentWindows = nil
                needsAnswer = true
                await refresh()
            }
        case .resizing(let id, let size):
            if let window = windows.target(id), window.screen == nil, window.rim == 0 { await resizer.follow(window, to: size) }
        case .performMenuItem(let id, let path, let title): await performMenuItem(id, path: path, title: title)
        case .quitApp(let id):
            guard let window = windows.target(id), window.screen == nil, let app = NSRunningApplication(processIdentifier: window.pid) else { return }
            note(.app, "Quit \(app.localizedName ?? "an app")")
            app.terminate()
        case .quitRunningApp(let id): launcher.quit(id)
        case .newWindow(let id): await launcher.openWindow(of: id)
        // Its window may only just be opening.
        case .requestMenu(let id): sendMenu(of: id)
        case .curtain(let isOn): await setCurtain(isOn)
        case .unlock(let user, let password): await unlock(user, with: password)
        case .answerPrompt(let id, let values, let button): await prompts.answer(id, values: values, button: button)
        case .takeFileDrag(let id): files.take(id)
        case .dropDraggedFiles(let id, let windowID, let position) where !RemoteWindow.isMenuBar(windowID): await files.dropDragged(id, on: windows.target(windowID), at: position)
        default: break
        }
    }

    /// Clicks, Return and menu commands may bring up another app. Whatever else the user does with another app ends the wait:
    /// it comes forward because of that.
    private func expectApp(after message: ClientMessage) {
        switch message {
        case .mouse(let input) where input.phase == .up && input.button == 0: expectApp(from: input.windowID)
        case .key(let input) where input.isDown && [36, 76].contains(input.keyCode): expectApp(from: input.windowID)
        case .mouse(let input) where input.phase == .down: handoff = nil
        case .key(let input) where input.isDown: keepExpecting(from: input.windowID)
        case .scroll(let input): keepExpecting(from: input.windowID)
        case .focus(let id), .resize(let id, _, _), .requestMenu(let id): keepExpecting(from: id)
        case .newWindow, .quitApp, .quitRunningApp, .curtain, .unlock: handoff = nil
        default: break
        }
    }

    /// A whole screen shows the other app anyway, and `FloatedMenuBar` sees to what opens from there.
    private func expectApp(from id: CGWindowID) {
        handoff = windows.target(id).flatMap { $0.screen == nil ? AppHandoff(source: $0.pid, front: system.frontmostApp()) : nil }
    }

    private func keepExpecting(from id: CGWindowID) {
        if windows.target(id)?.pid != handoff?.source { handoff = nil }
    }

    private func drop(_ dropped: [URL], on windowID: CGWindowID, at position: CGPoint) async -> Bool {
        RemoteWindow.isMenuBar(windowID) ? false : await files.drop(dropped, on: windows.target(windowID), at: position)
    }

    private func unlockProblem(_ user: String, with password: String) async -> UnlockProblem? {
        let state = system.state()
        guard state.canCapture, state.canControl else { return .notAllowed }
        system.wakeScreen()
        // A screen that is asleep isn't in the catalog. The lock screen asks on the main one.
        for _ in 0..<30 {
            await refresh()
            if let display = windows.catalog.displays.first(where: { $0.id == system.mainDisplay() }) {
                return await control.unlock(user, with: password, on: display, without: windows.hiddenApps)
            }
            try? await Task.sleep(for: .milliseconds(500))
            guard !isEnded else { return nil }
        }
        return .notFound
    }

    private func unlock(_ user: String, with password: String) async {
        if let problem = await unlockProblem(user, with: password) {
            log.notice("Unlocking failed: \(String(describing: problem), privacy: .public)")
            note(.problem, "Couldn't unlock this Mac")
            peer.send(.unlockFailed(problem))
        } else {
            note(.screen, "Unlocked this Mac")
        }
        await refresh()
    }

    // MARK: Size of the screen

    /// A display as big as the client's screen, for all of this login session.
    private func roomyScreen(_ wanted: CGSize?, isSharp: Bool) async {
        // One at a time: a try that is under way ends first, and the others never start.
        roomTries?.cancel()
        await roomTries?.value
        roomTries = nil
        (wantedRoom, isRoomHeld) = (nil, false)
        guard let wanted else {
            removeRoomyScreen(isLeaving: false)
            return await refresh()
        }
        guard let (size, isSharp) = ScreenMode.roomy(wanted, isSharp: isSharp) else { return peer.send(.roomyScreenMade(false)) }
        // Off the physical screen a new display goes to whoever has it (seen on 27.3): never listed here, and one more for them each time.
        guard system.isOnScreen() else {
            note(.screen, "No screen as big as the other Mac's: another user has this Mac's screen")
            return peer.send(.roomyScreenMade(false))
        }
        wantedRoom = (size, isSharp)
        await tryRoomyScreen(size, isSharp: isSharp)
    }

    private func tryRoomyScreen(_ size: CGSize, isSharp: Bool) async {
        if await makeRoomyScreen(size, isSharp: isSharp) { return }
        // For minutes after a display like it went away, the window server has none to give (seen on 27.3, for almost three: "no displayID
        // available"). That is so after an update, when the agent before this one had one. Beside the lane, which input waits in.
        roomTries = Task { [weak self, system] in
            for _ in 0..<system.roomyScreenTries.count {
                try? await Task.sleep(for: system.roomyScreenTries.wait)
                guard let self, !Task.isCancelled, !self.isEnded else { return }
                if await self.makeRoomyScreen(size, isSharp: isSharp) { return }
            }
            guard let self, !Task.isCancelled, !self.isEnded else { return }
            self.note(.screen, "No screen as big as the other Mac's could be made")
            self.peer.send(.roomyScreenMade(false))
        }
    }

    /// Says so only when there is one. Whoever asked for something else meanwhile hears nothing, but finds what was made.
    private func makeRoomyScreen(_ size: CGSize, isSharp: Bool) async -> Bool {
        // Not under the eyes of someone who is using this Mac: its displays would all show another picture.
        if ScreenWish.step(at: .asked, isFitted: hasRoomyScreen, isSomeoneThere: someoneIsHere) == .keep {
            holdRoomyScreen()
            return true
        }
        // A display that shows the same as the new one keeps no size of its own.
        screens.forgetAll()
        // The displays this Mac has may be gone from the list for a moment.
        let settle = screensSettle
        screensSettle = .now + .seconds(8)
        let isMade = await system.makeRoomyScreen(size, isSharp, self)
        // The client may have left meanwhile, and nobody would take it away again.
        guard !isEnded else {
            system.removeRoomyScreen(self, true)
            return true
        }
        guard isMade else {
            screensSettle = settle
            return false
        }
        if !hasRoomyScreen { note(.screen, "Made a screen as big as the other Mac's") }
        (hasRoomyScreen, roomMade) = (true, .now)
        guard !Task.isCancelled else { return true }
        peer.send(.roomyScreenMade(true))
        await refresh()
        return true
    }

    private func removeRoomyScreen(isLeaving: Bool) {
        guard hasRoomyScreen else { return }
        hasRoomyScreen = false
        screensSettle = .now + .seconds(8)
        system.removeRoomyScreen(self, isLeaving)
        if !isLeaving { note(.screen, "Took the big screen away again") }
    }

    /// Until the client's pointer moves over a window again, like a display's size (`ScreenWish`).
    private func holdRoomyScreen() {
        removeRoomyScreen(isLeaving: false)
        guard !isRoomHeld else { return }
        isRoomHeld = true
        note(.screen, "No screen as big as the other Mac's for now: someone is using this Mac")
        peer.send(.roomyScreenHeld)
    }

    /// Someone may have sat down at this Mac.
    private func lookAtRoom() {
        if hasRoomyScreen, ScreenWish.step(at: .look, isFitted: true, isSomeoneThere: someoneIsHere) == .keep { holdRoomyScreen() }
    }

    private func roomPointerMoved() async {
        guard isRoomHeld, let room = wantedRoom, ScreenWish.step(at: .pointerMoved, isFitted: false, isSomeoneThere: someoneIsHere) == .fit else { return }
        isRoomHeld = false
        roomTries?.cancel()
        await roomTries?.value
        roomTries = nil
        await tryRoomyScreen(room.size, isSharp: room.isSharp)
    }

    // MARK: Curtain

    private func setCurtain(_ isOn: Bool) async {
        guard isOn != windows.hidesOwnWindows else { return }
        guard isOn else {
            curtain.hide()
            windows.hidesOwnWindows = false
            return await refresh()
        }
        // Whole screens leave it out before it's there, or the client would see black.
        windows.hidesOwnWindows = true
        await refreshAnew()
        guard !isEnded else { return }
        guard curtain.show() else { return curtainEnded(.notAllowed) }
        note(.screen, "Made the screen black")
        // The windows that open next, such as those from before a reconnect, would show the curtain otherwise.
        for _ in 0..<10 {
            await refreshAnew()
            if isEnded || windows.knowsOwnApp { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
        log.error("The black screen can't be left out of captures")
    }

    private func curtainEnded(_ reason: CurtainEnd) {
        windows.hidesOwnWindows = false
        note(.screen, reason == .escape ? "Someone at this Mac ended the black screen with Esc" : "The screen couldn't be made black")
        peer.send(.curtainEnded(reason))
        Task { await refresh() }
    }

    // MARK: Mouse and menus

    /// The tallest title bar with a toolbar in it.
    private static let titleBarHeight = 60.0

    /// Returns why a press did nothing.
    private func click(_ input: MouseInput) async -> ClickProblem? {
        let state = input.phase == .down ? system.state() : nil
        if let state { isLocked = state.isLocked }
        // A button that was already down still has to come up.
        if isLocked, input.phase != .up, !RemoteWindow.isScreen(input.windowID) { return .locked }
        let isMenuBar = RemoteWindow.isMenuBar(input.windowID)
        guard let input = isMenuBar ? await menuBar.prepare(input) : input, let window = windows.target(input.windowID) else {
            // The menu bar can go while a button is down, such as when an app fills the screen.
            if isMenuBar, input.phase == .up { control.releaseAll() }
            return .windowGone
        }
        if state?.canControl == false { return .notAllowed }
        if input.phase == .up, window.isPopup { menuBar.released(over: window.id) }
        if input.button == 0, input.phase == .down, !isMenuBar { files.mousePressed(in: window.id) }
        let before = window.screen == nil && !window.isPopup ? system.frame(window.id) : nil
        defer {
            if let before, input.button == 0, input.phase == .up, input.clickCount == 2, input.position.y * before.height < Self.titleBarHeight {
                Task { await resizer.followZoom(of: window.id, from: before) }
            }
            if input.button == 0, input.phase == .drag { files.lookForDrag() }
            if input.button == 0, input.phase == .up { files.mouseReleased() }
        }
        if await control.handle(input, in: window) {
            peer.send(.windowDragStarted(windowID: window.id))
        } else if input.phase == .up, input.button == 0 {
            // A quick flick can end before the window server has moved the window.
            Task {
                try? await Task.sleep(for: .milliseconds(40))
                if control.handOverDrag(of: window) { peer.send(.windowDragStarted(windowID: window.id)) }
            }
        }
        return input.phase == .down ? control.pressProblem : nil
    }

    private func sendMenu(of id: CGWindowID) {
        guard let window = windows.target(id), window.screen == nil else { return }
        Task {
            let entries = await MenuBridge.read(pid: window.pid)
            peer.send(.menu(windowID: id, entries: entries))
        }
    }

    private func performMenuItem(_ id: CGWindowID, path: [Int], title: String) async {
        guard let window = windows.target(id), window.screen == nil else { return }
        await control.focus(window)
        expectApp(from: id)
        // In its own task: a menu item that opens a modal dialog can take a while to answer.
        Task {
            if await !MenuBridge.perform(pid: window.pid, path: path, title: title) {
                log.notice("A menu item was gone or refused")
            }
            sendMenu(of: id)
        }
    }

    // MARK: Windows

    /// Only one runs at a time, so an older list can't overwrite a newer one. Asked for meanwhile, the next one goes by itself:
    /// requests can come faster than windows are listed, and whoever waits here, such as the input lane, would never get away.
    private func refresh() async {
        guard !isRefreshing else {
            needsAnotherRefresh = true
            return
        }
        isRefreshing = true
        needsAnotherRefresh = false
        await refreshOnce()
        refreshes += 1
        isRefreshing = false
        if needsAnotherRefresh, !isEnded { Task { await refresh() } }
    }

    /// Waits for one that begins now or later.
    private func refreshAnew() async {
        let needed = refreshes + (isRefreshing ? 2 : 1)
        await refresh()
        while refreshes < needed, !isEnded { try? await Task.sleep(for: .milliseconds(20)) }
    }

    private func refreshOnce() async {
        let state = system.state()
        isLocked = state.isLocked
        // The client turns it off too, once it hears.
        if isLocked { microphone.turnOff() }
        var status = AgentStatus(name: name, canCapture: state.canCapture, canControl: state.canControl, isLocked: isLocked,
                                 lockedSince: state.lockedSince, user: state.user, appVersion: AgentServer.appVersion)
        status.wakeAddresses = system.wakeAddresses()
        status.users = system.registry?.users
        if isLocked { status.logins = system.logins() }
        if status != sentStatus {
            sentStatus = status
            peer.send(.status(status))
        }
        sendClipboard()
        guard state.canCapture, needsAnswer || !windows.isPaused else { return }
        needsAnswer = false

        do {
            let loaded = try await windows.loadCatalog(attached: popups.sheets)
            guard !isEnded else { return }
            if let screensSettle, screensSettle > .now, loaded.displays.count < windows.catalog.displays.count { return }
            windows.catalog = loaded
        } catch {
            return log.error("Listing windows failed: \(error)")
        }

        for id in windows.floating where id != resizer.resizing {
            if let frame = windows.catalog.all[id]?.frame ?? windows.catalog.display(id)?.frame ?? windows.menuBarAreas[id] { await windows.aim(id, at: frame) }
        }
        // The list may have been without the screen when they opened.
        for popup in windows.popups { await windows.aim(popup.id, at: popup.frame) }
        windows.restartBlack()
        let listed = windows.catalog.listed
        guard listed != sentWindows else { return }
        sentWindows = listed
        peer.send(.windows(listed))
        pictures.sendIcons()
        windows.stopClosed()
    }

    private func sendClipboard() {
        guard let change = clipboard.change() else { return }
        switch change {
        case .content(let content):
            files.somethingElseCopied()
            peer.send(.clipboard(content))
        case .files(let copied): files.offer(copied)
        case .notShared:
            files.somethingElseCopied()
            peer.send(.copiedPrivately)
        }
    }

    /// Pop-ups come and go, and the pictures follow the windows.
    private func lookAtScreen() async {
        let onScreen = system.onScreen()
        await menuBar.look(at: onScreen)
        let chosen = menuBar.opened(in: onScreen)
        var (opened, hasNewApp) = await popups.track(onScreen, focused: control.focusedID, menuBar: menuBar.popups(in: onScreen))
        opened += chosen.filter { !opened.contains($0) }
        let frames = Dictionary(onScreen.map { ($0.id, $0.visibleFrame) }, uniquingKeysWith: { first, _ in first })
        let floating = windows.floating
        // Whole screens aren't among the windows.
        let sizeChanged = resizer.resizing == nil && (sentWindows ?? []).contains {
            floating.contains($0.id) && !RemoteWindow.isScreen($0.id) && frames[$0.id].map(\.size) != $0.frame.size && $0.isOnScreen
        }
        // The picture has to follow the window, and a new app must be left out of it.
        for id in floating where id != resizer.resizing { if let frame = frames[id] { await windows.aim(id, at: frame) } }
        if !opened.isEmpty || sizeChanged || hasNewApp { await refresh() }
        for id in opened where windows.catalog.listed.contains(where: { $0.id == id }) { peer.send(.windowOpened(windowID: id)) }
        lookForApp(in: onScreen)
    }

    /// The front window of the app that a click brought up.
    private func lookForApp(in onScreen: [WindowInfo]) {
        guard var expected = handoff else { return }
        let front = system.frontmostApp(), floating = windows.floating
        let listed = Set(windows.catalog.listed.map(\.id))
        let step = expected.next(front: front, isSourceVisible: onScreen.contains { $0.pid == expected.source && floating.contains($0.id) },
                                 window: onScreen.first { $0.pid == front && listed.contains($0.id) }?.id)
        handoff = step == .wait ? expected : nil
        if case .open(let id) = step { peer.send(.appCameForward(windowID: id)) }
    }
}
