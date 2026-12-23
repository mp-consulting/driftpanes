import CoreGraphics
import DriftCore
import Foundation
import Testing
@testable import DriftAgent

@Suite(.serialized, .timeLimit(.minutes(1)))
struct NotificationWatcherTests {
    private let mac = FakeMac()
    private var sent: [RemoteNotification] { mac.received.compactMap { if case .notification(let notification) = $0 { notification } else { nil } } }

    private func banner(_ id: String, _ title: String, app: String = "Mail") -> BannerElement {
        BannerElement(id: id, description: "\(app), \(title), Text", texts: [.init("title", title), .init("body", "Text")])
    }

    private func show(_ banners: BannerElement...) {
        mac.banners = banners
        mac.windows.removeAll { $0.pid == mac.notificationCenter }
        if !banners.isEmpty { mac.windows.append(WindowInfo(id: 15, pid: mac.notificationCenter, layer: 23, alpha: 1, frame: CGRect(x: 0, y: 0, width: 1000, height: 800))) }
    }

    /// Long enough for the watcher to look a few times.
    private func pause() async throws { try await Task.sleep(for: .milliseconds(700)) }

    @Test func passesOnEachBannerOnce() async throws {
        defer { mac.stop() }
        // Widgets are always there.
        mac.windows.append(WindowInfo(id: 21, pid: mac.notificationCenter, layer: -2_147_483_601, alpha: 1, frame: CGRect(x: 0, y: 0, width: 180, height: 180)))
        try await mac.connect()
        try await pause()
        #expect(mac.bannerReads == 0)
        mac.peer?.send(.watchNotifications(true))
        try await pause()
        #expect(mac.bannerReads == 0)
        show(banner("1", "First"))
        try await eventually { sent == [RemoteNotification(app: "Mail", bundleID: "id.Mail", title: "First", body: "Text")] }
        show(banner("2", "Second"), banner("1", "First"))
        try await eventually { sent.map(\.title) == ["First", "Second"] }
        try await pause()
        #expect(sent.count == 2)
        show()
        try await pause()
        show(banner("3", "First"), banner("4", "Loop", app: "Driftpanes"))
        try await eventually { sent.count == 3 }
        try await pause()
        #expect(sent.map(\.title) == ["First", "Second", "First"])
        mac.peer?.send(.watchNotifications(false))
        show()
        try await pause()
        let reads = mac.bannerReads
        show(banner("5", "Unasked"))
        try await pause()
        #expect(sent.count == 3 && mac.bannerReads == reads)
    }

    @Test func whatWasThereBeforeIsNoNews() async throws {
        defer { mac.stop() }
        show(banner("1", "Old"))
        try await mac.connect()
        mac.peer?.send(.watchNotifications(true))
        try await eventually { mac.bannerReads > 0 }
        try await pause()
        show(banner("2", "New"), banner("1", "Old"))
        try await eventually { sent.map(\.title) == ["New"] }
    }

    @Test func aLockedMacKeepsThemToItself() async throws {
        defer { mac.stop() }
        try await mac.connect()
        mac.peer?.send(.watchNotifications(true))
        try await pause()
        mac.state.isLocked = true
        show(banner("1", "Private"))
        try await pause()
        #expect(mac.bannerReads == 0)
        mac.state.isLocked = false
        try await eventually { mac.bannerReads > 0 }
        try await pause()
        #expect(sent.isEmpty)
        show(banner("2", "After"), banner("1", "Private"))
        try await eventually { sent.map(\.title) == ["After"] }
    }
}
