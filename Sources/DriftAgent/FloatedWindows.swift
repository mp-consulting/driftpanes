import CoreGraphics
import DriftCore
import os
import ScreenCaptureKit

/// The windows the client shows, their pop-ups included: what there is to capture, and the video of each.
final class FloatedWindows {
    private let peer: PeerConnection
    private let system: AgentSystem
    private let log = Logger(subsystem: "com.mpconsulting.DriftpaneAgent", category: "session")
    private var streams: [CGWindowID: any WindowStreaming] = [:]
    /// What each stream captures.
    private var aims: [CGWindowID: WindowStream.Aim] = [:]
    /// What each stream was last told to capture. None while it starts: until then it takes nothing else.
    private var given: [CGWindowID: WindowStream.Aim] = [:]
    /// The streams that are being told something, and those that still have the old quality.
    private var changing: Set<CGWindowID> = []
    private var needsQuality: Set<CGWindowID> = []
    private var quality = StreamQuality.standard
    private var isEnded = false
    private var pause: CapturePause
    /// Of the pictures that are black all over, which may be wrong.
    private var black: [CGWindowID: BlackPicture] = [:]
    /// Which capture of a window is the current one. An earlier one may still say that it stopped.
    private var captures: [CGWindowID: Int] = [:]
    private var capturesMade = 0

    var catalog = WindowCatalog()
    /// Open right now. Only `PopupTracker` changes them.
    var popups: [Popup] = []
    /// The pop-ups that are attached to a window. Also from `PopupTracker`.
    var sheets: Set<CGWindowID> = []
    /// Of pop-ups that leave one around themselves, as measured in their picture.
    private(set) var rims: [CGWindowID: CGFloat] = [:]
    /// Apps that attach their menus to a window, such as Slack. Captured by itself such a menu comes with that window, like a sheet does.
    private(set) var attachingApps: Set<pid_t> = []
    /// Menus that are therefore cut out of the display, without their invisible rim, which is this wide. Only `PopupTracker` changes them.
    var cutMenus: [CGWindowID: CGFloat] = [:]
    /// Both ends of the menu bar, while the client shows it and it's there. Only `FloatedMenuBar` changes them.
    var menuBarAreas: [CGWindowID: CGRect] = [:]
    var onMenuBarStopped: () -> Void = {}
    /// While the curtain is there, whole screens are captured without this app.
    var hidesOwnWindows = false
    /// Before the first window of an app starts. What is already open there hasn't just opened.
    var onNewApp: (pid_t) -> Void = { _ in }

    init(peer: PeerConnection, system: AgentSystem) {
        self.peer = peer
        self.system = system
        pause = CapturePause(unit: system.capturePause)
    }

    /// Whether macOS has just refused a capture, so that whatever can wait doesn't ask it again.
    var isPaused: Bool { pause.left() != nil }

    /// Has to hear of every capture that fails.
    func failed(_ error: any Error) {
        guard (error as? SCStreamError)?.code == .userDeclined, system.state().canCapture, pause.refused() else { return }
        log.notice("Capture was refused, though it's allowed. Pausing for \((self.pause.left() ?? .zero).formatted(), privacy: .public)")
    }

    func loadCatalog(attached: Set<CGWindowID>) async throws -> WindowCatalog {
        do {
            return try await system.loadCatalog(floating, attached)
        } catch {
            failed(error)
            throw error
        }
    }

    var isEmpty: Bool { streams.isEmpty }
    /// Without pop-ups.
    var floating: Set<CGWindowID> { Set(streams.keys).subtracting(popups.map(\.id)) }
    func isStreaming(_ id: CGWindowID) -> Bool { streams[id] != nil }
    func pid(of id: CGWindowID) -> pid_t? { catalog.all[id]?.pid }

    /// What the client doesn't show all around: of a menu that is cut out, or of an alert that is a window of its own.
    private func rim(of id: CGWindowID) -> CGFloat {
        cutMenus[id] ?? (popups.contains { $0.id == id } ? 0 : catalog.all[id]?.rim ?? 0)
    }

    /// Input only ever reaches windows the user has floated, and their pop-ups. Floating a whole screen opens up all of it,
    /// showing the menu bar only that.
    func target(_ id: CGWindowID) -> WindowTarget? {
        if RemoteWindow.isMenuBar(id) {
            guard isStreaming(RemoteWindow.menuBarID) else { return nil }
            return menuBarAreas[id].map { WindowTarget(id: id, pid: 0, title: "", isPopup: false, screen: $0) }
        }
        guard isStreaming(id) else { return nil }
        if RemoteWindow.isScreen(id) {
            return catalog.display(id).map { WindowTarget(id: id, pid: 0, title: "", isPopup: false, screen: $0.frame) }
        }
        guard let window = catalog.all[id], let pid = window.pid else { return nil }
        return WindowTarget(id: id, pid: pid, title: window.title, isPopup: popups.contains { $0.id == id }, rim: rim(of: id))
    }

    func end() {
        isEnded = true
        streams.values.forEach { $0.stop() }
        streams = [:]
    }

    // MARK: Streams

    func start(_ id: CGWindowID, isPopup: Bool = false) async {
        guard streams[id] == nil else { return }
        if catalog.all[id] == nil, !RemoteWindow.isScreen(id), !RemoteWindow.isMenuBar(id) {
            if let loaded = try? await loadCatalog(attached: Set(popups.map(\.id))) { catalog = loaded }
        }
        // A pop-up that closed already needs no error message.
        guard !isEnded, streams[id] == nil else { return }
        let window = catalog.all[id]
        guard let frame = catalog.display(id)?.frame ?? menuBarAreas[id] ?? window?.frame else {
            if !isPopup { peer.send(.streamFailed(windowID: id, reason: "That window is gone.")) }
            return
        }
        if !isPopup, let pid = window?.pid, !floating.contains(where: { self.pid(of: $0) == pid }) { onNewApp(pid) }
        let stream = makeStream(id, isPopup: isPopup)
        let aim = currentAim(id, at: system.frame(id).map { WindowRules.trimmed($0, by: rim(of: id)) } ?? frame)
        aims[id] = aim
        // On its own: on a busy Mac this takes seconds, and input to other windows must not wait for it.
        Task {
            guard await launch(stream, id, aim, isPopup: isPopup) else { return }
            // Pop-ups once more when they have finished opening: until then they may be smaller.
            for _ in 0..<(isPopup ? 2 : 1) {
                guard streams[id] === stream, let aim = aims[id] else { return }
                // With something behind it the corners can't be measured.
                if cutMenus[id] != nil { return peer.send(.cornerRadius(windowID: id, points: WindowRules.menuCornerRadius)) }
                let rim = isPopup ? 0 : rim(of: id), margin = isPopup ? aim.margin : rim
                let size = isPopup ? aim.area.size : (catalog.all[id]?.frame ?? frame).insetBy(dx: -rim, dy: -rim).size
                // By itself a sheet would come with its window, whose corners differ.
                let picture = sheets.contains(id) ? aim
                    : WindowStream.Aim(area: CGRect(origin: .zero, size: size), margin: margin)
                let findsRim = isPopup && aim.margin == 0 && !sheets.contains(id)
                let isMenu = popups.contains { $0.id == id && $0.isMenu }
                if let shape = await stream.shape(for: picture, findsRim: findsRim), streams[id] === stream {
                    // The next look at the screen cuts it out.
                    if shape.isAttached, let pid = window?.pid { attachingApps.insert(pid) }
                    // The client knows the corners of macOS's own menus.
                    if (shape.cornerRadius > 0 && (aim.margin == 0 || !isMenu)) || !isPopup { peer.send(.cornerRadius(windowID: id, points: shape.cornerRadius)) }
                    // The next look at the screen passes it on. While it opens, a panel may still be too faint to tell.
                    if findsRim, shape.rim >= 2 { rims[id] = shape.rim }
                }
                if isPopup { try? await Task.sleep(for: .milliseconds(700)) }
            }
        }
    }

    private func makeStream(_ id: CGWindowID, isPopup: Bool) -> any WindowStreaming {
        capturesMade += 1
        let number = capturesMade
        let stream = system.makeStream(id, catalog.all[id]?.source, quality, peer) { [weak self] reason in
            Task { @MainActor in
                // One that was replaced has nothing to say about the capture that followed it.
                if let self, self.captures[id] == number { self.stopped(id, reason: reason, isPopup: isPopup) }
            }
        }
        streams[id] = stream
        captures[id] = number
        given[id] = nil
        needsQuality.remove(id)
        return stream
    }

    /// False if it didn't start, or isn't needed any more.
    private func launch(_ stream: any WindowStreaming, _ id: CGWindowID, _ aim: WindowStream.Aim, isPopup: Bool) async -> Bool {
        let started: WindowStream.Aim
        do {
            started = try await begin(stream, id, aim)
        } catch {
            if streams[id] === stream { stopped(id, reason: error.localizedDescription, isPopup: isPopup) }
            return false
        }
        // It may have been closed while capture was starting.
        guard streams[id] === stream else {
            stream.stop()
            return false
        }
        // Or have got another aim, which a capture that is still starting doesn't take.
        given[id] = started
        await catchUp(id)
        return true
    }

    /// A capture can stay black though its window is there and drawn, and then only a new one helps (`BlackPicture`).
    /// Looking at the window takes a capture, which on a busy Mac takes seconds: nothing else waits for it.
    func restartBlack() {
        guard !isPaused, !system.state().isLocked else { return }
        for id in floating {
            // Behind the lock screen, in the Dock or on a display that is gone, black is what there is to see.
            guard let stream = streams[id], let window = catalog.all[id], window.isOnScreen, catalog.displays.contains(where: { $0.frame.contains(window.frame) }),
                  black[id, default: BlackPicture(wait: system.blackPictureWait)].looks(isBlack: stream.isBlack) else { continue }
            Task {
                guard await stream.isDrawnAlone() == true, streams[id] === stream, let aim = aims[id], !isEnded, !system.state().isLocked else { return }
                black[id]?.restarted()
                log.notice("A window's picture was black, though the window isn't. Capturing it anew")
                stream.stop()
                _ = await launch(makeStream(id, isPopup: false), id, aim, isPopup: false)
            }
        }
    }

    /// A Mac under heavy load may refuse captures for a minute, though they are allowed. The client goes on waiting for a picture then.
    /// Returns what it started with.
    private func begin(_ stream: any WindowStreaming, _ id: CGWindowID, _ aim: WindowStream.Aim) async throws -> WindowStream.Aim {
        let start = ContinuousClock.now
        while true {
            while let left = pause.left(), system.state().canCapture {
                try await Task.sleep(for: left)
                guard streams[id] === stream else { return aim }
            }
            do {
                let latest = aims[id] ?? aim
                try await stream.start(latest)
                return latest
            } catch let error as SCStreamError where error.code == .userDeclined && system.state().canCapture && start.duration(to: .now) < .seconds(90) {
                failed(error)
            }
        }
    }

    func stop(_ id: CGWindowID) {
        rims[id] = nil
        cutMenus[id] = nil
        black[id] = nil
        captures[id] = nil
        given[id] = nil
        needsQuality.remove(id)
        streams.removeValue(forKey: id)?.stop()
    }

    /// Those that are gone from this Mac.
    func stopClosed() {
        for id in floating where catalog.all[id] == nil && catalog.display(id) == nil && !RemoteWindow.isMenuBar(id) { stop(id) }
    }

    private func stopped(_ id: CGWindowID, reason: String, isPopup: Bool) {
        guard streams[id] != nil else { return }
        stop(id)
        if RemoteWindow.isMenuBar(id) { return onMenuBarStopped() }
        // A window that simply closed is reported by the window list.
        if !isPopup, system.frame(id) != nil || catalog.display(id) != nil { peer.send(.streamFailed(windowID: id, reason: reason)) }
    }

    func requestKeyframe(_ id: CGWindowID) { streams[id]?.requestKeyframe() }
    func requestKeyframes() { streams.values.forEach { $0.requestKeyframe() } }

    func use(_ quality: StreamQuality) {
        guard quality != self.quality else { return }
        self.quality = quality
        needsQuality = Set(streams.keys)
        for id in streams.keys { Task { await catchUp(id) } }
    }

    // MARK: What to capture

    /// Left out of whole screens.
    var hiddenApps: [SCRunningApplication] {
        hidesOwnWindows ? catalog.apps.filter { $0.processID == ProcessInfo.processInfo.processIdentifier } : []
    }

    private func currentAim(_ id: CGWindowID, at frame: CGRect, withRoom: Bool = false) -> WindowStream.Aim {
        if let display = catalog.display(id) { return WindowStream.Aim(area: display.frame, display: display.source, hiddenApps: hiddenApps) }
        if RemoteWindow.isMenuBar(id) { return WindowStream.Aim(area: frame, display: catalog.displays.first?.source, hiddenApps: hiddenApps) }
        // Alone, an alert is glass on black.
        if rim(of: id) > 0, let display = catalog.displays.first(where: { $0.frame.contains(frame) }) {
            // The curtain is above everything, menus included.
            let own = catalog.apps.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            return WindowStream.Aim(area: frame, display: display.source, hiddenApps: own, hasBackground: true)
        }
        // Captured by itself, a sheet comes with the whole window it is attached to, squeezed into its size.
        // One that was seen just now is on screen, also if the list is from before: apps have their open panel ready before they show it.
        let isSheet = sheets.contains(id), isLoose = popups.contains { $0.id == id } && !isSheet
        if !isLoose, isSheet || catalog.all[id]?.isOnScreen == true, let display = catalog.displays.first(where: { $0.frame.contains(frame) }) {
            let room = CGRect(x: frame.minX, y: frame.minY, width: display.frame.maxX - frame.minX, height: display.frame.maxY - frame.minY)
            return WindowStream.Aim(area: withRoom ? room : frame, display: display.source, hiddenApps: catalog.apps, hasRoom: withRoom)
        }
        let screen = CGDisplayBounds(CGMainDisplayID())
        let room = CGSize(width: max(frame.width, screen.width), height: max(frame.height, screen.height))
        // Captured by itself, a window's position doesn't matter.
        return WindowStream.Aim(area: CGRect(origin: .zero, size: withRoom ? room : frame.size), hasRoom: withRoom,
                                margin: popups.first { $0.id == id }?.margin ?? 0)
    }

    /// Whether captures can leave this app out: only once macOS lists it, which takes a window of its own.
    var knowsOwnApp: Bool { catalog.apps.contains { $0.processID == ProcessInfo.processInfo.processIdentifier } }

    /// `withRoom` captures the whole area the window may grow into, so video goes on undisturbed during a resize.
    func aim(_ id: CGWindowID, at frame: CGRect, withRoom: Bool = false) async {
        guard streams[id] != nil, aims[id] != nil else { return }
        aims[id] = currentAim(id, at: frame, withRoom: withRoom)
        await catchUp(id)
    }

    /// Tells a stream its latest aim and quality, one thing at a time. Each takes a moment, and of two under way at once the older one
    /// may end last: the picture of a sheet that changed size while its capture started then stayed where the sheet had been.
    private func catchUp(_ id: CGWindowID) async {
        // Whoever is at it takes the latest when done.
        guard changing.insert(id).inserted else { return }
        defer { changing.remove(id) }
        while let stream = streams[id], let has = given[id], let wanted = aims[id] {
            let changesQuality = needsQuality.remove(id) != nil
            guard changesQuality || !wanted.isSame(as: has) else { return }
            do {
                if changesQuality {
                    try await stream.use(quality, for: has)
                } else {
                    var sameArea = has
                    sameArea.area = wanted.area
                    try await stream.update(wanted, changesFilter: !wanted.isSame(as: sameArea))
                    if streams[id] === stream { given[id] = wanted }
                }
            } catch {
                failed(error)
                log.error("Changing a capture failed: \(error)")
                // Another aim may be waiting, or the stream was replaced meanwhile.
                if changesQuality || streams[id] !== stream { continue }
                // While macOS refuses, the next look at the screen tries again.
                if !isPaused { given[id] = wanted }
                return
            }
        }
    }
}
