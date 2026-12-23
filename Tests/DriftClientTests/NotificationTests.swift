import AppKit
import DriftCore
import Testing
@testable import DriftClient

private final class FakeNotifier: Notifying {
    var isAllowed = true
    var questions = 0
    var posted: [LocalNotification] = []

    func askPermission() async -> Bool {
        questions += 1
        return isAllowed
    }
    func post(_ notification: LocalNotification) { posted.append(notification) }
}

@Suite(.serialized, .timeLimit(.minutes(1)))
struct NotificationTests {
    private let agent = FakeAgent()
    private let notifier = FakeNotifier()
    private let macs: Macs
    private let editor = RemoteWindow(id: 1, app: "Editor", title: "Notes", frame: CGRect(x: 50, y: 60, width: 400, height: 300))
    private let hello = RemoteNotification(app: "Editor", bundleID: "editor", title: "Hello", subtitle: "Sub", body: "Text")

    init() {
        let pasteboard = NSPasteboard.withUniqueName()
        macs = Macs(store: ConnectionStore(file: temporaryFile())) { Clipboard(pasteboard: pasteboard) }
        macs.notifier = notifier
    }

    private func finish() {
        macs.disconnectAll()
        agent.stop()
    }

    private func connect(showsNotifications: Bool? = nil) async throws -> ClientModel {
        _ = NSApplication.shared
        let port = try await agent.start()
        var connection = SavedConnection(name: "Fake", route: .address(host: "127.0.0.1", port: port.rawValue), code: agent.code.formatted)
        connection.showsNotifications = showsNotifications
        macs.store.save(connection)
        macs.connect(to: connection)
        let model = try #require(macs.session(for: connection))
        try await eventually { agent.peer != nil && model.isConnected }
        agent.peer?.send(.windows([editor]))
        try await eventually { model.windows == [editor] }
        return model
    }

    private func watches() -> [Bool] { agent.received.compactMap { if case .watchNotifications(let isOn) = $0 { isOn } else { nil } } }

    @Test func areOffUntilAskedForAndAllowed() async throws {
        defer { finish() }
        let model = try await connect()
        agent.peer?.send(.notification(hello))
        notifier.isAllowed = false
        model.showsNotifications = true
        try await eventually { model.errorMessage == Notifier.deniedHint }
        #expect(!model.showsNotifications && watches().isEmpty && notifier.posted.isEmpty)
        notifier.isAllowed = true
        model.showsNotifications = true
        try await eventually { watches() == [true] }
        #expect(macs.store.connections.first?.showsNotifications == true)
        // The editor changes the saved connection.
        var edited = try #require(macs.store.connections.first)
        edited.showsNotifications = false
        macs.store.saveEdited(edited)
        try await eventually { watches() == [true, false] }
        #expect(!model.showsNotifications && notifier.questions == 2)
    }

    @Test func showsWhereOneIsFromWithinLimits() async throws {
        defer { finish() }
        let model = try await connect(showsNotifications: true)
        try await eventually { watches() == [true] }
        #expect(notifier.questions == 0)
        agent.peer?.send(.notification(hello))
        var long = hello
        long.title = String(repeating: "x", count: 9000)
        agent.peer?.send(.notification(long))
        try await eventually { notifier.posted.count == 2 }
        let shown = notifier.posted[0]
        #expect(shown.mac == model.id && shown.title == "Hello" && shown.subtitle == "Editor on Fake · Sub" && shown.body == "Text")
        #expect(notifier.posted[1].title.count == 200)
    }

    @Test func aClickBringsTheAppHere() async throws {
        defer { finish() }
        let model = try await connect(showsNotifications: true), mac = try #require(model.id)
        #expect(!macs.openNotified(mac: UUID(), app: "Editor", bundleID: nil))
        // The list of apps isn't there yet, and Chess has no window.
        #expect(macs.openNotified(mac: mac, app: "Chess", bundleID: nil))
        try await eventually { agent.received.contains(.requestApps) }
        agent.peer?.send(.apps([InstalledApp(id: "chess", name: "Chess"), InstalledApp(id: "editor", name: "Editor")]))
        try await eventually { agent.received.contains(.openApp(id: "chess")) }
        let chess = RemoteWindow(id: 5, app: "Chess", title: "Game", frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        agent.peer?.send(.windows([editor, chess]))
        agent.peer?.send(.windowOpened(windowID: 5))
        try await eventually { model.floating == [5] }
        // What is here comes forward, without asking the other Mac.
        #expect(macs.openNotified(mac: mac, app: "Chess", bundleID: "chess"))
        #expect(macs.openNotified(mac: mac, app: "Editor", bundleID: "editor"))
        try await eventually { agent.received.contains(.openApp(id: "editor")) }
        #expect(agent.received.filter { $0 == .openApp(id: "chess") }.count == 1)
    }

    @Test func theEditorKeepsTheSetting() {
        var draft = ConnectionDraft(SavedConnection(name: "Fake", route: .address(host: "mac", port: 47800), code: agent.code.formatted))
        #expect(!draft.showsNotifications && draft.connection?.showsNotifications == false)
        draft.showsNotifications = true
        #expect(draft.connection.map(ConnectionDraft.init)?.showsNotifications == true)
    }
}
