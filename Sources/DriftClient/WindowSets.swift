import AppKit
import DriftCore
import Observation

/// Windows of one or more Macs and where they were, saved under a name. Without their titles.
struct WindowSet: Codable, Equatable, Identifiable {
    struct Part: Codable, Equatable {
        /// The ID of the saved connection.
        var mac: UUID
        /// From back to front.
        var places: [WindowPlace]
    }

    var name: String
    var parts: [Part]
    var id: String { name }
}

/// The saved window sets, by name.
@Observable
final class WindowSets {
    private(set) var sets: [WindowSet]
    @ObservationIgnored private let file: SecretFile<[WindowSet]>?

    /// Without a file they last as long as the app.
    init(file: SecretFile<[WindowSet]>? = nil) {
        self.file = file
        sets = file?.load() ?? []
    }

    /// Replaces the one with the same name.
    func save(_ set: WindowSet) throws {
        try change((sets.filter { $0.name != set.name } + [set]).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
    }

    func delete(_ set: WindowSet) throws { try change(sets.filter { $0.name != set.name }) }

    /// For a new one, until the user has a better name.
    var freeName: String { (1...).lazy.map { "Window Set \($0)" }.first { name in !self.sets.contains { $0.name == name } } ?? "" }

    private func change(_ new: [WindowSet]) throws {
        try file?.save(new)
        sets = new
    }
}

/// "Window Sets" in the app menu and in the Dock menu.
final class WindowSetsMenu: NSObject, NSMenuDelegate, NSMenuItemValidation {
    private let macs: Macs

    init(macs: Macs) { self.macs = macs }

    /// Filled at once too: the Dock may not ask again.
    func makeItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Window Sets", action: nil, keyEquivalent: ""), menu = NSMenu(title: "Window Sets")
        menu.delegate = self
        menuNeedsUpdate(menu)
        item.submenu = menu
        return item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let sets = macs.windowSets.sets
        for set in sets { menu.addItem(withTitle: set.name, action: #selector(open), keyEquivalent: "").target = self }
        if !sets.isEmpty { menu.addItem(.separator()) }
        menu.addItem(withTitle: "Save Current Windows…", action: #selector(save), keyEquivalent: "").target = self
        guard !sets.isEmpty else { return }
        let delete = NSMenu(title: "Delete")
        for set in sets { delete.addItem(withTitle: set.name, action: #selector(remove), keyEquivalent: "").target = self }
        menu.addItem(withTitle: "Delete…", action: nil, keyEquivalent: "").submenu = delete
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool { item.action != #selector(save) || macs.hasOpenWindows }

    /// By title, the one thing that surely comes back from the Dock.
    private func set(for item: NSMenuItem) -> WindowSet? { macs.windowSets.sets.first { $0.name == item.title } }

    @objc private func open(_ item: NSMenuItem) {
        guard let set = set(for: item) else { return }
        NSApp.activate()
        macs.open(set)
    }

    @objc private func remove(_ item: NSMenuItem) {
        guard let set = set(for: item) else { return }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Delete the window set “\(set.name)”?"
        alert.informativeText = "The windows themselves stay open."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { macs.delete(set) }
    }

    @objc private func save() {
        NSApp.activate()
        let alert = NSAlert(), field = NSTextField(frame: CGRect(x: 0, y: 0, width: 230, height: 24))
        alert.messageText = "Save the open windows as a set"
        alert.informativeText = "Opening it later brings back the windows of all connected Macs where they are now. A set with the same name is replaced."
        field.placeholderString = "Name"
        field.stringValue = macs.windowSets.freeName
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn { macs.saveWindows(as: field.stringValue) }
    }
}
