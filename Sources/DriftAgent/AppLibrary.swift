import AppKit
import DriftCore

/// The apps installed on this Mac, for the client's launcher.
nonisolated struct AppLibrary: Sendable {
    /// By bundle identifier. The client can open these and nothing else.
    private(set) var locations: [String: URL] = [:]
    private(set) var apps: [InstalledApp] = []

    private static let folders = [
        "/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
        URL.homeDirectory.appending(path: "Applications").path,
        // Finder, which people do quit.
        "/System/Library/CoreServices/Finder.app",
    ]

    @concurrent
    static func load() async -> AppLibrary {
        var library = AppLibrary()
        for folder in folders { library.add(from: URL(filePath: folder), depth: 1) }
        library.apps.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return library
    }

    private mutating func add(from url: URL, depth: Int) {
        if url.pathExtension == "app" { return add(url) }
        guard depth >= 0, let contents = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { return }
        // Some makers put their apps in a folder of their own.
        for item in contents where item.pathExtension == "app" || item.hasDirectoryPath { add(from: item, depth: depth - 1) }
    }

    private mutating func add(_ url: URL) {
        guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, locations[id] == nil, id != Bundle.main.bundleIdentifier else { return }
        // Menu bar and background apps have no window to show.
        let isHidden = ["LSUIElement", "LSBackgroundOnly"].contains { key in
            let value = bundle.object(forInfoDictionaryKey: key)
            return (value as? Bool) == true || (value as? String) == "1"
        }
        guard !isHidden else { return }
        locations[id] = url
        let name = FileManager.default.displayName(atPath: url.path)
        apps.append(InstalledApp(id: id, name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name))
    }
}
