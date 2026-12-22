import ApplicationServices

/// Thin helpers over the C Accessibility API.
nonisolated enum Accessibility {
    /// A hung app must not hang the agent.
    static func app(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        return app
    }

    static func value(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    static func elements(_ name: String, of element: AXUIElement) -> [AXUIElement] {
        value(name, of: element) as? [AXUIElement] ?? []
    }

    static func set(_ name: String, of element: AXUIElement, to value: CFTypeRef) {
        AXUIElementSetAttributeValue(element, name as CFString, value)
    }

    static func set(position: CGPoint, of element: AXUIElement) {
        var position = position
        if let value = AXValueCreate(.cgPoint, &position) { set(kAXPositionAttribute, of: element, to: value) }
    }

    static func set(size: CGSize, of element: AXUIElement) {
        var size = size
        if let value = AXValueCreate(.cgSize, &size) { set(kAXSizeAttribute, of: element, to: value) }
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        guard let position = value(kAXPositionAttribute, of: element), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = value(kAXSizeAttribute, of: element), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var frame = CGRect.zero
        AXValueGetValue(position as! AXValue, .cgPoint, &frame.origin)
        AXValueGetValue(size as! AXValue, .cgSize, &frame.size)
        return frame
    }

    /// Accessibility has no public window ID, so match on frame, then on title.
    static func window(pid: pid_t, frame: CGRect, title: String) -> AXUIElement? {
        let matches = elements(kAXWindowsAttribute, of: app(pid)).filter { element in
            guard let candidate = self.frame(of: element) else { return false }
            return abs(candidate.minX - frame.minX) < 2 && abs(candidate.minY - frame.minY) < 2
                && abs(candidate.width - frame.width) < 2 && abs(candidate.height - frame.height) < 2
        }
        return matches.first { value(kAXTitleAttribute, of: $0) as? String == title } ?? matches.first
    }

    /// False while this login session isn't on the physical screen: each app then lists itself as its only window.
    static func showsWindows(pid: pid_t) -> Bool {
        elements(kAXWindowsAttribute, of: app(pid)).contains { value(kAXRoleAttribute, of: $0) as? String == kAXWindowRole }
    }

    /// Sheets share layer 0 with ordinary windows. They differ in not being in the app's window list,
    /// while one of its windows has a sheet. `nil` means it's too early to tell, such as during an animation.
    static func isSheet(pid: pid_t, frame: CGRect) -> Bool? {
        if window(pid: pid, frame: frame, title: "") != nil { return false }
        let windows = elements(kAXWindowsAttribute, of: app(pid))
        let hasSheet = windows.contains { window in
            elements(kAXChildrenAttribute, of: window).contains { value(kAXRoleAttribute, of: $0) as? String == kAXSheetRole }
        }
        return hasSheet ? true : nil
    }
}
