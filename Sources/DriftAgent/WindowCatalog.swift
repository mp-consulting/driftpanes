import AppKit
import DriftCore
import ScreenCaptureKit

/// What input and window control need to know about a window.
struct WindowTarget {
    var id: CGWindowID
    var pid: pid_t
    var title: String
    var isPopup: Bool
}

/// One entry of the window server's list. Much cheaper to get than `SCShareableContent`.
struct WindowInfo {
    var id: CGWindowID
    var pid: pid_t
    var layer: Int
    var alpha: Double
    var frame: CGRect

    static func onScreen() -> [WindowInfo] { list(.optionOnScreenOnly, relativeTo: kCGNullWindowID) }

    static func frame(of id: CGWindowID) -> CGRect? { list(.optionIncludingWindow, relativeTo: id).first?.frame }

    private static func list(_ options: CGWindowListOption, relativeTo id: CGWindowID) -> [WindowInfo] {
        let entries = CGWindowListCopyWindowInfo(options, id) as? [[CFString: Any]] ?? []
        return entries.compactMap { entry in
            guard let id = entry[kCGWindowNumber] as? CGWindowID,
                  let pid = entry[kCGWindowOwnerPID] as? pid_t,
                  let layer = entry[kCGWindowLayer] as? Int,
                  let bounds = entry[kCGWindowBounds] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return WindowInfo(id: id, pid: pid, layer: layer, alpha: entry[kCGWindowAlpha] as? Double ?? 1, frame: frame)
        }
    }
}

/// The capturable windows at one moment.
struct WindowCatalog {
    private(set) var all: [CGWindowID: SCWindow] = [:]
    /// The ones offered to the client.
    private(set) var listed: [RemoteWindow] = []

    /// `floating` windows stay listed while minimized or on another Space. `attached` ones are never listed.
    static func load(floating: Set<CGWindowID>, attached: Set<CGWindowID>) async throws -> WindowCatalog {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        let ownID = ProcessInfo.processInfo.processIdentifier
        let listed = content.windows.filter { window in
            if floating.contains(window.windowID) { return true }
            guard !attached.contains(window.windowID),
                  let app = window.owningApplication, app.processID != ownID, !app.applicationName.isEmpty else { return false }
            return window.isOnScreen && window.windowLayer == 0 && window.frame.width >= 80 && window.frame.height >= 60
        }
        return WindowCatalog(
            all: Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first }),
            listed: listed.map {
                RemoteWindow(id: $0.windowID, app: $0.owningApplication?.applicationName ?? "", title: $0.title ?? "",
                             frame: $0.frame, isOnScreen: $0.isOnScreen)
            }.sorted { ($0.app, $0.title, $0.id) < ($1.app, $1.title, $1.id) })
    }
}
