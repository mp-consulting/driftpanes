import CoreGraphics
import DriftCore

/// Finds the menus, sheets and alerts of floating windows, and new windows of their apps.
final class PopupTracker {
    private let peer: PeerConnection
    private let system: AgentSystem
    private let windows: FloatedWindows
    /// Layer 0 windows already checked for being a sheet.
    private var sheetChecks: [CGWindowID: Bool] = [:]
    /// Windows the client must not be told have just opened.
    private var oldWindows: Set<CGWindowID> = []
    /// Apps that turned up on screen after the last listing. Asked about once each.
    private var seenApps: Set<pid_t> = []

    init(peer: PeerConnection, system: AgentSystem, windows: FloatedWindows) {
        self.peer = peer
        self.system = system
        self.windows = windows
        windows.onNewApp = { [weak self, weak windows] pid in
            guard let self, let windows else { return }
            oldWindows.formUnion(windows.catalog.all.values.filter { $0.pid == pid }.map(\.id))
        }
    }

    /// Known sheets. They are part of another window, so they aren't listed.
    var sheets: Set<CGWindowID> { Set(sheetChecks.filter(\.value).keys) }

    /// Returns the windows that have just opened, and whether an app turned up that wasn't there before.
    /// `menuBar` has what opened from there. An app can have a window and an icon.
    func track(_ onScreen: [WindowInfo], focused: CGWindowID?, menuBar: [Popup] = []) async -> (opened: [CGWindowID], hasNewApp: Bool) {
        let taken = Set(menuBar.map(\.id))
        var (found, opened) = look(at: onScreen.filter { !taken.contains($0.id) }, focused: focused)
        found = (found + menuBar).sorted { $0.id < $1.id }
        if found != windows.popups { await show(found) }
        return (opened, onScreen.contains { seenApps.insert($0.pid).inserted })
    }

    private func look(at onScreen: [WindowInfo], focused: CGWindowID?) -> (found: [Popup], opened: [CGWindowID]) {
        let frames = Dictionary(onScreen.map { ($0.id, $0.visibleFrame) }, uniquingKeysWith: { first, _ in first })
        let floating = windows.floating
        let owners = Dictionary(grouping: floating.filter { frames[$0] != nil }) { windows.pid(of: $0) ?? 0 }

        var found: [Popup] = []
        var opened: [CGWindowID] = []
        for window in onScreen where window.alpha > 0 && !floating.contains(window.id) && window.frame.width >= 4 && window.frame.height >= 4 {
            guard let parents = owners[window.pid] else { continue }
            if window.layer == 0 {
                if parents.contains(where: { frames[$0].map { WindowRules.isOverlay(window.frame, on: $0) } ?? false }) { continue }
                if sheetChecks[window.id] == nil {
                    sheetChecks[window.id] = system.isSheet(window)
                    if sheetChecks[window.id] == false, oldWindows.insert(window.id).inserted { opened.append(window.id) }
                }
                guard sheetChecks[window.id] == true else { continue }
            } else if !WindowRules.isPopupLayer(window.layer) {
                continue
            }
            let parent = focused.flatMap { parents.contains($0) ? $0 : nil } ?? parents[0]
            // A pop-up keeps the parent it opened from, even if focus moves on.
            let known = windows.popups.first { $0.id == window.id && parents.contains($0.parentID) }
            let parentID = known?.parentID ?? parent
            guard let parentFrame = frames[parentID] else { continue }
            let isCut = window.margin > 0 && windows.attachingApps.contains(window.pid) && windows.catalog.displays.contains { $0.frame.contains(window.visibleFrame) }
            windows.cutMenus[window.id] = isCut ? window.margin : nil
            let frame = isCut ? window.visibleFrame : window.frame
            found.append(Popup(id: window.id, parentID: parentID, frame: frame,
                               offset: CGPoint(x: frame.minX - parentFrame.minX, y: frame.minY - parentFrame.minY),
                               isMenu: window.layer == Int(CGWindowLevelForKey(.popUpMenuWindow)), margin: isCut ? 0 : window.margin > 0 ? window.margin : windows.rims[window.id] ?? 0))
        }
        sheetChecks = sheetChecks.filter { frames[$0.key] != nil }
        return (found, opened)
    }

    private func show(_ found: [Popup]) async {
        let old = Dictionary(windows.popups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        windows.popups = found
        windows.sheets = sheets
        peer.send(.popups(found))
        for id in old.keys where !found.contains(where: { $0.id == id }) { windows.stop(id) }
        for popup in found {
            if let previous = old[popup.id] {
                if previous.frame != popup.frame { await windows.aim(popup.id, at: popup.frame) }
            } else {
                await windows.start(popup.id, isPopup: true)
            }
        }
    }
}
