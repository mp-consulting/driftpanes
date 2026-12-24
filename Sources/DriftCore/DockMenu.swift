import Foundation

/// The menu of an app in another Mac's Dock.
public enum DockMenu {
    public enum Choice: Sendable, Equatable { case window(UInt32), showAll, newWindow, open, quit }

    public struct Item: Sendable, Equatable {
        public var title: String
        public var choice: Choice
        public var isChecked = false

        public init(title: String, choice: Choice, isChecked: Bool = false) { (self.title, self.choice, self.isChecked) = (title, choice, isChecked) }
    }

    /// Between them goes a line. `here` are the windows open on this Mac. Agents before version 18 know neither `newWindow` nor
    /// `quitRunningApp`: `takesCommands` is false for them.
    public static func sections(for app: InstalledApp, windows: [RemoteWindow], here: Set<UInt32>, takesCommands: Bool = true) -> [[Item]] {
        let own = windows.filter { $0.app == app.name && !$0.isScreen }
        // The list of apps may be older than that of the windows.
        let isRunning = app.isRunning || !own.isEmpty
        var actions: [Item] = own.count > 1 ? [Item(title: "Show All Windows", choice: .showAll)] : []
        if !isRunning { actions.append(Item(title: "Open", choice: .open)) } else if takesCommands { actions.append(Item(title: "New Window", choice: .newWindow)) }
        let end = isRunning && takesCommands ? [Item(title: "Quit", choice: .quit)] : []
        return [own.map { Item(title: shortened($0.title, or: app.name), choice: .window($0.id), isChecked: here.contains($0.id)) }, actions, end].filter { !$0.isEmpty }
    }

    /// Both ends tell windows apart: the file is often at one, the folder or the app at the other.
    static func shortened(_ title: String, or name: String) -> String {
        guard !title.isEmpty else { return name }
        return title.count > 60 ? "\(title.prefix(35))…\(title.suffix(24))" : title
    }
}

extension MenuEntry {
    /// Where ⌘N is in an app's menu bar, if it can be chosen now. `command` is the raw value of that modifier alone.
    /// Menus come before their submenus, and the Apple menu, the first one, isn't the app's.
    public static func newWindowItem(in bar: [MenuEntry], command: UInt) -> (path: [Int], title: String)? {
        var level = bar.enumerated().dropFirst().map { (path: [$0.offset], entry: $0.element) }
        while !level.isEmpty {
            level = level.flatMap { path, entry in (entry.children ?? []).enumerated().map { (path: path + [$0.offset], entry: $0.element) } }
            if let found = level.first(where: { $0.entry.children == nil && $0.entry.isEnabled && $0.entry.shortcut == "n" && $0.entry.shortcutModifiers == command }) {
                return (found.path, found.entry.title)
            }
        }
        return nil
    }
}
