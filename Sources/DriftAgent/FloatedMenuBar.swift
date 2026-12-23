import AppKit
import ApplicationServices
import DriftCore

/// This Mac's menu bar, while the client shows it: where its icons are, and what opened from them. Input reaches nothing else.
final class FloatedMenuBar {
    private let peer: PeerConnection
    private let system: AgentSystem
    private let windows: FloatedWindows
    private(set) var isOpen = false
    /// By app. `nil` until they were looked for.
    private var icons: [pid_t: [CGRect]]?
    private var search: Task<Void, Never>?
    private var openedAt = ContinuousClock.now
    private var bar: CGRect?
    /// What the client was told last. The outer one is for nothing yet.
    private var sent: CGSize??
    private var nextStart = ContinuousClock.now

    /// Where the pointer last was in the bar, and which end that is.
    private var last: (id: CGWindowID, point: CGPoint, at: ContinuousClock.Instant)?
    /// Where it was pressed. A second click there closes a panel, and one on the icon beside it could do anything.
    private var pressed: (id: CGWindowID, position: CGPoint)?
    /// On screen before the last press, so not opened by it.
    private var known: Set<CGWindowID> = []
    /// When something was last chosen from an open menu. What comes of it can be any app's, and anywhere.
    private var chosenAt: ContinuousClock.Instant?
    /// What opened elsewhere on this screen, and how far it's moved to hang from the bar on the client.
    private var shifts: [CGWindowID: CGVector] = [:]
    /// Those of them whose rim isn't known yet. Without it they hang closer to the bar.
    private var unmeasured: Set<CGWindowID> = []

    init(peer: PeerConnection, system: AgentSystem, windows: FloatedWindows) {
        self.peer = peer
        self.system = system
        self.windows = windows
        windows.onMenuBarStopped = { [weak self] in self?.nextStart = .now + .seconds(5) }
    }

    func open() {
        guard !isOpen else { return }
        (isOpen, sent, openedAt) = (true, nil, .now)
        // Asking every app takes seconds, so usually only those with icons are asked where these are now.
        search = Task { [weak self, system] in
            var round = 0
            while !Task.isCancelled {
                let known = self?.icons.map { Array($0.keys) }
                let isFull = round % 15 == 0 || known?.isEmpty != false
                let found = await system.menuBarIcons(isFull ? nil : known)
                guard !Task.isCancelled, let self else { return }
                icons = found
                round += 1
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func close() {
        isOpen = false
        search?.cancel()
        windows.stop(RemoteWindow.menuBarID)
        (windows.menuBarAreas, bar, last, pressed, chosenAt, shifts) = ([:], nil, nil, nil, nil, [:])
    }

    /// Follows the bar, and starts its video once it's found.
    func look(at onScreen: [WindowInfo]) async {
        guard isOpen, let display = windows.catalog.displays.first?.frame else { return }
        // On a Mac with many apps that don't answer, a guess is better than nothing.
        guard let icons = icons ?? (openedAt.duration(to: .now) > .seconds(3) ? [:] : nil) else { return }
        bar = onScreen.first { $0.alpha > 0 && MenuBarRules.isBar(layer: $0.layer, frame: $0.frame, on: display) }?.frame
        let area = bar.map { MenuBarRules.icons(icons.values.flatMap(\.self), in: $0) }
        windows.menuBarAreas = if let bar, let area { [RemoteWindow.menuBarID: area, RemoteWindow.appleMenuID: MenuBarRules.appleMenu(in: bar)] } else { [:] }
        if sent != .some(area?.size) {
            sent = .some(area?.size)
            peer.send(.menuBar(icons: area?.size))
        }
        guard let area else { return }
        if windows.isStreaming(RemoteWindow.menuBarID) {
            await windows.aim(RemoteWindow.menuBarID, at: area)
        } else if ContinuousClock.now >= nextStart {
            await windows.start(RemoteWindow.menuBarID)
        }
    }

    // MARK: What opens from it

    private var shown: [Popup] { windows.popups.filter { RemoteWindow.isMenuBar($0.parentID) } }

    func popups(in onScreen: [WindowInfo]) -> [Popup] {
        guard isOpen, let bar, let last else { return [] }
        let open = Dictionary(shown.map { ($0.id, $0.parentID) }, uniquingKeysWith: { first, _ in first })
        // An app may use the same window again.
        known.formIntersection(onScreen.map(\.id))
        shifts = shifts.filter { open[$0.key] != nil }
        unmeasured.formIntersection(shifts.keys)
        let owners = Dictionary(grouping: onScreen.filter { open[$0.id] != nil }, by: \.pid)
        return onScreen.compactMap { window in
            guard window.alpha > 0, window.frame.width >= 4, window.frame.height >= 4, MenuBarRules.isMenuLayer(window.layer) else { return nil }
            if open[window.id] == nil {
                guard !known.contains(window.id), !MenuBarRules.isBar(layer: window.layer, frame: window.frame, on: bar),
                      let shift = shift(for: window, of: owners[window.pid] ?? [], bar: bar, last: last) else { return nil }
                shifts[window.id] = shift == .zero ? nil : shift
            }
            let rim = windows.rims[window.id] ?? 0
            if rim > 0, unmeasured.remove(window.id) != nil { shifts[window.id]?.dy -= rim }
            let parentID = open[window.id] ?? last.id
            guard let area = windows.menuBarAreas[parentID] else { return nil }
            let shift = shifts[window.id] ?? .zero
            return Popup(id: window.id, parentID: parentID, frame: window.frame,
                         offset: CGPoint(x: window.frame.minX - area.minX + shift.dx, y: window.frame.minY - area.minY + shift.dy), isMenu: window.layer == 101,
                         margin: window.margin > 0 ? window.margin : rim)
        }
    }

    /// `nil` for what has nothing to do with the bar. `owners` are open windows of the same app.
    private func shift(for window: WindowInfo, of owners: [WindowInfo], bar: CGRect, last: (id: CGWindowID, point: CGPoint, at: ContinuousClock.Instant)) -> CGVector? {
        // What an app shows under its panel is no menu of it.
        if let lowest = owners.map(\.layer).min(), window.layer < lowest { return nil }
        if let owner = owners.first(where: { $0.visibleFrame.insetBy(dx: -12, dy: -12).intersects(window.visibleFrame) }) { return shifts[owner.id] ?? .zero }
        let isRecent = isChoiceRecent || last.at.duration(to: .now) < .seconds(3)
        if isRecent, MenuBarRules.hangs(window.visibleFrame, from: bar, at: last.point.x) { return .zero }
        // Chosen from a menu, it may open in the middle of the screen.
        if isChoiceRecent, WindowRules.isListable(window.visibleFrame.size), window.frame.width < bar.width {
            if window.margin == 0 { unmeasured.insert(window.id) }
            return MenuBarRules.shift(of: window.visibleFrame, to: bar, at: last.point.x)
        }
        return owners.first.map { shifts[$0.id] ?? .zero }
    }

    private var isChoiceRecent: Bool { chosenAt.map { $0.duration(to: .now) < .seconds(3) } ?? false }

    /// Ordinary windows that came of the last choice, such as an app's settings.
    func opened(in onScreen: [WindowInfo]) -> [CGWindowID] {
        guard isOpen, isChoiceRecent else { return [] }
        let new = onScreen.filter { $0.layer == 0 && $0.alpha > 0 && WindowRules.isListable($0.frame.size) && !known.contains($0.id) }.map(\.id)
        known.formUnion(new)
        return new
    }

    /// The button comes up over an open menu, which may choose something. Comes before that reaches the app.
    func released(over id: CGWindowID) { if shown.contains(where: { $0.id == id && $0.isMenu }) { chose() } }

    /// So does Return.
    func pressed(_ input: KeyInput) { if [36, 49, 76].contains(input.keyCode), shown.contains(where: \.isMenu) { chose() } }

    private func chose() {
        known = Set(system.onScreen().map(\.id)).subtracting(shown.map(\.id))
        chosenAt = .now
    }

    /// `nil` if the bar isn't there.
    func prepare(_ input: MouseInput) async -> MouseInput? {
        let onScreen = input.phase == .down ? system.onScreen() : nil
        if let onScreen { await look(at: onScreen) }
        guard let area = windows.menuBarAreas[input.windowID], windows.isStreaming(RemoteWindow.menuBarID) else { return nil }
        var input = input
        input.position = MenuBarRules.limited(input.position, in: area, open: shown.map(\.visibleFrame))
        let point = PointerMapper.point(input.position, in: area)
        if let onScreen { known = Set(onScreen.map(\.id)).subtracting(shown.map(\.id)) }
        // While a menu is open, moving on to the next icon opens that one's.
        if onScreen != nil || !shown.isEmpty, area.contains(point) {
            last = (input.windowID, point, .now)
            if onScreen != nil { (pressed, chosenAt) = ((input.windowID, input.position), nil) }
        }
        if input.phase == .up, let menu = shown.first(where: { $0.visibleFrame.contains(point) }) { released(over: menu.id) }
        return input
    }

    /// Without an open menu, keys would go to whatever app is in front there.
    var takesKeys: Bool {
        shown.contains { popup in popup.isMenu || windows.pid(of: popup.id).map { $0 == system.frontmostApp() } == true }
    }

    /// Like a click elsewhere, which can't be passed on: it would reach something.
    func closeMenus(with control: any InputControl) async {
        guard let pressed, let target = windows.target(pressed.id) else { return }
        let isMenu = shown.contains(where: \.isMenu)
        guard !shown.isEmpty else { return }
        // Its icon would open the menu again that it was chosen from.
        let isElsewhere = shown.contains { shifts[$0.id] != nil }
        if isMenu || isElsewhere {
            guard takesKeys else { return }
            for isDown in [true, false] {
                await control.handle(KeyInput(windowID: pressed.id, keyCode: 53, isDown: isDown, modifiers: 0), in: target)
            }
        } else {
            // Panels close with a second click on their icon.
            for phase in [MouseInput.Phase.down, .up] {
                _ = await control.handle(MouseInput(windowID: pressed.id, phase: phase, button: 0, position: pressed.position, clickCount: 1, modifiers: 0), in: target)
            }
        }
    }
}

/// Finds the icons through Accessibility: in the window server's list there is only the whole bar.
nonisolated enum MenuBarIcons {
    /// Of these apps, or of all.
    @concurrent
    static func frames(of pids: [pid_t]?) async -> [pid_t: [CGRect]] {
        guard AXIsProcessTrusted() else { return [:] }
        let pids = pids ?? NSWorkspace.shared.runningApplications.map(\.processIdentifier)
        let lanes = 4
        return await withTaskGroup(of: [pid_t: [CGRect]].self) { group in
            for lane in 0..<lanes {
                group.addTask {
                    var found: [pid_t: [CGRect]] = [:]
                    for pid in stride(from: lane, to: pids.count, by: lanes).map({ pids[$0] }) where !Task.isCancelled {
                        let app = AXUIElementCreateApplication(pid)
                        AXUIElementSetMessagingTimeout(app, 0.2)
                        guard let bar = Accessibility.value(kAXExtrasMenuBarAttribute, of: app), CFGetTypeID(bar) == AXUIElementGetTypeID() else { continue }
                        // Only the app's own element has the short timeout otherwise.
                        AXUIElementSetMessagingTimeout(bar as! AXUIElement, 0.2)
                        let frames = Accessibility.elements(kAXChildrenAttribute, of: bar as! AXUIElement).compactMap { icon in
                            AXUIElementSetMessagingTimeout(icon, 0.2)
                            return Accessibility.frame(of: icon)
                        }
                        if !frames.isEmpty { found[pid] = frames }
                    }
                    return found
                }
            }
            return await group.reduce(into: [:]) { $0.merge($1) { first, _ in first } }
        }
    }
}
