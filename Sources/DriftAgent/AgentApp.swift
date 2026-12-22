import AppKit
import DriftCore
import MPMenuBarKit

@main
enum Main {
    static func main() {
        if let report = UserDefaults.standard.string(forKey: "inputTest") { return InputTest.run(report: URL(filePath: report)) }
        let delegate = AgentDelegate()
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

/// The menu bar icon and its menu. While other MP Consulting apps run, they share one icon and the same menu opens under that.
final class AgentDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let server = AgentServer()
    private let menu = NSMenu()
    private let quitSignal = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    private lazy var statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private lazy var group = MenuBarGroup(
        member: MenuBarMember(id: Bundle.main.bundleIdentifier ?? "com.mpconsulting.DriftpaneAgent", name: "Driftpanes Agent",
                              symbol: "macwindow", order: 60, actions: [MenuBarAction(id: "quit", title: "Quit Driftpanes Agent")]),
        onOpen: { [weak self] anchor in
            // Not from inside the shared menu's own tracking.
            Task { @MainActor in self?.showMenu(below: anchor) }
        },
        onAction: { action in if action == "quit" { NSApp.terminate(nil) } })

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Otherwise it would be gone at once, without ending its captures.
        signal(SIGTERM, SIG_IGN)
        quitSignal.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        quitSignal.resume()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        group.start()
        syncIcon()
    }

    func applicationWillTerminate(_ notification: Notification) {
        server.endSession()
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
        add("New Pairing Code", #selector(resetCode))
        add("Port: \(String(server.port))…", #selector(askForPort))
        menu.addItem(.separator())
        if Permissions.canCapture { add("Screen Recording: allowed") } else { add("Allow Screen Recording…", #selector(allowCapture)) }
        if Permissions.canControl {
            add("Accessibility: full access")
        } else {
            add(Permissions.isControlLimited ? "Accessibility Is Limited: Allow Full Access…" : "Allow Accessibility…", #selector(allowControl))
        }
        if Permissions.canReadFolders {
            add("Desktop, Documents and Downloads: allowed")
        } else {
            add("Allow Desktop, Documents and Downloads…", #selector(allowFolders))
        }
        menu.addItem(.separator())
        add(LoginItem.title, #selector(toggleLogin)).state = LoginItem.state
        add("Share One Icon with MP Consulting Apps", #selector(toggleGroup)).state = group.isEnabled ? .on : .off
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

    @objc private func copyCode() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(server.code.formatted, forType: .string)
    }

    @objc private func resetCode() { server.resetCode() }
    @objc private func allowCapture() { Permissions.requestCapture() }
    @objc private func allowControl() { Permissions.requestControl() }
    @objc private func allowFolders() { Task { await Permissions.requestFolders() } }
    @objc private func toggleLogin() { LoginItem.toggle() }
    @objc private func toggleGroup() { group.isEnabled.toggle() }
    @objc private func quit() { NSApp.terminate(nil) }

    /// An alert, because a menu can't hold a text field and one number doesn't need a settings window.
    @objc private func askForPort() {
        let field = NSTextField(string: String(server.port))
        field.placeholderString = String(Service.defaultPort)
        field.frame = NSRect(x: 0, y: 0, width: 120, height: 24)
        let alert = NSAlert()
        alert.messageText = "Port to listen on"
        alert.informativeText = "From 1024 to 65535. Connections by address or SSH need the same port on the other Mac. Macs on the local network find it themselves."
        alert.accessoryView = field
        alert.addButton(withTitle: "Change")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate()
        while alert.runModal() == .alertFirstButtonReturn {
            if let port = Service.listeningPort(from: field.stringValue) { return server.setPort(port) }
            NSSound.beep()
        }
    }
}
