import Foundation
import Testing
@testable import DriftCore

struct NotificationTests {
    /// As read on macOS 27.3.
    private func banner(_ id: String?, _ title: String, _ subtitle: String = "", _ body: String = "", app: String = "Mail") -> BannerElement {
        let parts = [("title", title), ("subtitle", subtitle), ("body", body)].filter { !$0.1.isEmpty }
        return BannerElement(id: id, description: ([app] + parts.map(\.1)).joined(separator: ", "), texts: parts.map { .init($0.0, $0.1) })
    }

    @Test func readsABanner() {
        #expect(banner("1", "Hello, you", "Sub, title", "Yes, a comma", app: "Notes, Inc.").notification
            == RemoteNotification(app: "Notes, Inc.", title: "Hello, you", subtitle: "Sub, title", body: "Yes, a comma"))
        #expect(banner("1", "Only a title").notification == RemoteNotification(app: "Mail", title: "Only a title"))
        #expect(banner("1", "", "", "Only a body").notification == RemoteNotification(app: "Mail", title: "", body: "Only a body"))
    }

    @Test func readsABannerWithPartsMissing() {
        func read(_ description: String, _ texts: String...) -> RemoteNotification? {
            BannerElement(description: description, texts: texts.map { .init(nil, $0) }).notification
        }
        #expect(read("Mail, A, B, C", "A", "B", "C") == RemoteNotification(app: "Mail", title: "A", subtitle: "B", body: "C"))
        #expect(read("Mail, A, B, now", "A", "B") == RemoteNotification(app: "Mail", title: "A", body: "B"))
        #expect(read("", "A") == RemoteNotification(app: "", title: "A"))
        #expect(read("Mail, A, B, C") == RemoteNotification(app: "Mail", title: "A", body: "B, C"))
        #expect(read("Mail") == nil && read("") == nil)
    }

    @Test func limitsWhatTheOtherSideSends() throws {
        var long = RemoteNotification(app: "Mail", title: "")
        long.title = "a\u{202E}b\u{7}\nc" + String(repeating: "x", count: 5000)
        long.body = "one\ntwo" + String(repeating: "e\u{301}", count: 5000)
        let sent = try JSONDecoder().decode(RemoteNotification.self, from: JSONEncoder().encode(long)).limited
        #expect(sent.title.hasPrefix("ab cx") && sent.title.unicodeScalars.count <= 200)
        #expect(sent.body.hasPrefix("one\ntwo") && sent.body.unicodeScalars.count <= 1000)
    }

    @Test func saysWhereItIsFrom() {
        #expect(RemoteNotification(app: "Mail", title: "Hi").origin(mac: "Studio") == "Mail on Studio")
        #expect(RemoteNotification(app: "", title: "Hi", subtitle: "Sub").origin(mac: "Studio") == "Studio · Sub")
        #expect(RemoteNotification(app: "Driftpanes", title: "Hi").isOwn && !RemoteNotification(app: "Mail", title: "Hi").isOwn)
    }

    @Test func tellsEachBannerOnce() {
        var tracker = BannerTracker()
        func new(_ banners: BannerElement...) -> [String] { tracker.new(in: banners).map(\.title) }
        #expect(new(banner("1", "A")) == ["A"])
        #expect(new(banner("1", "A")) == [])
        // Another one on top, with the same text. Then the first one changes.
        #expect(new(banner("2", "A"), banner("1", "A")) == ["A"])
        #expect(new(banner("2", "A"), banner("1", "A, changed")) == [])
        #expect(new() == [])
        // Back in Notification Center.
        #expect(new(banner("1", "A")) == [])
        #expect(new() == [])
        #expect(new(banner("3", "A")) == ["A"])
    }

    @Test func tellsEachBannerOnceWithoutLastingIDs() {
        var tracker = BannerTracker()
        func new(_ banners: BannerElement...) -> [String] { tracker.new(in: banners).map(\.title) }
        #expect(new(banner(nil, "A")) == ["A"])
        #expect(new(banner(nil, "A")) == [] && new(banner("x", "A")) == [] && new(banner("y", "A")) == [])
        #expect(new(banner(nil, "A"), banner(nil, "A")) == ["A"])
        #expect(new() == [] && new(banner(nil, "A")) == ["A"])
    }

    @Test func openingNotificationCenterIsNoNews() {
        var tracker = BannerTracker()
        let old = (1...4).map { banner("\($0)", "Old \($0)") }
        #expect(tracker.new(in: old) == [])
        #expect(tracker.new(in: old + [banner("5", "New")]).map(\.title) == ["New"])
    }
}
