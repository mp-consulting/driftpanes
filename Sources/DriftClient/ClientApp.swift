import AppKit
import SwiftUI

/// AppKit runs the app, because the menu bar is rebuilt to show the remote app's menus
/// and SwiftUI would keep putting its own back.
@main
enum ClientApp {
    static func main() {
        // Holding a key should repeat it, not open the local accent picker.
        UserDefaults.standard.register(defaults: ["ApplePressAndHoldEnabled": false])
        let delegate = AppDelegate()
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private let model = ClientModel()
    private lazy var window: NSWindow = {
        let window = NSWindow(contentViewController: NSHostingController(rootView: MainView(model: model)))
        window.title = "Driftpane"
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 420, height: 520))
        window.center()
        window.setFrameAutosaveName("Main")
        window.delegate = self
        return window
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = makeMainMenu()
        NSApp.mainMenu = menu
        model.menus = MenuMirror(mainMenu: menu, keeping: 1)
        showWindowList()
        NSApp.activate()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { showWindowList() }
        return true
    }

    /// Also ends the SSH tunnel, which would otherwise outlive the app.
    func applicationWillTerminate(_ notification: Notification) { model.disconnect() }

    func windowDidBecomeKey(_ notification: Notification) { model.unfocus() }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        model.isListVisible = window.occlusionState.contains(.visible)
    }

    @objc private func showWindowList() { window.makeKeyAndOrderFront(nil) }
    @objc private func stopMirroring() { model.stopMirroringFocused() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action != #selector(stopMirroring) || model.hasFocusedWindow
    }

    /// The first menu stays while a remote app's menus are shown. It has the only ways back, since shortcuts go to the remote app.
    private func makeMainMenu() -> NSMenu {
        let app = NSMenu()
        app.addItem(withTitle: "About Driftpane", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Show Window List", action: #selector(showWindowList), keyEquivalent: "").target = self
        app.addItem(withTitle: "Stop Mirroring This Window", action: #selector(stopMirroring), keyEquivalent: "").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Driftpane", action: #selector(NSApplication.hide), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Driftpane", action: #selector(NSApplication.terminate), keyEquivalent: "q")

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
