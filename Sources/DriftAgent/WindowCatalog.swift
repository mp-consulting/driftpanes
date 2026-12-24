import AppKit
import DriftCore
import ScreenCaptureKit

/// What input and window control need to know about a window.
struct WindowTarget {
    var id: CGWindowID
    var pid: pid_t
    var title: String
    var isPopup: Bool
    /// Set for a whole screen, where input goes to whatever is there, and for the ends of the menu bar.
    var screen: CGRect?
    /// What the client doesn't show of it, all around.
    var rim: CGFloat = 0

    var frame: CGRect? { screen ?? WindowInfo.frame(of: id).map { WindowRules.trimmed($0, by: rim) } }
}

/// One entry of the window server's list. Much cheaper to get than `SCShareableContent`.
nonisolated struct WindowInfo {
    var id: CGWindowID
    var pid: pid_t
    var layer: Int
    var alpha: Double
    var frame: CGRect
    /// Empty without Screen Recording.
    var title = ""
    /// `false` while minimized, hidden or on another Space.
    var isOnScreen = false
    /// The invisible rim of a menu or an alert.
    var margin: CGFloat = 0
    var visibleFrame: CGRect { WindowRules.trimmed(frame, by: margin) }

    /// Also knows how much of a menu or an alert can be seen, which takes a look at the hidden windows.
    static func onScreenWithMargins() -> [WindowInfo] {
        var shown = onScreen()
        guard shown.contains(where: { WindowRules.hasRim(layer: $0.layer) }) else { return shown }
        let twins = Dictionary(grouping: list(.optionAll, relativeTo: kCGNullWindowID).filter { WindowRules.hasRim(layer: $0.layer) && !$0.isOnScreen }, by: \.pid)
        for index in shown.indices where WindowRules.hasRim(layer: shown[index].layer) {
            shown[index].margin = WindowRules.menuMargin(of: shown[index].frame, twins: (twins[shown[index].pid] ?? []).filter { $0.layer == shown[index].layer }.map(\.frame))
        }
        return shown
    }

    /// The topmost ordinary window at `point` of `windows`, which are in order. The window `id` counts on any layer: an app can put its
    /// main window on the one of modal panels, as Keynote does with its welcome screen.
    static func top(of windows: [WindowInfo], at point: CGPoint, for id: CGWindowID) -> WindowInfo? {
        windows.first { ($0.layer == 0 || $0.id == id) && $0.alpha > 0 && $0.frame.contains(point) }
    }

    static func onScreen() -> [WindowInfo] { list(.optionOnScreenOnly, relativeTo: kCGNullWindowID) }

    static func frame(of id: CGWindowID) -> CGRect? { list(.optionIncludingWindow, relativeTo: id).first?.frame }

    static func isOnScreen(_ id: CGWindowID) -> Bool { list(.optionIncludingWindow, relativeTo: id).first?.isOnScreen ?? false }

    private static func list(_ options: CGWindowListOption, relativeTo id: CGWindowID) -> [WindowInfo] {
        let entries = CGWindowListCopyWindowInfo(options, id) as? [[CFString: Any]] ?? []
        return entries.compactMap { entry in
            guard let id = entry[kCGWindowNumber] as? CGWindowID,
                  let pid = entry[kCGWindowOwnerPID] as? pid_t,
                  let layer = entry[kCGWindowLayer] as? Int,
                  let bounds = entry[kCGWindowBounds] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return WindowInfo(id: id, pid: pid, layer: layer, alpha: entry[kCGWindowAlpha] as? Double ?? 1, frame: frame,
                              title: entry[kCGWindowName] as? String ?? "", isOnScreen: entry[kCGWindowIsOnscreen] as? Bool ?? false)
        }
    }
}

/// The capturable windows at one moment. ScreenCaptureKit's own descriptions come along for capturing. Tests can't make those.
struct WindowCatalog {
    struct Window {
        var id: CGWindowID
        /// `nil` for the system's own.
        var pid: pid_t?
        var title: String
        /// Without the rim.
        var frame: CGRect
        /// The invisible rim of an alert that is listed like a window.
        var rim: CGFloat = 0
        var isOnScreen: Bool
        var source: SCWindow?
    }

    struct Display {
        var id: CGDirectDisplayID
        var frame: CGRect
        var source: SCDisplay?
    }

    var all: [CGWindowID: Window] = [:]
    /// The ones offered to the client.
    var listed: [RemoteWindow] = []
    /// The main one first.
    var displays: [Display] = []
    /// Everything that can put something on the screen, the desktop included.
    var apps: [SCRunningApplication] = []

    func display(_ id: UInt32) -> Display? { displays.enumerated().first { RemoteWindow.screenID($0.offset) == id }?.element }

    /// `floating` windows stay listed while minimized or on another Space. `attached` ones are never listed.
    static func load(floating: Set<CGWindowID>, attached: Set<CGWindowID>) async throws -> WindowCatalog {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let ownID = ProcessInfo.processInfo.processIdentifier
        // Apps with an ordinary window. Anything modal is a pop-up of that.
        let ordinary = Set(content.windows.filter { $0.isOnScreen && $0.windowLayer == 0 && WindowRules.isListable($0.frame.size) }.compactMap { $0.owningApplication?.processID })
        let listed = content.windows.filter { window in
            if floating.contains(window.windowID) { return true }
            guard !attached.contains(window.windowID),
                  let app = window.owningApplication, app.processID != ownID, !app.applicationName.isEmpty else { return false }
            return window.isOnScreen && WindowRules.isMainLayer(window.windowLayer, hasOrdinaryWindow: ordinary.contains(app.processID)) && WindowRules.isListable(window.frame.size)
        }
        let isAlert = Set(listed.filter { $0.windowLayer != 0 }.map(\.windowID))
        let rims = isAlert.isEmpty ? [:] : Dictionary(WindowInfo.onScreenWithMargins().filter { isAlert.contains($0.id) }.map { ($0.id, $0.margin) }, uniquingKeysWith: { first, _ in first })
        func frame(_ window: SCWindow) -> CGRect { WindowRules.trimmed(window.frame, by: rims[window.windowID] ?? 0) }
        let displays = content.displays.sorted { ($0.displayID == CGMainDisplayID() ? 0 : 1, $0.displayID) < ($1.displayID == CGMainDisplayID() ? 0 : 1, $1.displayID) }
        let screens = displays.enumerated().map { index, display in
            let screen = NSScreen.screens.first { $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID == display.displayID }
            // An AirPlay or virtual display can have an empty name, with only its kind behind it.
            let name = screen.map(\.localizedName).flatMap { $0.isEmpty || $0.hasPrefix(" ") ? nil : $0 } ?? "Screen \(index + 1)"
            return RemoteWindow(id: RemoteWindow.screenID(index), app: "Whole Screen", title: name, frame: display.frame)
        }
        return WindowCatalog(
            all: Dictionary(content.windows.map {
                ($0.windowID, Window(id: $0.windowID, pid: $0.owningApplication?.processID, title: $0.title ?? "", frame: frame($0), rim: rims[$0.windowID] ?? 0, isOnScreen: $0.isOnScreen, source: $0))
            }, uniquingKeysWith: { first, _ in first }),
            listed: screens + listed.map {
                RemoteWindow(id: $0.windowID, app: $0.owningApplication?.applicationName.appName ?? "", title: $0.title ?? "",
                             frame: frame($0), isOnScreen: $0.isOnScreen)
            }.sorted { ($0.app, $0.title, $0.id) < ($1.app, $1.title, $1.id) },
            displays: displays.map { Display(id: $0.displayID, frame: $0.frame, source: $0) }, apps: content.applications)
    }
}
