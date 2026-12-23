import AppKit
import DriftCore
import SwiftUI
import Testing
@testable import DriftClient

/// Two Macs with the same window IDs and app names, as real ones may have. The real shortcut is never registered.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct SwitcherTests {
    private let one = FakeAgent(), other = FakeAgent()
    private let macs: Macs

    init() {
        let pasteboard = NSPasteboard.withUniqueName()
        macs = Macs(store: ConnectionStore(file: temporaryFile())) { Clipboard(pasteboard: pasteboard) }
    }

    private func finish() {
        macs.disconnectAll()
        one.stop()
        other.stop()
    }

    private func window(_ id: UInt32, _ app: String, _ title: String) -> RemoteWindow {
        RemoteWindow(id: id, app: app, title: title, frame: CGRect(x: 0, y: 0, width: 300, height: 200))
    }

    private func connect(_ agent: FakeAgent, _ name: String, windows: [RemoteWindow]) async throws -> ClientModel {
        _ = NSApplication.shared
        let port = try await agent.start()
        let connection = SavedConnection(name: name, route: .address(host: "127.0.0.1", port: port.rawValue), code: agent.code.formatted, color: macs.store.unusedColor)
        macs.store.save(connection)
        macs.connect(to: connection)
        let model = try #require(macs.session(for: connection))
        try await eventually { agent.peer != nil && model.isConnected }
        agent.peer?.send(.windows(windows))
        try await eventually { model.windows == windows }
        return model
    }

    private func focus(_ model: ClientModel, _ id: UInt32) { model.controllers[id]?.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification)) }
    private func id(_ model: ClientModel, _ window: UInt32) throws -> Macs.WindowID { Macs.WindowID(mac: try #require(model.id), window: window) }
    private func titles(_ list: SwitcherList) -> [String] { list.rows.map { "\($0.searched.title)/\($0.searched.app)/\($0.searched.mac)" } }
    private func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                      characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    @Test func listsBothMacsByLastUse() async throws {
        defer { finish() }
        let first = try await connect(one, "One", windows: [window(1, "Safari", "Home"), window(2, "Notes", "List")])
        let second = try await connect(other, "Other", windows: [window(1, "Safari", "Home"), window(2, "Mail", "Inbox"), window(RemoteWindow.screenID(0), "Whole Screen", "Display")])
        for (model, id) in [(first, UInt32(1)), (second, 1), (second, 2)] { model.setFloating(try #require(model.windows.first { $0.id == id }), true) }
        // Opening one may have given it the keyboard already. This is the order that counts.
        focus(first, 1)
        focus(second, 2)
        focus(second, 1)
        let list = SwitcherList(macs: macs, front: try id(second, 1))
        #expect(titles(list) == ["Home/Safari/Other", "Inbox/Mail/Other", "Home/Safari/One", "List/Notes/One", "Display/Whole Screen/Other"])
        #expect(Set(list.rows.map(\.id)).count == 5)
        #expect(list.selectedRow?.id == .window(try id(second, 2)))
        list.move(1)
        #expect(list.selectedRow?.id == .window(try id(first, 1)))
        list.move(-3)
        #expect(list.selectedRow?.id == .window(try id(second, RemoteWindow.screenID(0))))
        list.move(1)
        #expect(list.selectedRow?.id == .window(try id(second, 1)))
        // From another app, the last one used is what to go back to.
        #expect(SwitcherList(macs: macs, front: nil).selectedRow?.id == .window(try id(second, 1)))
        list.query = "one home"
        #expect(list.rows.map(\.id) == [.window(try id(first, 1))])
        // Its windows go, and the order of the others stays.
        second.disconnect()
        list.query = ""
        #expect(titles(list) == ["Home/Safari/One", "List/Notes/One"] && !list.hasSeveralMacs)
    }

    @Test func aSearchAlsoFindsAppsWithoutAWindow() async throws {
        defer { finish() }
        let first = try await connect(one, "One", windows: [window(1, "Notes", "Calls to make")]), second = try await connect(other, "Other", windows: [])
        let list = SwitcherList(macs: macs, front: nil)
        #expect(!one.received.contains(.requestApps))
        list.query = "c"
        try await eventually { one.received.contains(.requestApps) && other.received.contains(.requestApps) }
        one.peer?.send(.apps([InstalledApp(id: "notes", name: "Notes"), InstalledApp(id: "cal", name: "Calendar")]))
        other.peer?.send(.apps([InstalledApp(id: "notes", name: "Notes"), InstalledApp(id: "cal", name: "Calendar")]))
        try await eventually { first.apps.count == 2 && second.apps.count == 2 }
        list.query = "cal"
        #expect(titles(list) == ["Calls to make/Notes/One", "/Calendar/One", "/Calendar/Other"])
        list.query = "notes"
        // Open on one Mac, not on the other.
        #expect(titles(list) == ["Calls to make/Notes/One", "/Notes/Other"])
        focus(first, 1)
        first.setFloating(first.windows[0], true)
        macs.saveWindows(as: "Calls")
        list.query = "cal"
        #expect(titles(list).contains("Calls//"))
        list.query = "one"
        // Sets belong to no Mac.
        #expect(!titles(list).contains("Calls//"))
        list.query = "other cal"
        #expect(titles(list) == ["/Calendar/Other"])
        list.selectedRow?.open()
        try await eventually { other.received.contains(.openApp(id: "cal")) }
        #expect(!one.received.contains(.openApp(id: "cal")))
        other.peer?.send(.status(AgentStatus(name: "Other", canCapture: true, canControl: true, isLocked: true)))
        try await eventually { second.lock != nil }
        #expect(list.rows.isEmpty)
    }

    @Test func theShortcutIsOnWhileAMacIsConnected() async throws {
        defer { finish() }
        let switcher = WindowSwitcher(macs: macs)
        var isOn = [Bool]()
        switcher.start { isOn.append($0) }
        #expect(isOn == [false])
        let first = try await connect(one, "One", windows: [window(1, "Notes", "List")]), second = try await connect(other, "Other", windows: [])
        #expect(isOn.last == true)
        first.disconnect()
        #expect(isOn.last == true)
        switcher.advance()
        #expect(switcher.panel != nil)
        second.disconnect()
        #expect(isOn.last == false && switcher.panel == nil)
    }

    @Test func thePanelTakesTheKeysAndOpensOne() async throws {
        defer { finish() }
        let model = try await connect(one, "One", windows: [window(1, "Notes", "List"), window(2, "Notes", "Plan"), window(3, "Mail", "Inbox")])
        let switcher = WindowSwitcher(macs: macs)
        switcher.advance()
        let panel = try #require(switcher.panel), list = try #require(switcher.list)
        #expect(panel.isVisible && panel.styleMask.contains(.nonactivatingPanel) && panel.canBecomeKey)
        let order = list.rows.map(\.id)
        func selected() -> Int? { list.selectedRow.flatMap { row in order.firstIndex(of: row.id) } }
        panel.sendEvent(try key(125, "\u{F701}"))
        #expect(selected() == 1)
        // The shortcut again, and with its modifiers still down.
        switcher.advance()
        #expect(selected() == 2 && switcher.panel === panel)
        #expect(panel.performKeyEquivalent(with: try key(126, "\u{F700}", [.control, .option])) && selected() == 1)
        // Never reaches the remote app's menus.
        #expect(panel.performKeyEquivalent(with: try key(13, "w", .command)) && switcher.panel === panel)
        panel.sendEvent(try key(53, "\u{1B}"))
        #expect(switcher.panel == nil && !panel.isVisible && model.floating.isEmpty)
        switcher.advance()
        switcher.list?.query = "plan"
        switcher.panel?.sendEvent(try key(36, "\r"))
        #expect(switcher.panel == nil && model.floating == [2])
    }

    @Test func theSearchFieldHasTheKeyboardAtOnce() async throws {
        defer { finish() }
        _ = try await connect(one, "One", windows: [window(1, "Notes", "List")])
        let switcher = WindowSwitcher(macs: macs)
        switcher.advance()
        let panel = try #require(switcher.panel)
        try await eventually { panel.firstResponder is NSTextView }
        panel.sendEvent(try key(53, "\u{1B}"))
    }

    @Test func theMenuItemNeedsAMacAndRemoteWindowsLeaveTheShortcutAlone() async throws {
        defer { finish() }
        let delegate = AppDelegate(macs: macs)
        let item = try #require(delegate.makeMainMenu().items.first?.submenu?.items.first { $0.title == "Switch Window…" })
        #expect(item.keyEquivalent == "\t" && item.keyEquivalentModifierMask == [.control, .option] && !delegate.validateMenuItem(item))
        let model = try await connect(one, "One", windows: [window(1, "Notes", "List")])
        #expect(delegate.validateMenuItem(item))
        model.toggle(model.windows[0])
        let view = try #require(model.controllers[1]?.window.contentView)
        #expect(!view.performKeyEquivalent(with: try key(48, "\t", [.control, .option])))
        #expect(view.performKeyEquivalent(with: try key(48, "\t", .control)))
    }

    /// Pictures to look at: `DRIFTPANES_SCREENSHOTS=<folder> swift test --filter looksRight`. The material behind it is the window server's, so a plain color stands in.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DRIFTPANES_SCREENSHOTS"] != nil))
    func looksRight() async throws {
        defer { finish() }
        let folder = URL(filePath: ProcessInfo.processInfo.environment["DRIFTPANES_SCREENSHOTS"] ?? ".")
        func icon(_ path: String) throws -> Data {
            let icon = NSWorkspace.shared.icon(forFile: URL(filePath: path).resolvingSymlinksInPath().path)
            let image = NSImage(size: CGSize(width: 64, height: 64), flipped: false) { icon.draw(in: $0); return true }
            return try #require(image.tiffRepresentation)
        }
        let studio = [window(RemoteWindow.screenID(0), "Whole Screen", "Studio Display"), window(1, "Notes", "Trip to Lisbon"), window(2, "Safari", "Apple Developer Documentation: a title that goes on for much longer than there is room for in one line"),
                      window(3, "Terminal", "build — zsh")]
        let first = try await connect(one, "Studio Mac", windows: studio)
        let second = try await connect(other, "Build Server", windows: [window(1, "Terminal", "logs"), window(2, "Notes", "")])
        for agent in [one, other] {
            for (app, path) in [("Notes", "/System/Applications/Notes.app"), ("Safari", "/Applications/Safari.app"), ("Terminal", "/System/Applications/Utilities/Terminal.app")] {
                agent.peer?.send(.appIcon(app: app, png: try icon(path)))
            }
            agent.peer?.send(.apps([InstalledApp(id: "todo", name: "Reminders"), InstalledApp(id: "tv", name: "TV")]))
            agent.peer?.send(.launcherIcon(appID: "todo", png: try icon("/System/Applications/Reminders.app")))
        }
        other.peer?.send(.status(AgentStatus(name: "Build Server", canCapture: true, canControl: true, isLocked: true)))
        try await eventually { first.icons.count == 3 && second.icons.count == 3 && first.appIcons.count == 1 && second.lock != nil }
        first.setFloating(studio[1], true)
        first.setFloating(studio[2], true)
        focus(first, 1)
        focus(first, 2)
        let list = SwitcherList(macs: macs, front: try id(first, 2))
        func draw(_ name: String) async throws {
            for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
                let size = CGSize(width: SwitcherView.width, height: SwitcherView.height(rows: 6))
                let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: appearance)
                let view = NSHostingView(rootView: SwitcherView(list: list) { _ in }.background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 16, style: .continuous)))
                window.contentView = view
                window.orderFrontRegardless()
                defer { window.close() }
                try await Task.sleep(for: .milliseconds(700))
                let picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                window.effectiveAppearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: picture) }
                try #require(picture.representation(using: .png, properties: [:])).write(to: folder.appending(path: "\(name)\(suffix).png"))
            }
        }
        try await draw("switcher")
        list.query = "re"
        try await draw("switcher-search")
        list.query = "zzz"
        try await draw("switcher-empty")
    }
}
