import AppKit
import DriftCore

/// Shows the focused remote app's menus in this Mac's menu bar.
final class MenuMirror: NSObject {
    /// Called with the path and title of the item the user picked.
    var onPick: (([Int], String) -> Void)?
    /// Called when the user opens the menu bar, to bring enabled states up to date.
    var onOpen: (() -> Void)?

    private let localMenu: NSMenu
    private let mainMenu: NSMenu
    private let localItemCount: Int
    private var isTracking = false
    private var waiting: [MenuEntry]?

    /// `mainMenu` holds this app's own menus. `localItemCount` of them stay while a remote app's are shown.
    init(mainMenu: NSMenu, keeping localItemCount: Int) {
        self.mainMenu = mainMenu
        self.localItemCount = localItemCount
        localMenu = mainMenu.copy() as! NSMenu
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(trackingBegan), name: NSMenu.didBeginTrackingNotification, object: mainMenu)
        center.addObserver(self, selector: #selector(trackingEnded), name: NSMenu.didEndTrackingNotification, object: mainMenu)
    }

    func show(_ entries: [MenuEntry]) {
        // The first remote menu is the Apple menu, which acts on the whole Mac. Leave it out.
        let shown = Array(entries.dropFirst())
        guard !shown.isEmpty else { return }
        let existing = Array(mainMenu.items.dropFirst(localItemCount))
        if update(existing, from: shown) { return }
        // Replacing menus would close the one the user has open.
        guard !isTracking else { return waiting = entries }
        waiting = nil
        removeRemoteMenus()
        for (index, entry) in shown.enumerated() { mainMenu.addItem(item(for: entry, path: [index + 1])) }
    }

    /// For a whole screen, whose menu bar is in the picture. Local menus would only get in the way of its shortcuts.
    func showNone() {
        waiting = nil
        removeRemoteMenus()
    }

    func restoreLocalMenus() {
        waiting = nil
        removeRemoteMenus()
        let copy = localMenu.copy() as! NSMenu
        for item in copy.items.dropFirst(localItemCount) {
            copy.removeItem(item)
            mainMenu.addItem(item)
        }
    }

    private func removeRemoteMenus() {
        while mainMenu.items.count > localItemCount { mainMenu.removeItem(at: localItemCount) }
    }

    /// Refreshes states in place. Returns false if the menus have a different structure.
    private func update(_ items: [NSMenuItem], from entries: [MenuEntry]) -> Bool {
        func matches(_ items: [NSMenuItem], _ entries: [MenuEntry]) -> Bool {
            items.count == entries.count && zip(items, entries).allSatisfy { item, entry in
                guard item.isSeparatorItem == entry.isSeparator, item.isSeparatorItem || item.title == entry.title,
                      (item.submenu != nil) == (entry.children != nil) else { return false }
                return matches(item.submenu?.items ?? [], entry.children ?? [])
            }
        }
        func apply(_ items: [NSMenuItem], _ entries: [MenuEntry]) {
            for (item, entry) in zip(items, entries) {
                item.isEnabled = entry.isEnabled
                item.state = entry.isChecked ? .on : .off
                apply(item.submenu?.items ?? [], entry.children ?? [])
            }
        }
        guard matches(items, entries) else { return false }
        apply(items, entries)
        return true
    }

    private func item(for entry: MenuEntry, path: [Int]) -> NSMenuItem {
        if entry.isSeparator { return .separator() }
        // The shortcut is only for show: `RemoteView` sends it to the remote app before this menu sees it.
        let item = NSMenuItem(title: entry.title, action: #selector(pick), keyEquivalent: entry.shortcut)
        item.keyEquivalentModifierMask = NSEvent.ModifierFlags(rawValue: entry.shortcutModifiers)
        item.target = self
        item.isEnabled = entry.isEnabled
        item.state = entry.isChecked ? .on : .off
        item.representedObject = path
        if let children = entry.children {
            let menu = NSMenu(title: entry.title)
            menu.autoenablesItems = false
            for (index, child) in children.enumerated() { menu.addItem(self.item(for: child, path: path + [index])) }
            item.submenu = menu
            item.action = nil
        }
        return item
    }

    @objc private func pick(_ item: NSMenuItem) {
        guard let path = item.representedObject as? [Int] else { return }
        onPick?(path, item.title)
    }

    @objc private func trackingBegan() {
        isTracking = true
        onOpen?()
    }

    @objc private func trackingEnded() {
        isTracking = false
        // After the picked item's action, which AppKit sends once tracking has ended.
        Task { if let waiting { show(waiting) } }
    }
}

extension MenuEntry {
    fileprivate var isSeparator: Bool { title.isEmpty && children == nil }
}
