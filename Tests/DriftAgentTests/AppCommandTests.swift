import AppKit
import DriftCore
import Testing
@testable import DriftAgent

/// What the menu in the Dock strip asks of running apps.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct AppCommandTests {
    private let mac = FakeMac()

    /// "app" has the two windows. "other" isn't running, "secret" runs but isn't in the list.
    private func connect() async throws {
        mac.library = AppLibrary(apps: [InstalledApp(id: "app", name: "App"), InstalledApp(id: "other", name: "Other")])
        mac.running = ["app": 900, "secret": 901]
        mac.menus = [MenuEntry(title: "Apple", children: []),
                     MenuEntry(title: "File", children: [MenuEntry(title: "New", shortcut: "n", shortcutModifiers: NSEvent.ModifierFlags.command.rawValue)])]
        try await mac.connect()
        mac.peer?.send(.requestApps)
        try await eventually { mac.received.contains { if case .apps = $0 { true } else { false } } }
    }

    private var opened: [UInt32] { mac.received.compactMap { if case .windowOpened(let id) = $0 { id } else { nil } } }
    private var failed: [String] { mac.received.compactMap { if case .appFailed(let name, let reason) = $0 { "\(name): \(reason)" } else { nil } } }
    private var noted: [String] { mac.server.activity.events.map(\.text) }

    private func openAnother() {
        mac.windows.append(WindowInfo(id: 7, pid: 901, layer: 0, alpha: 1, frame: CGRect(x: 0, y: 0, width: 200, height: 200), title: "Foreign", isOnScreen: true))
        mac.windows.append(WindowInfo(id: 8, pid: 900, layer: 0, alpha: 1, frame: CGRect(x: 0, y: 0, width: 200, height: 200), title: "Private", isOnScreen: true))
    }

    @Test func aNewWindowIsAnnounced() async throws {
        defer { mac.stop() }
        try await connect()
        mac.onMenuItem = { openAnother() }
        mac.peer?.send(.newWindow(appID: "app"))
        try await eventually { !opened.isEmpty }
        #expect(opened == [8] && failed.isEmpty)
        #expect(mac.asked == ["activate 900", "New [1, 0] 900"])
        #expect(noted.contains("Opened a new window of App") && !noted.contains { $0.contains("Private") })
    }

    @Test func tellsWhyThereIsNoNewWindow() async throws {
        defer { mac.stop() }
        try await connect()
        mac.peer?.send(.newWindow(appID: "app"))
        try await eventually { failed.count == 1 }
        mac.menus = []
        mac.peer?.send(.newWindow(appID: "app"))
        try await eventually { failed.count == 2 }
        mac.peer?.send(.newWindow(appID: "other"))
        try await eventually { failed.count == 3 }
        mac.state.isLocked = true
        mac.peer?.send(.newWindow(appID: "app"))
        try await eventually { failed.count == 4 }
        #expect(failed == ["App: It was asked for a new window, but none came.", "App: It has no command for a new window right now.",
                           "Other: It isn't running any more.", "App: That Mac is locked."])
        #expect(mac.asked.filter { $0.hasPrefix("New") }.count == 1 && opened.isEmpty)
        #expect(!noted.contains { $0.contains("new window") })
    }

    @Test func onlyAppsFromTheListAreAsked() async throws {
        defer { mac.stop() }
        try await connect()
        mac.peer?.send(.newWindow(appID: "secret"))
        mac.peer?.send(.quitRunningApp(appID: "secret"))
        mac.peer?.send(.quitRunningApp(appID: "other"))
        mac.peer?.send(.quitRunningApp(appID: "app"))
        try await eventually { !mac.asked.isEmpty }
        #expect(mac.asked == ["quit 900"] && failed.isEmpty)
        #expect(noted.filter { $0.hasPrefix("Quit") } == ["Quit App"])
    }

    /// Whatever is typed meanwhile goes in after it.
    @Test func waitsItsTurn() async throws {
        defer { mac.stop() }
        try await connect()
        try await mac.float(1)
        mac.control.isStuck = true
        mac.peer?.send(.focus(windowID: 1))
        mac.peer?.send(.newWindow(appID: "app"))
        try await eventually { mac.control.log == ["focus 1"] }
        try await Task.sleep(for: .milliseconds(100))
        #expect(mac.asked.isEmpty)
        mac.control.isStuck = false
        try await eventually { mac.asked.count == 2 }
    }
}
