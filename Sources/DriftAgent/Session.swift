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
    private let clipboard = Clipboard()
    private var loop: Task<Void, Never>?
    private var thumbnailLoop: Task<Void, Never>?
    private var sentThumbnails: [CGWindowID: Data] = [:]
    private var sentIcons: Set<String> = []
    /// Keeps the remote Mac awake, so it doesn't lock halfway through.
    private let activity = ProcessInfo.processInfo.beginActivity(
        options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Driftpane client connected")

    private var streams: [CGWindowID: WindowStream] = [:]
    private var catalog = WindowCatalog()
    private var popups: [Popup] = []
    /// Layer 0 windows already checked for being a sheet.
    private var sheetChecks: [CGWindowID: Bool] = [:]
    /// Windows the client must not be told have just opened.
    private var oldWindows: Set<CGWindowID> = []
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
                if ContinuousClock.now - lastRefresh >= .milliseconds(500) {
                    lastRefresh = .now
                    await refresh()
                }
                if !streams.isEmpty { await trackPopups() }
                // Menus have to appear quickly, but only matter while something is floating.
                try? await Task.sleep(for: .milliseconds(streams.isEmpty ? 250 : 40))
            }
        }
    }

    func end() {
        loop?.cancel()
        thumbnailLoop?.cancel()
        streams.values.forEach { $0.stop() }
        streams = [:]
        control.releaseAll()
        ProcessInfo.processInfo.endActivity(activity)
    }

    // MARK: Requests from the client

    func handle(_ message: Message) async {
        switch message {
        case .watchThumbnails(let isWatching): watchThumbnails(isWatching)
        case .startStream(let id): await startStream(id, isPopup: false)
        case .stopStream(let id): streams.removeValue(forKey: id)?.stop()
        case .requestKeyframe(let id): streams[id]?.requestKeyframe()
        case .focus(let id): if let window = target(id) { await control.focus(window) }
        case .mouse(let input): await handle(input)
        case .scroll(let input): if let window = target(input.windowID) { control.handle(input, in: window) }
        case .key(let input): if let window = target(input.windowID) { await control.handle(input, in: window) }
        case .releaseAllInput: control.releaseAll()
        case .clipboard(let content): clipboard.write(content)
        case .requestMenu(let id): sendMenu(of: id)
        case .performMenuItem(let id, let path, let title): await performMenuItem(id, path: path, title: title)
        case .resize(let id, let size):
            guard let window = target(id) else { return }
            control.resize(window, to: size)
            // Always answer: if the app refused the size, the client must snap back.
            Task {
                try? await Task.sleep(for: .milliseconds(100))
                sentWindows = nil
                await refresh()
            }
        case .status, .windows, .appIcon, .thumbnail, .streamFailed, .videoFormat, .cornerRadius, .popups, .windowOpened, .windowDragStarted, .menu:
            break
        }
    }

    private func handle(_ input: MouseInput) async {
        guard let window = target(input.windowID) else { return }
        if await control.handle(input, in: window) {
            peer.send(.windowDragStarted(windowID: window.id))
        } else if input.phase == .up, input.button == 0 {
            // A quick flick can end before the window server has moved the window.
            Task {
                try? await Task.sleep(for: .milliseconds(40))
                if control.handOverDrag(of: window) { peer.send(.windowDragStarted(windowID: window.id)) }
            }
        }
    }

    private func sendMenu(of id: CGWindowID) {
        guard let window = target(id) else { return }
        Task {
            let entries = await MenuBridge.read(pid: window.pid)
            peer.send(.menu(windowID: id, entries: entries))
        }
    }

    private func performMenuItem(_ id: CGWindowID, path: [Int], title: String) async {
        guard let window = target(id) else { return }
        await control.focus(window)
        // In its own task: a menu item that opens a modal dialog can take a while to answer.
        Task {
            if await !MenuBridge.perform(pid: window.pid, path: path, title: title) {
                log.notice("A menu item was gone or refused")
            }
            sendMenu(of: id)
        }
    }

    /// Input only ever reaches windows the user has floated, and their pop-ups.
    private func target(_ id: CGWindowID) -> WindowTarget? {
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
        let status = AgentStatus(name: name, canCapture: Permissions.canCapture, canControl: Permissions.canControl)
        if status != sentStatus {
            sentStatus = status
            peer.send(.status(status))
        }
        if let content = clipboard.newContent() { peer.send(.clipboard(content)) }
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
        guard windows != sentWindows else { return }
        let oldSizes = Dictionary((sentWindows ?? []).map { ($0.id, $0.frame.size) }, uniquingKeysWith: { first, _ in first })
        sentWindows = windows
        peer.send(.windows(windows))
        sendIcons()

        for window in windows {
            if oldSizes[window.id] != window.frame.size { await resizeStream(window.id, to: window.frame.size) }
        }
        for id in floating where catalog.all[id] == nil { streams.removeValue(forKey: id)?.stop() }
    }

    // MARK: Icons and thumbnails

    private func sendIcons() {
        for window in catalog.listed where !sentIcons.contains(window.app) {
            guard let pid = catalog.all[window.id]?.owningApplication?.processID, let icon = Thumbnail.icon(pid: pid) else { continue }
            sentIcons.insert(window.app)
            peer.send(.appIcon(app: window.app, png: icon))
        }
    }

    private func watchThumbnails(_ isWatching: Bool) {
        thumbnailLoop?.cancel()
        thumbnailLoop = nil
        guard isWatching else { return }
        thumbnailLoop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.sendThumbnails()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func sendThumbnails() async {
        sentThumbnails = sentThumbnails.filter { catalog.all[$0.key] != nil }
        // A minimized window keeps its last picture.
        for window in catalog.listed where window.isOnScreen {
            // The floating windows' video matters more.
            guard !Task.isCancelled, peer.unsentBytes < 64 * 1024 else { return }
            guard let source = catalog.all[window.id], let picture = await Thumbnail.capture(source),
                  !Task.isCancelled, sentThumbnails[window.id] != picture else { continue }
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
                if sheetChecks[window.id] == nil {
                    sheetChecks[window.id] = Accessibility.isSheet(pid: window.pid, frame: window.frame)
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
                    if previous.frame.size != popup.frame.size { await resizeStream(popup.id, to: popup.frame.size) }
                } else {
                    await startStream(popup.id, isPopup: true)
                }
            }
        }

        let sizeChanged = (sentWindows ?? []).contains { floating.contains($0.id) && frames[$0.id].map(\.size) != $0.frame.size && $0.isOnScreen }
        if !opened.isEmpty || sizeChanged { await refresh() }
        for id in opened where catalog.listed.contains(where: { $0.id == id }) { peer.send(.windowOpened(windowID: id)) }
    }

    // MARK: Streams

    private func resizeStream(_ id: CGWindowID, to size: CGSize) async {
        do { try await streams[id]?.resize(to: size) } catch { log.error("Resizing capture failed: \(error)") }
    }

    private func startStream(_ id: CGWindowID, isPopup: Bool) async {
        guard streams[id] == nil else { return }
        if catalog.all[id] == nil {
            let attached = Set(popups.map(\.id))
            if let loaded = try? await WindowCatalog.load(floating: floating, attached: attached) { catalog = loaded }
        }
        // A pop-up that closed already needs no error message.
        guard loop?.isCancelled == false, streams[id] == nil else { return }
        guard let window = catalog.all[id] else {
            if !isPopup { peer.send(.streamFailed(windowID: id, reason: "That window is gone.")) }
            return
        }
        if !isPopup, let pid = window.owningApplication?.processID,
           !floating.contains(where: { catalog.all[$0]?.owningApplication?.processID == pid }) {
            oldWindows.formUnion(catalog.all.values.filter { $0.owningApplication?.processID == pid }.map(\.windowID))
        }
        let stream = WindowStream(window: window, peer: peer) { [weak self] reason in
            Task { @MainActor in self?.streamStopped(id, reason: reason, isPopup: isPopup) }
        }
        streams[id] = stream
        do {
            try await stream.start(size: window.frame.size)
        } catch {
            if streams[id] === stream { streamStopped(id, reason: error.localizedDescription, isPopup: isPopup) }
            return
        }
        // It may have been closed while capture was starting.
        guard streams[id] === stream else { return stream.stop() }
        Task {
            if let radius = await stream.cornerRadius(size: window.frame.size) {
                peer.send(.cornerRadius(windowID: id, points: radius))
            }
        }
    }

    private func streamStopped(_ id: CGWindowID, reason: String, isPopup: Bool) {
        guard let stream = streams.removeValue(forKey: id) else { return }
        stream.stop()
        // A window that simply closed is reported by the window list.
        if !isPopup, WindowInfo.frame(of: id) != nil { peer.send(.streamFailed(windowID: id, reason: reason)) }
    }
}
