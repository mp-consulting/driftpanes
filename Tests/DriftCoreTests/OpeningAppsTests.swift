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

    @Test func tellsWhetherSomeoneWaited() {
        var opening = both
        #expect(!opening.opened(windowOf: "Mail", hadWindows: true) && opening.opened(windowOf: "Notes", hadWindows: false))
    }

    @Test func waitsLongerForAnAppThatHasToStart() {
        let start = OpeningApps.patience(wasRunning: false, isOrdinary: true)
        #expect(start >= .seconds(90) && start < OpeningApps.patience)
        #expect(OpeningApps.patience(wasRunning: true, isOrdinary: true) == .seconds(30) && OpeningApps.patience(wasRunning: false, isOrdinary: false) == .seconds(30))
    }

    @Test func namesComeWithoutInvisibleMarks() {
        #expect("\u{200E}WhatsApp".appName == "WhatsApp" && "Café 日本".appName == "Café 日本" && "👩‍💻 Code".appName == "👩‍💻 Code")
    }

    @Test func aWindowThatIsHereEndsTheWait() {
        var opening = both
        opening.shown(windowOf: "Mail")
        #expect(opening.apps.count == 2)
        opening.shown(windowOf: "Slack")
        #expect(opening.apps.map(\.id) == ["notes"])
    }
}
