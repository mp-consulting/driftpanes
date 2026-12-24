import AppKit
import Carbon.HIToolbox
import DriftCore
import MPMenuBarKit
import SwiftUI

/// AppKit runs the app, because the menu bar is rebuilt to show the remote app's menus
/// and SwiftUI would keep putting its own back.
@main
enum ClientApp {
    static func main() {
        if DockIconApp.runIfRequested() { return }
        // Holding a key should repeat it, not open the local accent picker.
        UserDefaults.standard.register(defaults: ["ApplePressAndHoldEnabled": false])
        let delegate = AppDelegate()
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

/// The shortcuts that never go to the remote app. Like ⌃↓ for App Exposé, which macOS keeps for itself, and ⌘Tab.
enum Shortcut {
    static let overview = (key: Character(UnicodeScalar(NSDownArrowFunctionKey)!), modifiers: NSEvent.ModifierFlags([.control, .option]))

    static func isOverview(_ event: NSEvent) -> Bool {
        event.keyCode == 125 && event.modifierFlags.intersection([.control, .option, .command, .shift]) == overview.modifiers
    }

    static let switcher = (key: "\t", modifiers: NSEvent.ModifierFlags([.control, .option]))

    static func isSwitcher(_ event: NSEvent) -> Bool {
        event.keyCode == kVK_Tab && event.modifierFlags.intersection([.control, .option, .command, .shift]) == switcher.modifiers
    }
}

extension NSWindow {
    convenience init(main view: some View) {
        self.init(contentViewController: NSHostingController(rootView: view))
        title = "Driftpanes"
        // The app sidebar goes up to the window's buttons.
        styleMask.insert(.fullSizeContentView)
        // Or macOS draws a strip of its own there, which may not end where the sidebar does. The header's background goes up to the top instead.
        titlebarAppearsTransparent = true
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate, NSMenuItemValidation {
    private let macs: Macs
    private let updater = Updater()
    /// An entry under the icon the other MP Consulting apps share. Without them there's no icon: this app is in the Dock.
    private lazy var group = MenuBarGroup(
        member: MenuBarMember(id: Bundle.main.bundleIdentifier ?? DockIconApp.parentID, name: "Driftpanes",
                              symbol: "macwindow.on.rectangle", order: 50, actions: [MenuBarAction(id: "settings", title: "Driftpanes Settings…"),
                                                                                           MenuBarAction(id: "quit", title: "Quit Driftpanes")]),
        onOpen: { [weak self] _ in
            // Not from inside the shared menu's own tracking.
            Task { @MainActor in
                NSApp.activate()
                self?.showWindowList()
            }
        },
        onAction: { [weak self] action in
            switch action {
            case "settings": Task { @MainActor in self?.showSettings() }
            case "quit": NSApp.terminate(nil)
            default: break
            }
        })
    private(set) lazy var settings = SettingsWindow(title: "Driftpanes Settings", onKey: { [macs] in macs.unfocus() }) { [updater, group, weak self] in
        SettingsView(updater: updater, group: group, checkNow: { self?.checkForUpdates() }, showConnections: { self?.showConnections() })
    }
    private lazy var overview = WindowOverview(macs: macs)
    private lazy var switcher = WindowSwitcher(macs: macs)
    private lazy var switcherKey = HotKey(keyCode: kVK_Tab, modifiers: controlKey | optionKey) { [weak self] in self?.switcher.advance() }
    private lazy var windowSetsMenu = WindowSetsMenu(macs: macs)
    private var launcher: NSPopover?
    private var launcherClosedAt = ContinuousClock.now - .seconds(1)
    private var launcherAnchor: NSWindow?
    private lazy var window: NSWindow = {
        let window = NSWindow(main: MainView(macs: macs, updater: updater) { [weak self] isList in
            // Not while SwiftUI is still laying out, and `window` isn't there yet the first time.
            Task { if let self { self.fit(self.window, toList: isList) } }
        })
        window.isReleasedWhenClosed = false
        window.setContentSize(MainView.connectionsSize)
        window.center()
        window.setFrameAutosaveName("Main")
        // Keeps the place, but the size may be the window list's.
        fit(window, toList: false)
        window.delegate = self
        return window
    }()

    private lazy var activityWindow = ActivityView.window(for: macs.activity)

    init(macs: Macs = Macs(activity: ActivityLog(file: SecretFile(name: "client-activity")),
                           windowSets: WindowSets(file: SecretFile(name: "window-sets")), defaults: .standard)) { self.macs = macs }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task.detached(priority: .background) { CopiedFiles.removeOld(in: FileTransfers.defaultCopiesFolder) }
        let menu = makeMainMenu()
        NSApp.mainMenu = menu
        macs.menus = MenuMirror(mainMenu: menu, keeping: 1)
        macs.dock = DockIcons { [weak macs] key in
            NSApp.activate()
            macs?.activate(key)
        } onQuit: { [weak macs] key in
            macs?.quit(key)
        } onStop: { [weak macs] key in
            macs?.stopMirroring(key)
        }
        macs.onAttention = { [weak self] in self?.showProblem() }
        macs.onShowList = { [weak self] in self?.showWindowList() }
        switcher.start { [weak self] in self?.switcherKey.isOn = $0 }
        // Without a bundle, as with `swift run`, macOS would end the app.
        if Bundle.main.bundleIdentifier != nil {
            macs.notifier = Notifier { [weak self] mac, app, bundleID in
                NSApp.activate()
                if let self, !macs.openNotified(mac: mac, app: app, bundleID: bundleID) { showWindowList() }
            }
        }
        group.start()
        updater.start()
        showWindowList()
        NSApp.activate()
        macs.reconnectAtLaunch()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if macs.target != nil { showLauncher() } else { showWindowList() }
        return false
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Show Window List", action: #selector(showWindowList), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Connections…", action: #selector(showConnections), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Show Whole Screen", action: #selector(showWholeScreen), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Open Screen Sharing", action: #selector(shareScreen), keyEquivalent: "").target = self
        menu.addItem(windowSetsMenu.makeItem())
        return menu
    }

    /// Over the Dock icon that was just clicked. A popover needs a view to point at, so there's a tiny invisible window under the pointer.
    private func showLauncher() {
        if let launcher, launcher.isShown { return launcher.close() }
        // The second click on the Dock icon has just closed it.
        guard ContinuousClock.now - launcherClosedAt > .milliseconds(400) else { return }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? .main else { return showWindowList() }
        let place = DockPlace(pointer: mouse, screen: screen.frame, usable: screen.visibleFrame)
        let anchor = NSPanel(contentRect: CGRect(origin: place.point, size: CGSize(width: 1, height: 1)), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        anchor.isReleasedWhenClosed = false
        anchor.backgroundColor = .clear
        anchor.level = .popUpMenu
        anchor.orderFrontRegardless()
        let popover = NSPopover(launcher: DockLauncherView(
            macs: macs, close: { [weak self] in self?.launcher?.close() }, showWindows: { [weak self] in self?.showWindowList() }))
        popover.delegate = self
        launcher = popover
        launcherAnchor = anchor
        popover.show(relativeTo: anchor.contentView!.bounds, of: anchor.contentView!, preferredEdge: place.edge)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        launcherClosedAt = .now
        launcherAnchor?.close()
        launcherAnchor = nil
        launcher = nil
    }

    /// Also ends the SSH tunnels, which would otherwise outlive the app.
    func applicationWillTerminate(_ notification: Notification) {
        macs.disconnectAll()
        macs.activity.flush()
    }

    func windowDidBecomeKey(_ notification: Notification) { macs.unfocus() }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        macs.isListVisible = window.occlusionState.contains(.visible)
    }

    static let listSizeKey = "windowListSize"
    private var isListShown = false

    /// The connections have one size, the window list the one it had last. The top left corner stays, unless that leads off the screen.
    func fit(_ window: NSWindow, toList isList: Bool) {
        isListShown = false
        defer { isListShown = isList }
        if isList { window.styleMask.insert(.resizable) } else { window.styleMask.remove(.resizable) }
        let saved = UserDefaults.standard.string(forKey: Self.listSizeKey).map(NSSizeFromString) ?? CGSize(width: 860, height: 640)
        // The content goes on under the title bar, which SwiftUI adds to the height.
        let titleBar = window.frame.height - window.contentLayoutRect.height, smallest = MainView.smallestList
        let content = isList ? CGSize(width: max(saved.width, smallest.width), height: max(saved.height, smallest.height + titleBar))
            : CGSize(width: MainView.connectionsSize.width, height: MainView.connectionsSize.height + titleBar)
        var frame = window.frameRect(forContentRect: CGRect(origin: .zero, size: content))
        let usable = (window.screen ?? .main)?.visibleFrame ?? frame
        frame.size = CGSize(width: min(frame.width, usable.width), height: min(frame.height, usable.height))
        frame.origin.x = max(usable.minX, min(window.frame.minX, usable.maxX - frame.width))
        frame.origin.y = min(max(usable.minY, window.frame.maxY - frame.height), usable.maxY - frame.height)
        window.setFrame(frame, display: true)
    }

    func windowDidResize(_ notification: Notification) {
        // SwiftUI may shrink the window for the connections before `fit` hears of it.
        guard isListShown, let window = notification.object as? NSWindow, window.contentRect(forFrameRect: window.frame).width >= MainView.smallestList.width else { return }
        UserDefaults.standard.set(NSStringFromSize(window.contentRect(forFrameRect: window.frame).size), forKey: Self.listSizeKey)
    }

    /// Without taking the keyboard from what the user is typing in, here or in another app.
    private func showProblem() {
        if window.isMiniaturized { window.deminiaturize(nil) } else { window.orderFront(nil) }
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
    }

    @objc private func showWindowList() { window.makeKeyAndOrderFront(nil) }
    @objc private func showConnections() {
        macs.isChoosing = true
        showWindowList()
    }
    @objc private func showActivity() { activityWindow.makeKeyAndOrderFront(nil) }
    @objc private func showSettings() { settings.show() }
    @objc private func checkForUpdates() {
        showWindowList()
        Task { await updater.checkAndTell() }
    }
    @objc private func showOverview() { overview.toggle() }
    @objc private func switchWindow() { switcher.advance() }
    @objc private func showWholeScreen() { macs.target?.showWholeScreen() }
    @objc private func shareScreen() { macs.target?.shareScreen() }
    @objc private func turnOffMicrophone() { macs.active.forEach { $0.usesMicrophone = false } }
    @objc private func stopMirroring() { macs.stopMirroringFocused() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        // Builds without the team's signature can't be replaced safely.
        if item.action == #selector(checkForUpdates) { return updater.isEnabled }
        if item.action == #selector(shareScreen) || item.action == #selector(showOverview) || item.action == #selector(showWholeScreen)
            || item.action == #selector(switchWindow) { return macs.target != nil }
        if item.action == #selector(turnOffMicrophone) { return macs.active.contains(where: \.usesMicrophone) }
        return item.action != #selector(stopMirroring) || macs.hasFocusedWindow
    }

    /// The first menu stays while a remote app's menus are shown. It has the only ways back, since shortcuts go to the remote app.
    func makeMainMenu() -> NSMenu {
        let app = NSMenu()
        app.addItem(withTitle: "About Driftpanes", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Show Window List", action: #selector(showWindowList), keyEquivalent: "").target = self
        app.addItem(withTitle: "Connections…", action: #selector(showConnections), keyEquivalent: "").target = self
        app.addItem(withTitle: "Activity…", action: #selector(showActivity), keyEquivalent: "").target = self
        let overview = app.addItem(withTitle: "Show All Windows of the App", action: #selector(showOverview), keyEquivalent: String(Shortcut.overview.key))
        overview.keyEquivalentModifierMask = Shortcut.overview.modifiers
        overview.target = self
        let switcher = app.addItem(withTitle: "Switch Window…", action: #selector(switchWindow), keyEquivalent: Shortcut.switcher.key)
        switcher.keyEquivalentModifierMask = Shortcut.switcher.modifiers
        switcher.target = self
        app.addItem(withTitle: "Show Whole Screen", action: #selector(showWholeScreen), keyEquivalent: "").target = self
        let share = app.addItem(withTitle: "Open Screen Sharing", action: #selector(shareScreen), keyEquivalent: "s")
        share.keyEquivalentModifierMask = [.command, .shift]
        share.target = self
        app.addItem(windowSetsMenu.makeItem())
        app.addItem(withTitle: "Turn Off Microphone", action: #selector(turnOffMicrophone), keyEquivalent: "").target = self
        app.addItem(withTitle: "Stop Mirroring This Window", action: #selector(stopMirroring), keyEquivalent: "").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Driftpanes", action: #selector(NSApplication.hide), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Driftpanes", action: #selector(NSApplication.terminate), keyEquivalent: "q")

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a")

        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize), keyEquivalent: "m")

        let main = NSMenu()
        for menu in [app, edit, windowMenu] {
            let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
            item.submenu = menu
            main.addItem(item)
        }
        return main
    }
}
