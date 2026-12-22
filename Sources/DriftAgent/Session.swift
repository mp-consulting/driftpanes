import AppKit
import DriftCore
import os
import ScreenCaptureKit

/// Everything that lives as long as one client's connection.
final class Session {
    let peer: PeerConnection
    private let name: String
    private let log = Logger(subsystem: "com.mpconsulting.DriftpaneAgent", category: "session")
    private let control = RemoteControl()
    private(set) lazy var files = AgentFiles(peer: peer, control: control)
    private let clipboard = Clipboard()
    private var loop: Task<Void, Never>?
    private var thumbnailLoop: Task<Void, Never>?
    private var sentThumbnails: [CGWindowID: Data] = [:]
    private var sentIcons: Set<String> = []
    /// Keeps the remote Mac awake, so it doesn't lock halfway through.
    private let activity = ProcessInfo.processInfo.beginActivity(
        options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Driftpanes client connected")

    private var streams: [CGWindowID: WindowStream] = [:]
    private var catalog = WindowCatalog()
    private var popups: [Popup] = []
    /// Layer 0 windows already checked for being a sheet.
    private var sheetChecks: [CGWindowID: Bool] = [:]
    /// Windows the client must not be told have just opened.
    private var oldWindows: Set<CGWindowID> = []
    /// What each stream captures.
    private var aims: [CGWindowID: WindowStream.Aim] = [:]
    /// Apps that turned up on screen after the last listing. Asked about once each.
    private var seenApps: Set<pid_t> = []
    /// Being resized for the client. Its size is reported once it's final.
    private var resizing: CGWindowID?
    /// Zoomed by a double-click, until the client has said how big it should be.
    private var zooming: CGWindowID?
    private var library = AppLibrary()
    private var quality = StreamQuality.standard
    private var mediaWay = 0
    private var hearsApps = false
    private lazy var curtain = Curtain { [weak self] in self?.curtainEnded(.escape) }
    /// While the curtain is there, whole screens are captured without this app.
    private var hidesOwnWindows = false
    /// As of the last look, at most half a second ago.
    private var isLocked = false
    /// An `AppSound`, which older systems don't have.
    private var sound: AnyObject?
    private var nextSoundCheck = ContinuousClock.now
    private var iconLoop: Task<Void, Never>?
    private var isRefreshing = false
    private var needsAnotherRefresh = false
    private var sentWindows: [RemoteWindow]?
    private var sentStatus: AgentStatus?

    private var floating: Set<CGWindowID> { Set(streams.keys).subtracting(popups.map(\.id)) }

    init(peer: PeerConnection, name: String) {
        self.peer = peer
        self.name = name
        loop = Task { [weak self] in
            var lastRefresh = ContinuousClock.now - .seconds(1)
            while !Task.isCancelled {
                guard let self else { return }
                if resizing == nil, ContinuousClock.now - lastRefresh >= .milliseconds(500) {
                    lastRefresh = .now
                    await refresh()
                }
                files.lookForDrag()
                if !streams.isEmpty { await trackPopups() }
                followSound()
                followMediaWay()
                // Menus have to appear quickly, but only matter while something is floating.
                try? await Task.sleep(for: .milliseconds(streams.isEmpty ? 250 : 40))
            }
        }
    }

    func end() {
        loop?.cancel()
        thumbnailLoop?.cancel()
        iconLoop?.cancel()
        streams.values.forEach { $0.stop() }
        streams = [:]
        if #available(macOS 14.2, *) { (sound as? AppSound)?.stop() }
        sound = nil
        control.releaseAll()
        curtain.hide()
        files.end()
        ProcessInfo.processInfo.endActivity(activity)
    }

    /// The last pictures may have been lost with the old way, and a window that doesn't change sends no others.
    private func followMediaWay() {
        guard peer.mediaWay != mediaWay else { return }
        mediaWay = peer.mediaWay
        log.notice("Video and sound go \(self.peer.isDirect ? "directly" : "through the main connection", privacy: .public)")
        streams.values.forEach { $0.requestKeyframe() }
    }

    // MARK: Requests from the client

    func handle(_ message: Message) async {
        switch message {
        case .watchThumbnails(let width, let app): watchThumbnails(width: width.map(ThumbnailSize.limited), app: app)
        case .quality(let quality):
            guard quality != self.quality else { return }
            self.quality = quality
            for (id, stream) in streams {
                Task {
                    guard let aim = aims[id] else { return }
                    do { try await stream.use(quality, for: aim) } catch { log.error("Changing the quality failed: \(error)") }
                }
            }
        case .unlock(let user, let password):
            await refresh()
            // The lock screen asks on the main display.
            guard let display = catalog.displays.first(where: { $0.displayID == CGMainDisplayID() }) else { return peer.send(.unlockFailed(.notFound)) }
            if let problem = await control.unlock(user, with: password, on: display, without: hiddenFromScreens) { peer.send(.unlockFailed(problem)) }
            await refresh()
        case .curtain(let isOn): await setCurtain(isOn)
        case .startStream(let id): await startStream(id, isPopup: false)
        case .stopStream(let id): streams.removeValue(forKey: id)?.stop()
        case .requestKeyframe(let id): streams[id]?.requestKeyframe()
        case .focus(let id): if let window = target(id) { await control.focus(window) }
        case .mouse(let input):
            let problem = await handle(input)
            if input.phase == .down { peer.send(.clicked(windowID: input.windowID, problem: problem)) }
        // Nothing meant for a window may end up in the lock screen's password field.
        case .scroll(let input) where isLocked && !RemoteWindow.isScreen(input.windowID): break
        case .key(let input) where input.isDown && isLocked && !RemoteWindow.isScreen(input.windowID): break
        case .scroll(let input): if let window = target(input.windowID) { control.handle(input, in: window) }
        case .key(let input): if let window = target(input.windowID) { await control.handle(input, in: window) }
        case .releaseAllInput:
            files.mouseReleased()
            control.releaseAll()
        case .clipboard(let content):
            clipboard.write(content)
            files.offer(nil)
        case .copyFiles(let id):
            files.copy(id) { clipboard.write($0) }
            files.offer(nil)
        case .requestCopiedFiles(let id, let transferID): files.sendCopied(id, transferID: transferID)
        case .requestMenu(let id): sendMenu(of: id)
        case .performMenuItem(let id, let path, let title): await performMenuItem(id, path: path, title: title)
        case .resize(let id, let size):
            guard let window = target(id), window.screen == nil else { return }
            resizing = id
            if zooming == id {
                await settle(id)
                zooming = nil
            }
            await control.resize(window, to: size)
            resizing = nil
            // Always answer: if the app refused the size, the client must snap back.
            Task {
                try? await Task.sleep(for: .milliseconds(100))
                sentWindows = nil
                await refresh()
            }
        case .resizing(let id, let size):
            guard let window = target(id), window.screen == nil, let frame = window.frame else { return }
            if resizing != id {
                resizing = id
                // Room for any size, so capture and video go on undisturbed until the end.
                Task { await aimStream(id, at: frame, withRoom: true) }
            }
            await control.followResize(window, to: size)
        case .streamSound(let isOn):
            hearsApps = isOn
            nextSoundCheck = .now
        case .requestApps: sendApps()
        case .openApp(let id): openApp(id)
        case .quitApp(let id): if let window = target(id), window.screen == nil { NSRunningApplication(processIdentifier: window.pid)?.terminate() }
        case .transferStarted(let id, let entries): files.started(id, entries: entries)
        case .transferFinished(let id, let problem): files.finished(id, problem: problem)
        case .dropFiles(let id, let windowID, let position): await files.drop(id, on: target(windowID), at: position)
        case .dropDraggedFiles(let id, let windowID, let position): await files.dropDragged(id, on: target(windowID), at: position)
        case .takeFileDrag(let id): files.take(id)
        case .requestFile(let dragID, let index, let transferID): files.send(dragID: dragID, index: index, transferID: transferID)
        case .received, .ping, .pong, .direct, .apps, .launcherIcon, .appFailed, .fileDragStarted, .filesCopied, .copiedPrivately, .filesDropped, .status, .windows, .appIcon, .thumbnail, .streamFailed, .videoFormat, .cornerRadius, .popups, .windowOpened, .windowDragStarted, .windowZoomed, .menu, .clicked, .unlockFailed, .curtainEnded:
            break
        }
    }

    private func setCurtain(_ isOn: Bool) async {
        guard isOn != hidesOwnWindows else { return }
        guard isOn else {
            curtain.hide()
            hidesOwnWindows = false
            return await refresh()
        }
        // Whole screens leave it out before it's there, or the client would see black.
        hidesOwnWindows = true
        while isRefreshing, loop?.isCancelled == false { try? await Task.sleep(for: .milliseconds(20)) }
        await refresh()
        guard loop?.isCancelled == false else { return }
        if !curtain.show() { curtainEnded(.notAllowed) }
    }

    private func curtainEnded(_ reason: CurtainEnd) {
        hidesOwnWindows = false
        peer.send(.curtainEnded(reason))
        Task { await refresh() }
    }

    /// Returns why a press did nothing.
    private func handle(_ input: MouseInput) async -> ClickProblem? {
        if input.phase == .down { isLocked = Permissions.isLocked }
        // A button that was already down still has to come up.
        if isLocked, input.phase != .up, !RemoteWindow.isScreen(input.windowID) { return .locked }
        guard let window = target(input.windowID) else { return .windowGone }
        if input.phase == .down, !Permissions.canControl { return .notAllowed }
        if input.button == 0, input.phase == .down { files.mousePressed(in: window.id) }
        let before = window.screen == nil && !window.isPopup ? window.frame : nil
        defer {
            if let before, input.button == 0, input.phase == .up, input.clickCount == 2, input.position.y * before.height < Self.titleBarHeight {
                Task { await followZoom(of: window.id, from: before) }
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

    /// The tallest title bar with a toolbar in it.
    private static let titleBarHeight = 60.0

    /// Only the app knows whether a double-click hit its title bar or a button in it. If it did, the window changes size.
    private func followZoom(of id: CGWindowID, from before: CGRect) async {
        guard zooming == nil, resizing == nil else { return }
        for _ in 0..<20 {
            guard let frame = WindowInfo.frame(of: id), streams[id] != nil else { return }
            if abs(frame.width - before.width) > 2 || abs(frame.height - before.height) > 2 {
                guard resizing == nil else { return }
                zooming = id
                // Keeps the size in between to itself: the client is about to ask for another.
                resizing = id
                peer.send(.windowZoomed(windowID: id))
                await aimStream(id, at: frame, withRoom: true)
                try? await Task.sleep(for: .seconds(3))
                if zooming == id { (zooming, resizing) = (nil, nil) }
                return
            }
            try? await Task.sleep(for: .milliseconds(40))
        }
    }

    /// Waits for the app's own animation, which would fight a resize.
    private func settle(_ id: CGWindowID) async {
        var last = WindowInfo.frame(of: id), calm = 0
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(60))
            let now = WindowInfo.frame(of: id)
            calm = now == last ? calm + 1 : 0
            if calm == 3 { return }
            last = now
        }
    }

    private func sendMenu(of id: CGWindowID) {
        guard let window = target(id), window.screen == nil else { return }
        Task {
            let entries = await MenuBridge.read(pid: window.pid)
            peer.send(.menu(windowID: id, entries: entries))
        }
    }

    private func performMenuItem(_ id: CGWindowID, path: [Int], title: String) async {
        guard let window = target(id), window.screen == nil else { return }
        await control.focus(window)
        // In its own task: a menu item that opens a modal dialog can take a while to answer.
        Task {
            if await !MenuBridge.perform(pid: window.pid, path: path, title: title) {
                log.notice("A menu item was gone or refused")
            }
            sendMenu(of: id)
        }
    }

    /// Input only ever reaches windows the user has floated, and their pop-ups. Floating a whole screen opens up all of it.
    private func target(_ id: CGWindowID) -> WindowTarget? {
        if RemoteWindow.isScreen(id) {
            guard streams[id] != nil, let display = catalog.display(id) else { return nil }
            return WindowTarget(id: id, pid: 0, title: "", isPopup: false, screen: display.frame)
        }
        guard streams[id] != nil, let window = catalog.all[id], let app = window.owningApplication else { return nil }
        return WindowTarget(id: id, pid: app.processID, title: window.title ?? "", isPopup: popups.contains { $0.id == id })
    }

    // MARK: Windows

    /// Only one runs at a time, so an older list can't overwrite a newer one.
    private func refresh() async {
        guard !isRefreshing else {
            needsAnotherRefresh = true
            return
        }
        isRefreshing = true
        repeat {
            needsAnotherRefresh = false
            await refreshOnce()
        } while needsAnotherRefresh && loop?.isCancelled == false
        isRefreshing = false
    }

    private func refreshOnce() async {
        isLocked = Permissions.isLocked
        let status = AgentStatus(name: name, canCapture: Permissions.canCapture, canControl: Permissions.canControl, isLocked: isLocked,
                                 lockedSince: Permissions.lockedSince, user: Users.current)
        if status != sentStatus {
            sentStatus = status
            peer.send(.status(status))
        }
        switch clipboard.change() {
        case .content(let content):
            files.offer(nil)
            peer.send(.clipboard(content))
        case .files(let copied): files.offer(copied)
        case .notShared:
            files.offer(nil)
            peer.send(.copiedPrivately)
        case nil: break
        }
        guard status.canCapture else { return }

        do {
            let attached = Set(sheetChecks.filter(\.value).keys)
            let loaded = try await WindowCatalog.load(floating: floating, attached: attached)
            guard loop?.isCancelled == false else { return }
            catalog = loaded
        } catch {
            return log.error("Listing windows failed: \(error)")
        }

        let windows = catalog.listed
        for id in floating where id != resizing {
            if let frame = catalog.all[id]?.frame ?? catalog.display(id)?.frame { await aimStream(id, at: frame) }
        }
        guard windows != sentWindows else { return }
        sentWindows = windows
        peer.send(.windows(windows))
        sendIcons()

        for id in floating where catalog.all[id] == nil && catalog.display(id) == nil { streams.removeValue(forKey: id)?.stop() }
    }

    // MARK: Sound

    /// Hears the apps with a floating window, and only those. Looks regularly, because their helpers come and go.
    private func followSound() {
        guard #available(macOS 14.2, *), ContinuousClock.now >= nextSoundCheck else { return }
        nextSoundCheck = .now + .milliseconds(500)
        var sound = self.sound as? AppSound
        if let counts = sound?.finishedCounts() {
            log.notice("Sound ended: \(counts.sent) sent, \(counts.silent) silent, \(counts.late) dropped")
        }
        // A whole screen comes with the sound of everything on it.
        let shown = floating.contains(where: RemoteWindow.isScreen)
            ? catalog.apps.map(\.processID).filter { $0 != ProcessInfo.processInfo.processIdentifier }
            : floating.compactMap { catalog.all[$0]?.owningApplication?.processID }
        let apps = hearsApps ? Set(shown) : []
        let processes = apps.isEmpty ? [] : AudioObject.processes(of: apps)
        if processes.isEmpty || sound?.isOutdated == true {
            sound?.stop()
            sound = nil
            self.sound = nil
        }
        guard !processes.isEmpty, processes != sound?.processes else { return }
        do {
            if let sound { try sound.update(processes) } else { self.sound = try AppSound(processes, peer: peer) }
        } catch {
            // The windows work without it, so try again later rather than bother anyone.
            log.error("Capturing sound failed: \(String(describing: error), privacy: .public)")
            sound?.stop()
            self.sound = nil
            nextSoundCheck = .now + .seconds(5)
        }
    }

    // MARK: Launcher

    private func sendApps() {
        iconLoop?.cancel()
        iconLoop = Task {
            library = await AppLibrary.load()
            peer.send(.apps(library.apps))
            for app in library.apps {
                guard let url = library.locations[app.id] else { continue }
                // Windows come first.
                while peer.unsentBytes > Backlog.background, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
                guard !Task.isCancelled else { return }
                if let png = Thumbnail.icon(NSWorkspace.shared.icon(forFile: url.path), pixels: 64) { peer.send(.launcherIcon(appID: app.id, png: png)) }
                await Task.yield()
            }
        }
    }

    private func openApp(_ id: String) {
        guard let url = library.locations[id], let name = library.apps.first(where: { $0.id == id })?.name else { return }
        Task {
            do {
                let app = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                // Big apps take their time.
                for _ in 0..<100 {
                    try await Task.sleep(for: .milliseconds(300))
                    guard loop?.isCancelled == false else { return }
                    let window = catalog.listed.first {
                        $0.isOnScreen && catalog.all[$0.id]?.owningApplication?.processID == app.processIdentifier
                    }
                    if let window { return peer.send(.windowOpened(windowID: window.id)) }
                    if app.isTerminated { break }
                }
                peer.send(.appFailed(name: name, reason: app.isTerminated ? "It quit again right away." : "It's running, but has no window."))
            } catch {
                peer.send(.appFailed(name: name, reason: error.localizedDescription))
            }
        }
    }

    // MARK: Icons and thumbnails

    private func sendIcons() {
        for window in catalog.listed where !sentIcons.contains(window.app) {
            guard let pid = catalog.all[window.id]?.owningApplication?.processID, let icon = Thumbnail.icon(pid: pid) else { continue }
            sentIcons.insert(window.app)
            peer.send(.appIcon(app: window.app, png: icon))
        }
    }

    private func watchThumbnails(width: Int?, app: String?) {
        thumbnailLoop?.cancel()
        thumbnailLoop = nil
        guard let width else { return }
        thumbnailLoop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.sendThumbnails(width: width, app: app)
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func sendThumbnails(width: Int, app: String?) async {
        sentThumbnails = sentThumbnails.filter { catalog.all[$0.key] != nil || catalog.display($0.key) != nil }
        // The ones without a picture come first, or a slow network would leave the last ones empty.
        // A minimized window keeps its last picture.
        let listed = catalog.listed.filter { $0.isOnScreen && (app == nil || $0.app == app) }
        for window in listed.filter({ sentThumbnails[$0.id] == nil }) + listed.filter({ sentThumbnails[$0.id] != nil }) {
            // The floating windows' video matters more.
            guard !Task.isCancelled, peer.unsentBytes < Backlog.background else { return }
            let taken = if let display = catalog.display(window.id) { await Thumbnail.capture(display, without: hiddenFromScreens, width: width) }
                else if let source = catalog.all[window.id] { await Thumbnail.capture(source, width: width) }
                else { Data?.none }
            guard let picture = taken, !Task.isCancelled, sentThumbnails[window.id] != picture else { continue }
            sentThumbnails[window.id] = picture
            peer.send(.thumbnail(windowID: window.id, jpeg: picture))
        }
    }

    // MARK: Pop-ups

    private func trackPopups() async {
        let onScreen = WindowInfo.onScreen()
        let frames = Dictionary(onScreen.map { ($0.id, $0.frame) }, uniquingKeysWith: { first, _ in first })
        let floating = floating
        let owners = Dictionary(grouping: floating.filter { frames[$0] != nil }) { catalog.all[$0]?.owningApplication?.processID ?? 0 }

        var found: [Popup] = []
        var opened: [CGWindowID] = []
        for window in onScreen where window.alpha > 0 && !floating.contains(window.id) && window.frame.width >= 4 && window.frame.height >= 4 {
            guard let parents = owners[window.pid] else { continue }
            if window.layer == 0 {
                if parents.contains(where: { frames[$0].map { WindowRules.isOverlay(window.frame, on: $0) } ?? false }) { continue }
                if sheetChecks[window.id] == nil {
                    sheetChecks[window.id] = Accessibility.showsWindows(pid: window.pid)
                        ? Accessibility.isSheet(pid: window.pid, frame: window.frame)
                        // Sheets have no title. The best there is when Accessibility shows no windows.
                        : window.title.isEmpty
                    if sheetChecks[window.id] == false, oldWindows.insert(window.id).inserted { opened.append(window.id) }
                }
                guard sheetChecks[window.id] == true else { continue }
            } else if !WindowRules.isPopupLayer(window.layer) {
                continue
            }
            let parent = control.focusedID.flatMap { parents.contains($0) ? $0 : nil } ?? parents[0]
            // A pop-up keeps the parent it opened from, even if focus moves on.
            let known = popups.first { $0.id == window.id && parents.contains($0.parentID) }
            let parentID = known?.parentID ?? parent
            guard let parentFrame = frames[parentID] else { continue }
            found.append(Popup(id: window.id, parentID: parentID, frame: window.frame,
                               offset: CGPoint(x: window.frame.minX - parentFrame.minX, y: window.frame.minY - parentFrame.minY),
                               isMenu: window.layer == Int(CGWindowLevelForKey(.popUpMenuWindow))))
        }
        found.sort { $0.id < $1.id }
        sheetChecks = sheetChecks.filter { frames[$0.key] != nil }

        if found != popups {
            let old = Dictionary(popups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            popups = found
            peer.send(.popups(found))
            for id in old.keys where !found.contains(where: { $0.id == id }) { streams.removeValue(forKey: id)?.stop() }
            for popup in found {
                if let previous = old[popup.id] {
                    if previous.frame.size != popup.frame.size { await aimStream(popup.id, at: popup.frame) }
                } else {
                    await startStream(popup.id, isPopup: true)
                }
            }
        }

        let sizeChanged = resizing == nil && (sentWindows ?? []).contains { floating.contains($0.id) && frames[$0.id].map(\.size) != $0.frame.size && $0.isOnScreen }
        // The picture has to follow the window, and a new app must be left out of it.
        for id in floating where id != resizing { if let frame = frames[id] { await aimStream(id, at: frame) } }
        let hasNewApp = onScreen.contains { seenApps.insert($0.pid).inserted }
        if !opened.isEmpty || sizeChanged || hasNewApp { await refresh() }
        for id in opened where catalog.listed.contains(where: { $0.id == id }) { peer.send(.windowOpened(windowID: id)) }
    }

    // MARK: Streams

    private var hiddenFromScreens: [SCRunningApplication] {
        hidesOwnWindows ? catalog.apps.filter { $0.processID == ProcessInfo.processInfo.processIdentifier } : []
    }

    private func aim(_ id: CGWindowID, at frame: CGRect, withRoom: Bool = false) -> WindowStream.Aim {
        if let display = catalog.display(id) { return WindowStream.Aim(area: display.frame, display: display, hiddenApps: hiddenFromScreens) }
        let isPopup = popups.contains { $0.id == id }
        if !isPopup, catalog.all[id]?.isOnScreen == true, let display = catalog.displays.first(where: { $0.frame.contains(frame) }) {
            let room = CGRect(x: frame.minX, y: frame.minY, width: display.frame.maxX - frame.minX, height: display.frame.maxY - frame.minY)
            return WindowStream.Aim(area: withRoom ? room : frame, display: display, hiddenApps: catalog.apps, hasRoom: withRoom)
        }
        let screen = CGDisplayBounds(CGMainDisplayID())
        let room = CGSize(width: max(frame.width, screen.width), height: max(frame.height, screen.height))
        // Captured by itself, a window's position doesn't matter.
        return WindowStream.Aim(area: CGRect(origin: .zero, size: withRoom ? room : frame.size), hasRoom: withRoom)
    }

    private func aimStream(_ id: CGWindowID, at frame: CGRect, withRoom: Bool = false) async {
        guard let stream = streams[id], let old = aims[id] else { return }
        let new = aim(id, at: frame, withRoom: withRoom)
        guard !new.isSame(as: old) else { return }
        aims[id] = new
        var sameArea = old
        sameArea.area = new.area
        do { try await stream.update(new, changesFilter: !new.isSame(as: sameArea)) } catch { log.error("Resizing capture failed: \(error)") }
    }

    private func startStream(_ id: CGWindowID, isPopup: Bool) async {
        guard streams[id] == nil else { return }
        let isScreen = RemoteWindow.isScreen(id)
        if catalog.all[id] == nil, !isScreen {
            let attached = Set(popups.map(\.id))
            if let loaded = try? await WindowCatalog.load(floating: floating, attached: attached) { catalog = loaded }
        }
        // A pop-up that closed already needs no error message.
        guard loop?.isCancelled == false, streams[id] == nil else { return }
        let window = catalog.all[id]
        guard let frame = catalog.display(id)?.frame ?? window?.frame else {
            if !isPopup { peer.send(.streamFailed(windowID: id, reason: "That window is gone.")) }
            return
        }
        if !isPopup, let pid = window?.owningApplication?.processID,
           !floating.contains(where: { catalog.all[$0]?.owningApplication?.processID == pid }) {
            oldWindows.formUnion(catalog.all.values.filter { $0.owningApplication?.processID == pid }.map(\.windowID))
        }
        let stream = WindowStream(id: id, window: window, quality: quality, peer: peer) { [weak self] reason in
            Task { @MainActor in self?.streamStopped(id, reason: reason, isPopup: isPopup) }
        }
        streams[id] = stream
        let aim = aim(id, at: WindowInfo.frame(of: id) ?? frame)
        aims[id] = aim
        // On its own: on a busy Mac this takes seconds, and input to other windows must not wait for it.
        Task {
            do {
                try await stream.start(aim)
            } catch {
                if streams[id] === stream { streamStopped(id, reason: error.localizedDescription, isPopup: isPopup) }
                return
            }
            // It may have been closed while capture was starting.
            guard streams[id] === stream else { return stream.stop() }
            if let radius = await stream.cornerRadius(size: frame.size) {
                peer.send(.cornerRadius(windowID: id, points: radius))
            }
        }
    }

    private func streamStopped(_ id: CGWindowID, reason: String, isPopup: Bool) {
        guard let stream = streams.removeValue(forKey: id) else { return }
        stream.stop()
        // A window that simply closed is reported by the window list.
        if !isPopup, WindowInfo.frame(of: id) != nil || catalog.display(id) != nil { peer.send(.streamFailed(windowID: id, reason: reason)) }
    }
}
