import AppKit
import DriftCore

/// Lists this Mac's apps for the client, and opens them.
final class AppLauncher {
    private let peer: PeerConnection
    private let windows: FloatedWindows
    private let note: (ActivityEvent.Kind, String) -> Void
    private var library = AppLibrary()
    private var iconLoop: Task<Void, Never>?
    private var isEnded = false

    init(peer: PeerConnection, windows: FloatedWindows, note: @escaping (ActivityEvent.Kind, String) -> Void) {
        self.note = note
        self.peer = peer
        self.windows = windows
    }

    func end() {
        isEnded = true
        iconLoop?.cancel()
    }

    func sendApps() {
        iconLoop?.cancel()
        iconLoop = Task {
            library = await AppLibrary.load()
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
        Task {
            do {
                let app = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                // Big apps take their time.
                for _ in 0..<100 {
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
}
