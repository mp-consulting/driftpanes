import AppKit
import DriftCore
import MPMenuBarKit

@main
enum Main {
    static func main() {
        if let report = UserDefaults.standard.string(forKey: "inputTest") { return InputTest.run(report: URL(filePath: report)) }
        if let report = UserDefaults.standard.string(forKey: "displayTest") { return DisplayTest.run(report: URL(filePath: report)) }
        if let report = UserDefaults.standard.string(forKey: "captureTest") { return CaptureTest.run(report: URL(filePath: report)) }
        if let report = UserDefaults.standard.string(forKey: "soundTest") {
            // Never go on from here, or a second agent would run.
            guard #available(macOS 14.2, *) else { return print("The sound test needs macOS 14.2 or later.") }
            return SoundTest.run(report: URL(filePath: report))
        }
        let delegate = AgentDelegate()
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

/// The menu bar icon and its menu. While other MP Consulting apps run, they share one icon and the same menu opens under that.
final class AgentDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let activity = ActivityLog(file: SecretFile(name: "agent-activity"))
    private lazy var server = AgentServer(activity: activity, system: AgentSystem(registry: AgentRegistry()))
    private lazy var activityWindow = ActivityView.window(for: activity)
    private lazy var settings = SettingsWindow(title: "Driftpanes Agent Settings") { [server] in AgentSettingsView(server: server) }
    private let menu = NSMenu()
    private let quitSignal = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    private lazy var statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private lazy var group = MenuBarGroup(
        member: MenuBarMember(id: Bundle.main.bundleIdentifier ?? "com.mpconsulting.DriftpaneAgent", name: "Driftpanes Agent",
                              symbol: "macwindow", order: 60, actions: [MenuBarAction(id: "settings", title: "Driftpanes Agent Settings…"),
                                                                                 MenuBarAction(id: "quit", title: "Quit Driftpanes Agent")]),
        onOpen: { [weak self] anchor in
            // Not from inside the shared menu's own tracking, and never from a task: until the menu closes, everything else on the
            // main actor would wait for it. A client that opened it from afar could then never close it.
            RunLoop.main.perform { MainActor.assumeIsolated { self?.showMenu(below: anchor) } }
        },
        onAction: { [weak self] action in
            switch action {
            case "settings": Task { @MainActor in self?.showSettings() }
            case "quit": NSApp.terminate(nil)
            default: break
            }
        })

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Otherwise it would be gone at once, without ending its captures.
        signal(SIGTERM, SIG_IGN)
        quitSignal.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        quitSignal.resume()
        NSApp.mainMenu = makeMainMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        group.start()
        syncIcon()
        // So that everyone's is there once they log in. Only the first time, and it can be turned off.
        if server.isNew, Bundle.main.bundleURL.deletingLastPathComponent().lastPathComponent == "Applications" { LoginItem.turnOn() }
        Task { await AgentReplacement.watch() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        server.stop()
        activity.flush()
        WindowStream.waitUntilEnded(seconds: 2)
    }

    private func syncIcon() {
        withObservationTracking { [self] in
            statusItem.button?.image = NSImage(systemSymbolName: server.isConnected ? "macwindow.on.rectangle" : "macwindow",
                                               accessibilityDescription: "Driftpanes Agent")
            statusItem.isVisible = !group.hidesOwnIcon
        } onChange: { [weak self] in
            Task { @MainActor in self?.syncIcon() }
        }
        updateProblem()
    }

    private func updateProblem() {
        group.update(badge: 0, problem: Permissions.canCapture && Permissions.canControl ? nil : "Needs permission")
    }

    // MARK: Menu

    private func showMenu(below anchor: NSRect) {
        menu.popUp(positioning: nil, at: NSPoint(x: anchor.minX, y: anchor.minY - 4), in: nil)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        updateProblem()
        menu.removeAllItems()
        add(server.state)
        menu.addItem(.separator())
        add("Pairing code: \(server.code.formatted)")
        add("Copy Pairing Code", #selector(copyCode))
        menu.addItem(.separator())
        // Only what is missing. The settings show all of it.
        if !Permissions.canCapture { add("Allow Screen Recording…", #selector(allowCapture)) }
        if !Permissions.canControl { add(Permissions.isControlLimited ? "Accessibility Is Limited: Allow Full Access…" : "Allow Accessibility…", #selector(allowControl)) }
        if !Permissions.canReadFolders { add("Allow Desktop, Documents and Downloads…", #selector(allowFolders)) }
        if menu.items.last?.isSeparatorItem == false { menu.addItem(.separator()) }
        add("Activity…", #selector(showActivity))
        add("Settings…", #selector(showSettings)).keyEquivalent = ","
        menu.addItem(.separator())
        add("Quit Driftpanes Agent", #selector(quit))
    }

    /// Without an action it's a line of text.
    @discardableResult
    private func add(_ title: String, _ action: Selector? = nil) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = action != nil
        return item
    }

    /// Never seen, since the agent has no menu bar of its own, but its windows need the shortcuts. ⌘Q isn't one: it would lock out whoever is far away.
    private func makeMainMenu() -> NSMenu {
        let app = NSMenu()
        app.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        app.addItem(withTitle: "Close", action: #selector(NSWindow.performClose), keyEquivalent: "w")
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a")
        let main = NSMenu()
        for menu in [app, edit] { main.addItem(withTitle: menu.title, action: nil, keyEquivalent: "").submenu = menu }
        return main
    }

    @objc private func copyCode() { server.copyCode() }
    @objc private func showSettings() { settings.show() }

    @objc private func showActivity() {
        NSApp.activate()
        activityWindow.makeKeyAndOrderFront(nil)
    }

    @objc private func allowCapture() { Permissions.requestCapture() }
    @objc private func allowControl() { Permissions.requestControl() }
    @objc private func allowFolders() { Task { await Permissions.requestFolders() } }
    @objc private func quit() { NSApp.terminate(nil) }
}
