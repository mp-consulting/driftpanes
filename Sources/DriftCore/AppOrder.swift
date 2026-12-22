import Foundation

/// How the launcher sorts apps, and windows by their app.
public enum AppOrder: String, CaseIterable, Sendable {
    case mostUsed, lastUsed, name

    public func sorted(_ apps: [InstalledApp]) -> [InstalledApp] {
        apps.sorted { first, second in
            switch self {
            case .mostUsed:
                // Days before launches: macOS starts some apps hundreds of times by itself.
                let days = (first.daysUsed ?? 0, second.daysUsed ?? 0), launches = (first.launches ?? 0, second.launches ?? 0)
                if days.0 != days.1 { return days.0 > days.1 }
                if launches.0 != launches.1 { return launches.0 > launches.1 }
            case .lastUsed:
                let dates = (first.lastUsed ?? .distantPast, second.lastUsed ?? .distantPast)
                if dates.0 != dates.1 { return dates.0 > dates.1 }
            case .name: break
            }
            return first.name.localizedStandardCompare(second.name) == .orderedAscending
        }
    }

    /// Whole screens stay on top. Windows of one app stay together, in the order they came.
    public func sorted(_ windows: [RemoteWindow], apps: [InstalledApp]) -> [RemoteWindow] {
        // An app the launcher doesn't list still has its name.
        let listed = Set(apps.map(\.name))
        let others = Set(windows.map(\.app)).subtracting(listed).map { InstalledApp(id: $0, name: $0) }
        let ranks = Dictionary(sorted(apps + others).enumerated().map { ($1.name, $0) }, uniquingKeysWith: min)
        return windows.enumerated().sorted { first, second in
            func key(_ item: (offset: Int, element: RemoteWindow)) -> (Int, Int) {
                (item.element.isScreen ? -1 : ranks[item.element.app] ?? .max, item.offset)
            }
            return key(first) < key(second)
        }.map(\.element)
    }
}
