import CoreGraphics
import DriftCore

/// Gives windows the size they have on the client, during a resize there and after a double-click on a title bar here.
final class WindowResizer {
    private let peer: PeerConnection
    private let system: AgentSystem
    private let windows: FloatedWindows
    private let control: any InputControl
    /// Being resized for the client. Its size is reported once it's final.
    private(set) var resizing: CGWindowID?
    /// Zoomed by a double-click, until the client has said how big it should be.
    private var zooming: CGWindowID?

    init(peer: PeerConnection, system: AgentSystem, windows: FloatedWindows, control: any InputControl) {
        self.peer = peer
        self.system = system
        self.windows = windows
        self.control = control
    }

    /// The final size. Only the agent knows for sure when the app has refused one, so it also finds the next best for a window that `fills` a space.
    func resize(_ window: WindowTarget, to size: CGSize, fills: Bool) async {
        resizing = window.id
        if zooming == window.id {
            await settle(window.id)
            zooming = nil
        }
        let before = system.frame(window.id)?.size
        await control.resize(window, to: size)
        if fills, let result = await result(of: window.id, from: before, to: size), let shaped = WindowRules.size(shapedLike: size, for: result) {
            await control.resize(window, to: shaped)
        }
        resizing = nil
    }

    /// A size on the way there.
    func follow(_ window: WindowTarget, to size: CGSize) async {
        guard let frame = system.frame(window.id) else { return }
        if resizing != window.id {
            resizing = window.id
            Task { await windows.aim(window.id, at: frame, withRoom: true) }
        }
        await control.followResize(window, to: size)
    }

    /// Only the app knows whether a double-click hit its title bar or a button in it. If it did, the window changes size.
    func followZoom(of id: CGWindowID, from before: CGRect) async {
        guard zooming == nil, resizing == nil else { return }
        for _ in 0..<20 {
            guard let frame = system.frame(id), windows.isStreaming(id) else { return }
            if abs(frame.width - before.width) > 2 || abs(frame.height - before.height) > 2 {
                guard resizing == nil else { return }
                zooming = id
                // Keeps the size in between to itself: the client is about to ask for another.
                resizing = id
                peer.send(.windowZoomed(windowID: id))
                await windows.aim(id, at: frame, withRoom: true)
                try? await Task.sleep(for: .seconds(3))
                if zooming == id { (zooming, resizing) = (nil, nil) }
                return
            }
            try? await Task.sleep(for: .milliseconds(40))
        }
    }

    /// The size a window ends up with. The window server can be behind, and an old size would look like a refusal.
    private func result(of id: CGWindowID, from before: CGSize?, to size: CGSize) async -> CGSize? {
        for _ in 0..<20 {
            guard let now = system.frame(id)?.size else { return nil }
            if WindowRules.size(shapedLike: size, for: now) == nil { return now }
            if now != before { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        await settle(id)
        return system.frame(id)?.size
    }

    /// Waits for the app's own animation, which would fight a resize.
    private func settle(_ id: CGWindowID) async {
        var last = system.frame(id), calm = 0
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(60))
            let now = system.frame(id)
            calm = now == last ? calm + 1 : 0
            if calm == 3 { return }
            last = now
        }
    }
}
