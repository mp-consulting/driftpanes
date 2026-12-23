import Foundation

/// Which apps are in a Mac's Dock.
public enum DockApps {
    /// The ones kept there, and the recent ones if it shows them, from the Dock's own settings. Finder is always there. Running apps
    /// are too, but the settings don't say. In the order of the Dock.
    public static func ids(in settings: [String: Any]) -> [String] {
        let showsRecent = settings["show-recents"] as? Bool ?? true
        let tiles = [settings["persistent-apps"], showsRecent ? settings["recent-apps"] : nil].compactMap { $0 as? [[String: Any]] }.joined()
        var seen: Set<String> = []
        return (["com.apple.finder"] + tiles.compactMap { ($0["tile-data"] as? [String: Any])?["bundle-identifier"] as? String }).filter { seen.insert($0).inserted }
    }

    /// What is in the Dock, as it is there. Running apps that aren't kept in it come last.
    public static func tiles(_ apps: [InstalledApp]) -> [InstalledApp] {
        apps.filter { $0.isInDock == true }.sorted {
            let (one, other) = ($0.dockPosition ?? .max, $1.dockPosition ?? .max)
            return one == other ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : one < other
        }
    }
}

/// Which apps the launcher lists.
public enum AppFilter: CaseIterable, Sendable {
    case dock, open, all

    public func includes(_ app: InstalledApp) -> Bool {
        switch self {
        case .dock: app.isInDock == true
        case .open: app.isRunning
        case .all: true
        }
    }
}

/// Where another Mac's Dock slides out on this one. `side` is the side of the screen, in AppKit's points from the bottom-left.
public enum DockStripRules {
    /// As big as they fit, and no bigger than is usual.
    public static func tile(for count: Int, in length: CGFloat) -> CGFloat { min(52, max(20, (length / CGFloat(max(count, 1))).rounded(.down))) }

    /// `depth` away from the side, and as close to the pointer as the screen allows.
    public static func frame(of size: CGSize, side: NSRectEdge, depth: CGFloat, pointer: CGPoint, screen: CGRect) -> CGRect {
        func along(_ middle: CGFloat, _ length: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            max(min(middle - length / 2, high - length - 8), low + 8).rounded()
        }
        let origin = switch side {
        case .minX: CGPoint(x: screen.minX + depth, y: along(pointer.y, size.height, screen.minY, screen.maxY))
        case .maxX: CGPoint(x: screen.maxX - depth - size.width, y: along(pointer.y, size.height, screen.minY, screen.maxY))
        default: CGPoint(x: along(pointer.x, size.width, screen.minX, screen.maxX), y: screen.minY + depth)
        }
        return CGRect(origin: origin, size: size)
    }

    /// The strip and the way to it from the side of the screen, over this Mac's own Dock.
    public static func reach(of frame: CGRect, side: NSRectEdge, screen: CGRect) -> CGRect {
        let edge = switch side {
        case .minX: CGRect(x: screen.minX, y: frame.minY, width: 1, height: frame.height)
        case .maxX: CGRect(x: screen.maxX - 1, y: frame.minY, width: 1, height: frame.height)
        default: CGRect(x: frame.minX, y: screen.minY, width: frame.width, height: 1)
        }
        return frame.union(edge).insetBy(dx: -14, dy: -14)
    }

    public static func touches(_ pointer: CGPoint, side: NSRectEdge, screen: CGRect) -> Bool {
        switch side {
        case .minX: pointer.x <= screen.minX + 2
        case .maxX: pointer.x >= screen.maxX - 2
        default: pointer.y <= screen.minY + 2
        }
    }
}
