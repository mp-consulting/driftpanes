import Foundation
import Testing
@testable import DriftCore

struct AppOrderTests {
    private let apps = [
        InstalledApp(id: "b", name: "Browser", daysUsed: 4, launches: 24, lastUsed: Date(timeIntervalSince1970: 300)),
        InstalledApp(id: "c", name: "Chess"),
        InstalledApp(id: "a", name: "Atlas"),
        // Started by macOS all day long.
        InstalledApp(id: "s", name: "Stocks", daysUsed: 3, launches: 594, lastUsed: Date(timeIntervalSince1970: 100)),
        InstalledApp(id: "m", name: "Mail", daysUsed: 4, launches: 67, lastUsed: Date(timeIntervalSince1970: 200)),
    ]

    @Test(arguments: zip(AppOrder.allCases, [["Mail", "Browser", "Stocks", "Atlas", "Chess"], ["Browser", "Mail", "Stocks", "Atlas", "Chess"],
                                             ["Atlas", "Browser", "Chess", "Mail", "Stocks"]]))
    func sortsApps(order: AppOrder, names: [String]) {
        #expect(order.sorted(apps).map(\.name) == names)
    }

    @Test func sortsWindowsByTheirApp() {
        let windows = [("Stocks", "one"), ("Unlisted", "two"), ("Mail", "three"), ("Stocks", "four")].enumerated().map { index, window in
            RemoteWindow(id: UInt32(index + 1), app: window.0, title: window.1, frame: .zero)
        }
        #expect(AppOrder.mostUsed.sorted(windows, apps: apps).map(\.title) == ["three", "one", "four", "two"])
        #expect(AppOrder.name.sorted(windows, apps: apps).map(\.title) == ["three", "one", "four", "two"])
    }
}
