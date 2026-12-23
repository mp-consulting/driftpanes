import AppKit
import DriftCore

/// Tells the client what pops up on this Mac, while it asks for that. Banners are drawn by a process of macOS's own, in a window that is
/// only there with them, so nothing is read before that window shows up.
final class NotificationWatcher {
    private let peer: PeerConnection
    private let system: AgentSystem
    private var loop: Task<Void, Never>?
    private var tracker = BannerTracker()
    /// What is there already isn't news: at the start, and after unlocking.
    private var skipsNext = true
    private var shownSince: ContinuousClock.Instant?
    private var lastRead = ContinuousClock.now

    init(peer: PeerConnection, system: AgentSystem) {
        self.peer = peer
        self.system = system
    }

    func watch(_ isOn: Bool) {
        guard isOn != (loop != nil) else { return }
        loop?.cancel()
        loop = nil
        guard isOn else { return }
        (tracker, skipsNext, shownSince) = (BannerTracker(), true, nil)
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.look()
                // The window can be gone again within a tenth of a second.
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    func end() { watch(false) }

    private func look() async {
        // Its widgets on the desktop are far below 0.
        guard let pid = system.notificationCenter(), system.onScreen().contains(where: { $0.pid == pid && $0.layer >= 0 }) else {
            shownSince = nil
            skipsNext = false
            _ = tracker.new(in: [])
            return
        }
        let now = ContinuousClock.now, since = shownSince ?? now
        shownSince = since
        // The texts may come a little later than the window. After that, others can still join.
        guard now - since < .seconds(1) || now - lastRead >= .milliseconds(500) else { return }
        lastRead = now
        guard !system.state().isLocked else { return skipsNext = true }
        let banners = await system.banners(pid)
        guard !Task.isCancelled else { return }
        guard !system.state().isLocked else { return skipsNext = true }
        let new = tracker.new(in: banners)
        if skipsNext { return skipsNext = false }
        for var notification in new {
            notification.bundleID = system.appID(notification.app)
            if !notification.isOwn { peer.send(.notification(notification)) }
        }
    }
}

/// The banners on the screen, read through Accessibility.
nonisolated enum NotificationBanners {
    static var pid: pid_t? { NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first?.processIdentifier }

    /// Of the running app with that name, if there is only one.
    static func appID(_ name: String) -> String? {
        let ids = Set(NSWorkspace.shared.runningApplications.filter { $0.localizedName == name }.compactMap(\.bundleIdentifier))
        return ids.count == 1 ? ids.first : nil
    }

    @concurrent static func read(pid: pid_t) async -> [BannerElement] {
        var search = Search()
        return Accessibility.elements(kAXWindowsAttribute, of: Accessibility.app(pid)).flatMap { search.banners(in: $0, depth: 0) }
    }

    /// Ends early in a tree that is far bigger or slower than that of a few banners.
    private struct Search {
        private var left = 500
        private let end = ContinuousClock.now + .seconds(1)

        private mutating func children(of element: AXUIElement, depth: Int) -> [AXUIElement] {
            guard depth < 12, left > 0, .now < end else { return [] }
            let children = Accessibility.elements(kAXChildrenAttribute, of: element).prefix(left)
            left -= children.count
            return Array(children)
        }

        mutating func banners(in element: AXUIElement, depth: Int) -> [BannerElement] {
            let inner = children(of: element, depth: depth).flatMap { banners(in: $0, depth: depth + 1) }
            // Of a stack, the banners in it.
            guard inner.isEmpty, let kind = string(kAXSubroleAttribute, of: element),
                  kind.hasPrefix("AXNotificationCenterBanner") || kind.hasPrefix("AXNotificationCenterAlert") else { return inner }
            return [BannerElement(id: string(kAXIdentifierAttribute, of: element), description: string(kAXDescriptionAttribute, of: element) ?? "",
                                  texts: texts(in: element, depth: depth))]
        }

        private mutating func texts(in element: AXUIElement, depth: Int) -> [BannerElement.Text] {
            children(of: element, depth: depth).flatMap { child in
                guard string(kAXRoleAttribute, of: child) == kAXStaticTextRole else { return texts(in: child, depth: depth + 1) }
                return [BannerElement.Text(string(kAXIdentifierAttribute, of: child), string(kAXValueAttribute, of: child) ?? "")]
            }
        }

        private func string(_ name: String, of element: AXUIElement) -> String? { Accessibility.value(name, of: element) as? String }
    }
}
