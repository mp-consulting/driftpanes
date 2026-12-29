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

struct DockAppsTests {
    private func tiles(_ ids: String...) -> [[String: Any]] { ids.map { ["tile-data": ["bundle-identifier": $0]] } }

    @Test func keepsWhatTheDockShows() {
        var settings: [String: Any] = ["persistent-apps": tiles("mail", "notes") + [["tile-type": "spacer-tile", "tile-data": [String: Any]()]],
                                       "recent-apps": tiles("chess")]
        #expect(DockApps.ids(in: settings) == ["com.apple.finder", "mail", "notes", "chess"])
        settings["show-recents"] = false
        #expect(DockApps.ids(in: settings) == ["com.apple.finder", "mail", "notes"])
        #expect(DockApps.ids(in: ["persistent-apps": "broken"]) == ["com.apple.finder"])
    }

    @Test func tilesAreInTheOrderOfTheDock() {
        let apps = [InstalledApp(id: "z", name: "Zebra", isRunning: true, isInDock: true), InstalledApp(id: "m", name: "Mail", isInDock: true, dockPosition: 1),
                    InstalledApp(id: "x", name: "Not there", isInDock: false), InstalledApp(id: "a", name: "Ant", isRunning: true, isInDock: true),
                    InstalledApp(id: "f", name: "Finder", isInDock: true, dockPosition: 0)]
        #expect(DockApps.tiles(apps).map(\.id) == ["f", "m", "a", "z"])
    }

    @Test func theStripIsInTheMiddleAndTheWayToItCounts() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800), size = CGSize(width: 400, height: 60)
        func frame(_ side: NSRectEdge) -> CGRect {
            DockStripRules.frame(of: side == .minY ? size : CGSize(width: 60, height: 400), side: side, depth: 100, screen: screen)
        }
        #expect(frame(.minY) == CGRect(x: 300, y: 100, width: 400, height: 60))
        #expect(frame(.minX) == CGRect(x: 100, y: 200, width: 60, height: 400) && frame(.maxX) == CGRect(x: 840, y: 200, width: 60, height: 400))
        // On a second screen, and one that is too narrow for it.
        #expect(DockStripRules.frame(of: size, side: .minY, depth: 0, screen: CGRect(x: 1000, y: 0, width: 300, height: 800)).minX == 1000)
        let reach = DockStripRules.reach(of: frame(.minY), side: .minY, screen: screen)
        #expect(reach.contains(CGPoint(x: 500, y: 1)) && reach.contains(CGPoint(x: 310, y: 90)) && reach.contains(CGPoint(x: 900, y: 1)))
        #expect(reach.contains(CGPoint(x: 290, y: 170)) && !reach.contains(CGPoint(x: 900, y: 170)) && !reach.contains(CGPoint(x: 500, y: 180)))
        #expect(DockStripRules.touches(CGPoint(x: 999, y: 9), side: .maxX, screen: screen) && !DockStripRules.touches(CGPoint(x: 9, y: 9), side: .minY, screen: screen))
        #expect(DockStripRules.tile(for: 10, in: 900) == 52 && DockStripRules.tile(for: 30, in: 900) == 30 && DockStripRules.tile(for: 0, in: 900) == 52)
    }

    @Test func filtersApps() {
        let apps = [InstalledApp(id: "1", name: "1", isInDock: true), InstalledApp(id: "2", name: "2", isRunning: true, isInDock: true), InstalledApp(id: "3", name: "3", isInDock: false)]
        #expect(AppFilter.allCases.map { apps.filter($0.includes).map(\.id) } == [["1", "2"], ["2"], ["1", "2", "3"]])
    }
}

struct ScreenModeTests {
    private func mode(_ width: Double, _ height: Double, _ scale: Double = 1, _ rate: Double = 60) -> ScreenMode {
        ScreenMode(size: CGSize(width: width, height: height), pixels: CGSize(width: width * scale, height: height * scale), refreshRate: rate)
    }

    @Test func partsHaveTheShapeOfTheOtherScreen() {
        let wide = CGSize(width: 5120, height: 1440), here = CGSize(width: 1440, height: 900)
        #expect(ScreenPart.allCases.map { $0.area(of: wide, for: here).minX } == [0, 0, 1408, 2816])
        #expect(ScreenPart.allCases.map { $0.area(of: wide, for: here).width } == [5120, 2304, 2304, 2304])
        #expect(ScreenPart.right.area(of: CGSize(width: 1920, height: 1080), for: here) == CGRect(x: 0, y: 0, width: 1920, height: 1080))
    }

    @Test func takesTheShapeThenTheSizeThenTheSharpest() {
        let wide = [mode(5120, 1440), mode(2560, 1440), mode(1920, 1200), mode(1440, 900), mode(1440, 900, 2), mode(1440, 900, 2, 120), mode(1280, 800)]
        func best(_ width: Double, _ height: Double, _ modes: [ScreenMode]) -> ScreenMode? { ScreenMode.best(for: CGSize(width: width, height: height), among: modes).map { modes[$0] } }
        #expect(best(1440, 900, wide) == mode(1440, 900, 2, 120))
        #expect(best(1512, 945, wide) == mode(1440, 900, 2, 120))
        #expect(best(1800, 1125, wide) == mode(1920, 1200))
        #expect(best(1440, 900, [wide[0], wide[1]]) == wide[1])
        #expect(best(1440, 900, [wide[0]]) == nil && best(1440, 900, []) == nil && best(0, .nan, wide) == nil)
    }
}
