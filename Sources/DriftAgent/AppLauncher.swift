import AppKit
import DriftCore

/// Lists this Mac's apps for the client, and opens them.
final class AppLauncher {
    private let peer: PeerConnection
    private let system: AgentSystem
    private let windows: FloatedWindows
    private let note: (ActivityEvent.Kind, String) -> Void
    private var library = AppLibrary()
    private var iconLoop: Task<Void, Never>?
    private var isEnded = false

    init(peer: PeerConnection, system: AgentSystem, windows: FloatedWindows, note: @escaping (ActivityEvent.Kind, String) -> Void) {
        self.note = note
        self.peer = peer
        self.system = system
        self.windows = windows
    }

    func end() {
        isEnded = true
        iconLoop?.cancel()
    }

    func sendApps() {
        iconLoop?.cancel()
        iconLoop = Task {
            library = await system.loadLibrary()
            peer.send(.apps(library.apps))
            // Those in the Dock are shown bigger, and first.
            let dock = DockApps.tiles(library.apps)
            for app in dock + library.apps.filter({ $0.isInDock != true }) {
                guard let url = library.locations[app.id] else { continue }
                // Windows come first.
                while peer.unsentBytes > Backlog.background, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
                guard !Task.isCancelled else { return }
                if let png = Thumbnail.icon(NSWorkspace.shared.icon(forFile: url.path), pixels: app.isInDock == true ? 128 : 64) { peer.send(.launcherIcon(appID: app.id, png: png)) }
                await Task.yield()
            }
        }
    }

    /// Only apps from the list.
    func open(_ id: String) {
        guard let url = library.locations[id], let name = library.apps.first(where: { $0.id == id })?.name else { return }
        note(.app, "Opened \(name)")
        let wasRunning = system.runningApp(id) != nil, start = ContinuousClock.now
        Task {
            do {
                let app = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                let opened = ContinuousClock.now
                // At least a few seconds, also if macOS took long to answer.
                while start.duration(to: .now) < OpeningApps.patience(wasRunning: wasRunning, isOrdinary: app.activationPolicy == .regular) || opened.duration(to: .now) < .seconds(10) {
                    try await Task.sleep(for: .milliseconds(300))
                    guard !isEnded else { return }
                    let window = windows.catalog.listed.first { $0.isOnScreen && windows.pid(of: $0.id) == app.processIdentifier }
                    if let window { return peer.send(.windowOpened(windowID: window.id)) }
                    if app.isTerminated { break }
                }
                peer.send(.appFailed(name: name, reason: app.isTerminated ? "It quit again right away." : "It's running, but has no window."))
            } catch {
                peer.send(.appFailed(name: name, reason: error.localizedDescription))
            }
        }
    }

    // MARK: Running apps

    /// Only apps from the list, too.
    private func running(_ id: String) -> (name: String, pid: pid_t?)? {
        library.apps.first { $0.id == id }.map { ($0.name, system.runningApp(id)) }
    }

    func quit(_ id: String) {
        guard let (name, pid) = running(id), let pid, !system.state().isLocked else { return }
        note(.app, "Quit \(name)")
        system.quitApp(pid)
    }

    /// Returns once the app is in front. The rest takes its time.
    func openWindow(of id: String) async {
        guard let (name, pid) = running(id) else { return }
        let state = system.state()
        guard let pid else { return peer.send(.appFailed(name: name, reason: "It isn't running any more.")) }
        guard !state.isLocked else { return peer.send(.appFailed(name: name, reason: "That Mac is locked.")) }
        guard state.canControl else { return peer.send(.appFailed(name: name, reason: "Driftpanes Agent isn't allowed to control that Mac.")) }
        await system.activateApp(pid)
        // In its own task: a menu item that opens a modal dialog can take a while to answer.
        Task {
            if let problem = await chooseNewWindow(of: pid, name: name), !isEnded { peer.send(.appFailed(name: name, reason: problem)) }
        }
    }

    /// Returns why there is none.
    private func chooseNewWindow(of pid: pid_t, name: String) async -> String? {
        let menus = await system.readMenus(pid)
        guard !isEnded else { return nil }
        guard let item = MenuEntry.newWindowItem(in: menus, command: NSEvent.ModifierFlags.command.rawValue) else {
            return "It has no command for a new window right now."
        }
        // The list may be half a second old.
        let before = Set(windows.catalog.all.values.filter { $0.pid == pid }.map(\.id)).union(system.onScreen().filter { $0.pid == pid }.map(\.id))
        // Not waited for: with a modal dialog, which is a window too, it answers late.
        let press = Task { await system.pressMenuItem(pid, item.path, item.title) }
        let end = ContinuousClock.now + system.newWindowTime
        while ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(200))
            guard !isEnded else { return nil }
            if let window = windows.catalog.listed.first(where: { $0.isOnScreen && !before.contains($0.id) && windows.pid(of: $0.id) == pid }) {
                note(.app, "Opened a new window of \(name)")
                peer.send(.windowOpened(windowID: window.id))
                return nil
            }
        }
        return await press.value ? "It was asked for a new window, but none came." : "It refused to open a new window."
    }
}
