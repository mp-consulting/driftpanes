import AppKit
import DriftCore
import Testing
@testable import DriftClient

@Suite(.serialized, .timeLimit(.minutes(1)))
struct ReconnectTests {
    private let agent = FakeAgent()
    private let store = ConnectionStore(file: temporaryFile())
    private let editor = RemoteWindow(id: 1, app: "Editor", title: "Secret plans", frame: CGRect(x: 50, y: 60, width: 400, height: 300))
    private let notes = RemoteWindow(id: 2, app: "Notes", title: "Secret notes", frame: CGRect(x: 90, y: 60, width: 500, height: 320))

    private func makeMacs(defaults: UserDefaults? = nil, sets: WindowSets = WindowSets()) -> Macs {
        _ = NSApplication.shared
        return Macs(store: store, windowSets: sets, defaults: defaults) { Clipboard(pasteboard: .withUniqueName()) }
    }

    private func saveConnection() async throws -> SavedConnection {
        let port = try await agent.start()
        let connection = SavedConnection(name: "Fake", route: .address(host: "127.0.0.1", port: port.rawValue), code: agent.code.formatted, color: .blue)
        store.save(connection)
        return connection
    }

    private func greet(_ model: ClientModel, version: Int = 18, _ windows: [RemoteWindow]) async throws {
        try await eventually { model.isConnected && agent.peer?.isClosed == false }
        // Pairing would replace the code, which `FakeAgent` doesn't do.
        model.pairs = false
        agent.peer?.send(.status(AgentStatus(name: "Fake", canCapture: true, canControl: true, version: version)))
        agent.peer?.send(.windows(windows))
        try await eventually { model.status != nil && model.windows == windows }
    }

    private func connect(_ macs: Macs, version: Int = 18) async throws -> ClientModel {
        let connection = try await saveConnection()
        macs.connect(to: connection)
        let model = try #require(macs.session(for: connection))
        model.reconnectUnit = .milliseconds(20)
        try await greet(model, version: version, [editor, notes])
        return model
    }

    /// The connection breaks, and the next one is there.
    private func breakConnection(_ model: ClientModel) async throws {
        let old = agent.peer
        old?.close()
        try await eventually { agent.peer !== old && model.isConnected }
    }

    private func resizes() -> Int { agent.received.count { if case .resize = $0 { true } else { false } } }

    @Test func asksAgainForABigScreenWhenItComesBack() async throws {
        let macs = makeMacs()
        defer { finish(macs) }
        let model = try await connect(macs)
        func requests() -> Int { agent.received.count { if case .roomyScreen(let size, _) = $0 { size != nil } else { false } } }
        model.givesRoom = true
        try await eventually { requests() == 1 }
        agent.peer?.send(.roomyScreenMade(false))
        try await eventually { model.errorMessage != nil }
        // What was in the way may be gone by then. The user hears of a refusal only once.
        model.errorMessage = nil
        try await breakConnection(model)
        try await eventually { requests() == 2 }
        agent.peer?.send(.roomyScreenMade(false))
        try await Task.sleep(for: .milliseconds(150))
        #expect(model.errorMessage == nil)
        #expect(requests() == 2)
    }

    @Test func leavesTheScreenVisibleAfterEscWhenItComesBackByItself() async throws {
        let macs = makeMacs()
        defer { finish(macs) }
        let model = try await connect(macs)
        func asked() -> Int { agent.received.count { $0 == .curtain(true) } }
        try await eventually { asked() == 1 }
        try await breakConnection(model)
        // Nobody there minded so far.
        try await eventually { asked() == 2 }
        agent.peer?.send(.curtainEnded(.escape))
        try await eventually { model.curtainEnd == .escape }
        try await breakConnection(model)
        try await greet(model, [editor, notes])
        #expect(asked() == 2 && model.curtainEnd == .escape && !model.hidesScreen)
        // Whoever pressed it may have left by now.
        model.escapeLasts = .zero
        try await breakConnection(model)
        try await eventually { asked() == 3 && model.curtainEnd == nil }
        model.escapeLasts = CurtainRules.escapeLasts
        // Another address may be another Mac.
        agent.peer?.send(.curtainEnded(.escape))
        try await eventually { model.curtainEnd == .escape }
        var moved = try #require(store.connections.first)
        guard case .address(_, let port) = moved.route else { return }
        moved.route = .address(host: "localhost", port: port)
        store.save(moved)
        try await breakConnection(model)
        try await eventually { asked() == 4 && model.curtainEnd == nil }
        // The user's own connection asks again.
        agent.peer?.send(.curtainEnded(.escape))
        try await eventually { model.curtainEnd == .escape }
        model.connect(to: moved)
        try await eventually { asked() == 5 && model.curtainEnd == nil }
    }

    @Test func saysThatMacOSKeepsItFromTheLocalNetwork() async throws {
        let model = ClientModel(store: store)
        model.isKept = { _ in true }
        model.connect(to: SavedConnection(name: "Nowhere", route: .address(host: "127.0.0.1", port: 1), code: PairingCode.random().value))
        try await eventually { model.errorMessage != nil }
        #expect(model.errorMessage?.contains("Privacy & Security → Local Network") == true)
        #expect(model.phase == .disconnected)
    }

    /// The user may allow it at any time, so it keeps trying, and says what is in the way meanwhile.
    @Test func keepsTryingWhileKeptFromTheLocalNetwork() async throws {
        let macs = makeMacs()
        defer { finish(macs) }
        let model = try await connect(macs)
        model.reconnectUnit = .milliseconds(300)
        model.isKept = { _ in true }
        agent.peer?.close()
        try await eventually { model.isKeptFromLocalNetwork }
        #expect(model.isReconnecting && model.errorMessage == nil)
        model.isKept = { _ in false }
        try await eventually { model.isConnected }
        #expect(!model.isKeptFromLocalNetwork)
    }

    @Test func comesBackWithItsWindowsInTheirPlaces() async throws {
        let macs = makeMacs()
        defer { finish(macs) }
        let model = try await connect(macs)
        for window in [editor, notes] { model.setFloating(window, true) }
        let usable = try #require(NSScreen.main).visibleFrame
        let places = [CGPoint(x: usable.minX + 30, y: usable.minY + 40), CGPoint(x: usable.minX + 110, y: usable.minY + 90)]
        for (id, place) in zip([UInt32(1), 2], places) { model.controllers[id]?.window.setFrameOrigin(place) }
        try await breakConnection(model)
        #expect(macs.errorMessage == nil && model.floating.isEmpty)
        // The notes are another window now.
        var other = notes
        other.id = 7
        let sent = resizes()
        try await greet(model, [other, editor])
        #expect(model.floating == [1, 7])
        #expect(model.controllers[1]?.window.frame == CGRect(origin: places[0], size: editor.frame.size))
        #expect(model.controllers[7]?.window.frame == CGRect(origin: places[1], size: notes.frame.size))
        #expect(!model.hasFocusedWindow)
        // Longer than a new size waits before it's sent.
        try await Task.sleep(for: .milliseconds(400))
        #expect(resizes() == sent)
        // What the user closes stays closed.
        model.controllers[1]?.close()
        try await breakConnection(model)
        try await greet(model, [other, editor])
        #expect(model.floating == [7])
    }

    @Test func asksForTheSizeAWindowHad() async throws {
        let macs = makeMacs()
        defer { finish(macs) }
        let model = try await connect(macs)
        model.setFloating(editor, true)
        try await breakConnection(model)
        var smaller = editor
        smaller.frame.size = CGSize(width: 300, height: 200)
        try await greet(model, [smaller])
        try await eventually { agent.received.contains(.resize(windowID: 1, size: editor.frame.size, fills: true)) }
        #expect(model.controllers[1]?.window.frame.size == editor.frame.size)
    }

    @Test func remembersWindowsWithoutTheirTitles() async throws {
        let macs = makeMacs()
        let model = try await connect(macs)
        model.setFloating(editor, true)
        macs.disconnectAll()
        defer { agent.stop() }
        let places = try #require(store.connections.first?.places)
        #expect(places.map(\.app) == ["Editor"] && places[0].size == editor.frame.size)
        #expect(!String(decoding: try JSONEncoder().encode(store.connections), as: UTF8.self).contains("Secret"))
        // An editor that was opened before doesn't undo it.
        var edited = try #require(store.connections.first)
        edited.places = nil
        store.saveEdited(edited)
        #expect(store.connections.first?.places == places)
        // An attempt that fails neither.
        agent.stop()
        let again = makeMacs()
        again.connect(to: edited)
        try await eventually { again.active.isEmpty }
        #expect(store.connections.first?.places == places)
    }

    @Test func cancelingEndsTheAttempts() async throws {
        let macs = makeMacs()
        defer { finish(macs) }
        let model = try await connect(macs)
        model.reconnectUnit = .milliseconds(200)
        let old = agent.peer
        old?.close()
        try await eventually { model.phase == .connecting("Fake") }
        model.disconnect()
        try await Task.sleep(for: .milliseconds(500))
        #expect(model.phase == .disconnected && agent.peer === old && macs.errorMessage == nil)
    }

    @Test func givesUpInTheEnd() async throws {
        let macs = makeMacs()
        defer { finish(macs) }
        let model = try await connect(macs)
        model.reconnectUnit = .milliseconds(1)
        agent.stop()
        try await eventually { model.phase == .disconnected }
        #expect(macs.errorMessage?.hasPrefix("Disconnected from Fake.") == true)
    }

    @Test func leavesTheMacToAnotherClient() async throws {
        let macs = makeMacs()
        defer { finish(macs) }
        let model = try await connect(macs), peer = agent.peer
        peer?.send(.replaced)
        try await eventually { model.phase == .disconnected }
        try await Task.sleep(for: .milliseconds(200))
        #expect(agent.peer === peer && peer?.isClosed == true && macs.errorMessage?.contains("Another Mac") == true)
    }

    @Test func stopsWhenItsKeyIsRefused() async throws {
        let macs = makeMacs()
        defer { finish(macs) }
        let model = try await connect(macs)
        model.reconnectUnit = .milliseconds(100)
        var connection = try #require(store.connections.first)
        connection.code = PairingCode.random().formatted
        store.save(connection)
        agent.peer?.close()
        try await eventually { model.isReconnecting }
        try await eventually { model.phase == .disconnected }
        #expect(!model.isReconnecting && macs.errorMessage?.hasPrefix("Couldn't connect to Fake.") == true)
    }

    /// It couldn't say that another client took over.
    @Test func doesNotReturnToAnOlderAgent() async throws {
        let macs = makeMacs()
        defer { finish(macs) }
        let model = try await connect(macs, version: 17), peer = agent.peer
        peer?.close()
        try await eventually { model.phase == .disconnected }
        try await Task.sleep(for: .milliseconds(200))
        #expect(agent.peer === peer && macs.errorMessage?.hasPrefix("Disconnected from Fake.") == true)
    }

    @Test func aSilentConnectionIsLost() async throws {
        let macs = makeMacs()
        defer { finish(macs) }
        let model = try await connect(macs), old = agent.peer
        // Any pause counts as silence, but the first pulses need their answers.
        model.stallLimit = 1
        model.stallTime = .zero
        try await eventually { agent.peer !== old }
        model.stallTime = .seconds(3)
        try await eventually { model.isConnected }
        #expect(macs.errorMessage == nil)
    }

    @Test func connectsAtLaunchToTheMacsFromBefore() async throws {
        let name = "driftpanes-test-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let macs = makeMacs(defaults: defaults)
        _ = try await connect(macs)
        store.save(SavedConnection(name: "Other", route: .address(host: "127.0.0.1", port: 1), code: PairingCode.random().formatted))
        macs.disconnectAll()
        let next = makeMacs(defaults: defaults)
        defer { finish(next) }
        next.reconnectAtLaunch()
        #expect(next.active.map(\.name) == ["Fake"])
        try await eventually { next.connected.count == 1 }
        defaults.set(false, forKey: Macs.reconnectsKey)
        let last = makeMacs(defaults: defaults)
        last.reconnectAtLaunch()
        #expect(last.active.isEmpty)
    }

    @Test func aWindowSetConnectsAndOpensAppsAndWindows() async throws {
        let file = SecretFile<[WindowSet]>(name: "test-\(UUID().uuidString)", directory: .temporaryDirectory)
        let macs = makeMacs(sets: WindowSets(file: file))
        defer { finish(macs) }
        let model = try await connect(macs)
        #expect(!macs.hasOpenWindows)
        for window in [editor, notes] { model.setFloating(window, true) }
        let usable = try #require(NSScreen.main).visibleFrame, corner = CGPoint(x: usable.minX + 60, y: usable.minY + 70)
        model.controllers[2]?.window.setFrameOrigin(corner)
        macs.saveWindows(as: " ")
        macs.saveWindows(as: "Work")
        macs.saveWindows(as: "Work ")
        let sets = WindowSets(file: file).sets
        #expect(sets.map(\.name) == ["Work"] && sets == macs.windowSets.sets && sets[0].parts[0].places.count == 2)
        let menu = try #require(WindowSetsMenu(macs: macs).makeItem().submenu)
        #expect(menu.items.map(\.title) == ["Work", "", "Save Current Windows…", "Delete…"])
        model.disconnect()

        macs.open(sets[0])
        let next = try #require(macs.active.first)
        try await greet(next, [editor])
        #expect(next.floating == [1])
        try await eventually { agent.received.contains(.requestApps) }
        agent.peer?.send(.apps([InstalledApp(id: "com.example.notes", name: "Notes")]))
        try await eventually { agent.received.contains(.openApp(id: "com.example.notes")) }
        var opened = notes
        opened.id = 9
        agent.peer?.send(.windows([editor, opened]))
        agent.peer?.send(.windowOpened(windowID: 9))
        try await eventually { next.floating == [1, 9] }
        #expect(next.controllers[9]?.window.frame == CGRect(origin: corner, size: notes.frame.size))
        #expect(!next.hasFocusedWindow)
        macs.delete(sets[0])
        #expect(WindowSets(file: file).sets.isEmpty)
    }

    private func finish(_ macs: Macs) {
        macs.disconnectAll()
        agent.stop()
    }
}
