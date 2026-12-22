import AppKit
import ApplicationServices
import DriftCore

/// Reads an app's menu bar and triggers its items, without opening any menu on the remote screen.
nonisolated enum MenuBridge {
    private static let maximumEntries = 3000
    private static let attributes = [
        kAXTitleAttribute, kAXEnabledAttribute, kAXMenuItemMarkCharAttribute,
        kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute, kAXChildrenAttribute,
    ]

    @concurrent
    static func read(pid: pid_t) async -> [MenuEntry] {
        guard let bar = menuBar(pid) else { return [] }
        var budget = maximumEntries
        return Accessibility.elements(kAXChildrenAttribute, of: bar).map { entry($0, budget: &budget) }
    }

    /// Does nothing if the item at `path` no longer has the title the user clicked.
    @concurrent
    static func perform(pid: pid_t, path: [Int], title: String) async -> Bool {
        guard var element = menuBar(pid) else { return false }
        for (depth, index) in path.enumerated() {
            let container = depth == 0 ? element : Accessibility.elements(kAXChildrenAttribute, of: element).first
            let children = container.map { Accessibility.elements(kAXChildrenAttribute, of: $0) } ?? []
            guard children.indices.contains(index) else { return false }
            element = children[index]
        }
        guard Accessibility.value(kAXTitleAttribute, of: element) as? String == title else { return false }
        return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }

    private static func menuBar(_ pid: pid_t) -> AXUIElement? {
        guard let bar = Accessibility.value(kAXMenuBarAttribute, of: Accessibility.app(pid)),
              CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        return (bar as! AXUIElement)
    }

    private static func entry(_ element: AXUIElement, budget: inout Int) -> MenuEntry {
        budget -= 1
        // One round trip per item instead of six. Missing attributes come back as error values.
        var result: CFArray?
        guard budget > 0, AXUIElementCopyMultipleAttributeValues(element, attributes as CFArray, [], &result) == .success,
              let values = result as? [Any], values.count == 6 else { return MenuEntry(title: "") }
        let submenu = (values[5] as? [AXUIElement])?.first
        return MenuEntry(
            title: values[0] as? String ?? "",
            isEnabled: values[1] as? Bool ?? false,
            isChecked: !(values[2] as? String ?? "").isEmpty,
            shortcut: (values[3] as? String ?? "").lowercased(),
            shortcutModifiers: modifiers(values[4] as? Int ?? 0).rawValue,
            children: submenu.map { menu in
                Accessibility.elements(kAXChildrenAttribute, of: menu).map { entry($0, budget: &budget) }
            })
    }

    /// Accessibility's bits: 1 Shift, 2 Option, 4 Control, 8 *no* Command.
    private static func modifiers(_ bits: Int) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = bits & 8 == 0 ? .command : []
        if bits & 1 != 0 { flags.insert(.shift) }
        if bits & 2 != 0 { flags.insert(.option) }
        if bits & 4 != 0 { flags.insert(.control) }
        return flags
    }
}
