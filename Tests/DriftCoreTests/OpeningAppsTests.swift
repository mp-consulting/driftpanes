import DriftCore
import Testing

struct OpeningAppsTests {
    private var both: OpeningApps {
        var opening = OpeningApps()
        opening.start("slack", name: "Slack")
        opening.start("notes", name: "Notes")
        return opening
    }

    @Test func endsWithItsOwnWindow() {
        var opening = both
        opening.opened(windowOf: "Notes", hadWindows: false)
        #expect(opening.apps.map(\.id) == ["slack"])
        opening.opened(windowOf: "Slack", hadWindows: true)
        #expect(opening.apps.isEmpty)
    }

    @Test func aWindowUnderAnotherNameEndsTheOldest() {
        var opening = both
        opening.opened(windowOf: "Mail", hadWindows: true)
        #expect(opening.apps.count == 2)
        opening.opened(windowOf: "Slack Helper", hadWindows: false)
        #expect(opening.apps.map(\.id) == ["notes"])
    }

    @Test func endsWhenItFailsAndIsThereOnlyOnce() {
        var opening = both
        opening.start("slack", name: "Slack")
        #expect(opening.apps.map(\.id) == ["notes", "slack"])
        opening.failed("Notes")
        opening.stop("slack")
        #expect(opening.apps.isEmpty)
    }
}
