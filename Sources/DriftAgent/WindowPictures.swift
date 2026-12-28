import CoreGraphics
import DriftCore
import Foundation

/// The icons and small pictures in the client's window list.
final class WindowPictures {
    private let peer: PeerConnection
    private let windows: FloatedWindows
    private var loop: Task<Void, Never>?
    private var sentPictures: [CGWindowID: Data] = [:]
    private var sentIcons: Set<String> = []

    init(peer: PeerConnection, windows: FloatedWindows) {
        self.peer = peer
        self.windows = windows
    }

    func end() { loop?.cancel() }

    func sendIcons() {
        for window in windows.catalog.listed where !sentIcons.contains(window.app) {
            guard let pid = windows.pid(of: window.id), let icon = Thumbnail.icon(pid: pid) else { continue }
            sentIcons.insert(window.app)
            peer.send(.appIcon(app: window.app, png: icon))
        }
    }

    /// Of all windows, or of one app's. `nil` for no pictures.
    func watch(width: Int?, app: String?) {
        loop?.cancel()
        loop = nil
        guard let width else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.send(width: width, app: app)
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func send(width: Int, app: String?) async {
        let catalog = windows.catalog
        sentPictures = sentPictures.filter { catalog.all[$0.key] != nil || catalog.display($0.key) != nil }
        // The ones without a picture come first, or a slow network would leave the last ones empty.
        // A minimized window keeps its last picture.
        let listed = catalog.listed.filter { $0.isOnScreen && (app == nil || $0.app == app) }
        for window in listed.filter({ sentPictures[$0.id] == nil }) + listed.filter({ sentPictures[$0.id] != nil }) {
            // The floating windows' video matters more.
            guard !Task.isCancelled, !windows.isPaused, peer.unsentBytes < Backlog.background else { return }
            var taken: Data?
            do {
                if let display = windows.catalog.display(window.id)?.source { taken = try await Thumbnail.capture(display, without: windows.hiddenApps, width: width) }
                else if let source = windows.catalog.all[window.id]?.source { taken = try await Thumbnail.capture(source, rim: windows.catalog.all[window.id]?.rim ?? 0, width: width) }
            } catch { windows.failed(error) }
            guard let picture = taken, !Task.isCancelled, sentPictures[window.id] != picture else { continue }
            sentPictures[window.id] = picture
            peer.send(.thumbnail(windowID: window.id, jpeg: picture))
        }
    }
}
