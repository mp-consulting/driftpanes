import Foundation
import Testing
@testable import DriftCore

struct UpdateTests {
    private func json(tag: String = "v1.2.0", page: String = "https://github.com/mp-consulting/driftpanes/releases/tag/v1.2.0", name: String = "Driftpanes-1.2.0.dmg",
                      download: String = "https://github.com/mp-consulting/driftpanes/releases/download/v1.2.0/Driftpanes-1.2.0.dmg") -> Data {
        Data(#"{"tag_name": "\#(tag)", "html_url": "\#(page)", "assets": [{"name": "\#(name)", "browser_download_url": "\#(download)"}]}"#.utf8)
    }

    @Test func versionsCompareByNumber() throws {
        let old = try #require(AppVersion("1.9.0")), new = try #require(AppVersion("v1.10"))
        #expect(old < new && AppVersion("1.1") == AppVersion("1.1.0"))
        #expect(AppVersion("1.0-beta") == nil && AppVersion("") == nil)
    }

    @Test func readsARelease() throws {
        let release = try Release(gitHubJSON: json())
        #expect(release.version == AppVersion("1.2.0"))
        #expect(release.diskImageURL.lastPathComponent == "Driftpanes-1.2.0.dmg")
    }

    @Test func refusesDownloadsFromElsewhere() {
        #expect(throws: Release.Failure.noDiskImage) { try Release(gitHubJSON: json(download: "https://example.com/Driftpanes-1.2.0.dmg")) }
        #expect(throws: Release.Failure.noDiskImage) { try Release(gitHubJSON: json(name: "Other.dmg")) }
        #expect(throws: Release.Failure.unreadable) { try Release(gitHubJSON: json(page: "https://example.com")) }
        #expect(throws: Release.Failure.badVersion("next")) { try Release(gitHubJSON: json(tag: "next")) }
    }

    @Test func checksOnceADay() {
        let now = Date.now
        #expect(UpdateSchedule.isDue(lastCheck: nil))
        #expect(!UpdateSchedule.isDue(lastCheck: now.addingTimeInterval(-3600), now: now))
        #expect(UpdateSchedule.isDue(lastCheck: now.addingTimeInterval(-90_000), now: now))
        #expect(UpdateSchedule.isDue(lastCheck: now.addingTimeInterval(60), now: now))
    }
}
