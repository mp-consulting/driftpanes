import AppKit
import DriftCore
import Network
import os
import ScreenCaptureKit
import Testing
@testable import DriftAgent

func eventually(_ condition: () -> Bool) async throws {
    for _ in 0..<1000 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    try #require(condition())
}

/// Writes down what would have happened to the mouse, keyboard and windows.
final class FakeControl: InputControl {
    var log: [String] = []
    /// While set, focusing a window doesn't come to an end.
    var isStuck = false
    var focusedID: CGWindowID?
    var pressProblem: ClickProblem?
    var pressPoint = CGPoint.zero

    func handle(_ input: MouseInput, in window: WindowTarget) async -> Bool {
        log.append("\(input.phase) \(window.id)")
        return false
    }
    func handle(_ input: ScrollInput, in window: WindowTarget) { log.append("scroll \(window.id)") }
    func handle(_ input: KeyInput, in window: WindowTarget) async { log.append("key \(input.characters ?? "") \(window.id)") }
    func handOverDrag(of window: WindowTarget) -> Bool { false }
    func focus(_ window: WindowTarget) async {
        log.append("focus \(window.id)")
        while isStuck { try? await Task.sleep(for: .milliseconds(5)) }
        focusedID = window.id
    }
    /// Makes the window that size.
    var onResize: (CGWindowID, CGSize) -> Void = { _, _ in }
    func resize(_ window: WindowTarget, to size: CGSize) async {
        log.append("resize \(window.id) \(Int(size.width))")
        onResize(window.id, size)
    }
    func followResize(_ window: WindowTarget, to size: CGSize) async { log.append("follow \(window.id) \(Int(size.width))") }
    func reach(_ window: WindowTarget, at position: CGPoint) async -> CGPoint? { .zero }
    func mouse(_ phase: MouseInput.Phase, at point: CGPoint) {}
    func cancelDrag(at point: CGPoint) {}
    func unlock(_ user: String, with password: String, on display: WindowCatalog.Display, without apps: [SCRunningApplication]) async -> UnlockProblem? {
        log.append("unlock on \(display.id)")
        return nil
    }
    func releaseAll() { log.append("release") }
}

nonisolated final class FakeStream: WindowStreaming {
    struct State { var keyframes = 0, isStopped = false, aims: [WindowStream.Aim] = [], measured: [CGRect] = [] }
    let state = OSAllocatedUnfairLock(initialState: State())
    func start(_ aim: WindowStream.Aim) async throws { state.withLock { $0.aims.append(aim) } }
    func update(_ aim: WindowStream.Aim, changesFilter: Bool) async throws { state.withLock { $0.aims.append(aim) } }
    func use(_ quality: StreamQuality, for aim: WindowStream.Aim) async throws {}
    func cornerRadius(for aim: WindowStream.Aim) async -> Double? {
        state.withLock { $0.measured.append(aim.area) }
        return 16
    }
    func requestKeyframe() { state.withLock { $0.keyframes += 1 } }
    func stop() { state.withLock { $0.isStopped = true } }
}

/// A Mac with two windows of one app and a display, an agent that serves it, and a client.
final class FakeMac {
    let control = FakeControl()
    let folder = URL.temporaryDirectory.appending(path: "driftpanes-agent-\(UUID().uuidString)")
    let pasteboard = NSPasteboard.withUniqueName()
    var streams: [CGWindowID: FakeStream] = [:]
    var state = AgentSystem.State(canCapture: true, canControl: true)
    var windows = [WindowInfo(id: 1, pid: 900, layer: 0, alpha: 1, frame: CGRect(x: 10, y: 10, width: 400, height: 300), title: "One", isOnScreen: true),
                   WindowInfo(id: 2, pid: 900, layer: 0, alpha: 1, frame: CGRect(x: 500, y: 10, width: 400, height: 300), title: "Two", isOnScreen: true)]
    var sheets: Set<CGWindowID> = []
    var dropped: [String] = []
    /// How often the windows are still listed without a screen once it has been woken. `nil` while it's awake.
    var wakesAfter: Int?
    private var isWaking = false
    private(set) var server: AgentServer!
    private(set) var peer: PeerConnection?
    private(set) var received: [AgentMessage] = []
    private(set) var isClosed = false

    init(port: UInt16 = 0) {
        var system = AgentSystem()
        system.state = { [self] in state }
        system.loadCatalog = { [self] _, attached in
            let all = windows.map { WindowCatalog.Window(id: $0.id, pid: $0.pid, title: $0.title, frame: $0.frame, isOnScreen: true) }
            return WindowCatalog(
                all: Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) }),
                listed: [RemoteWindow(id: RemoteWindow.screenID(0), app: "Whole Screen", title: "Screen", frame: CGRect(x: 0, y: 0, width: 1000, height: 800))]
                    + windows.filter { $0.layer == 0 && !attached.contains($0.id) }.map { RemoteWindow(id: $0.id, app: "App", title: $0.title, frame: $0.frame) },
                displays: isAsleep() ? [] : [.init(id: 1, frame: CGRect(x: 0, y: 0, width: 1000, height: 800))])
        }
        system.mainDisplay = { 1 }
        system.wakeScreen = { [self] in isWaking = true }
        system.onScreen = { [self] in windows }
        system.frame = { [self] id in windows.first { $0.id == id }?.frame }
        system.isSheet = { [self] in sheets.contains($0.id) }
        system.makeControl = { [control] in control }
        system.makeClipboard = { [pasteboard] in Clipboard(pasteboard: pasteboard) }
        system.makeStream = { [self] id, _, _, _, _ in
            let stream = FakeStream()
            streams[id] = stream
            return stream
        }
        system.drop = { [self] files, _, _ in
            dropped += files.map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "missing" }
            return true
        }
        system.droppedFolder = folder.appending(path: "Dropped")
        server = AgentServer(directory: folder, port: port, isAnnounced: false, system: system)
    }

    private func isAsleep() -> Bool {
        guard let left = wakesAfter else { return false }
        if isWaking { wakesAfter = left > 0 ? left - 1 : nil }
        return true
    }

    /// Whether the agent lets it in.
    @discardableResult
    func connect(with key: PeerKey? = nil) async throws -> Bool {
        received = []
        isClosed = false
        try await eventually { (server.listeningPort ?? 0) > 0 }
        let port = try #require(server.listeningPort.flatMap(NWEndpoint.Port.init(rawValue:)))
        let peer = PeerConnection(NWConnection(host: "127.0.0.1", port: port, using: (key ?? server.code.key).connecting()))
        self.peer = peer
        peer.start()
        Task {
            for await event in peer.events where peer === self.peer {
                switch event {
                case .packet(.message(.agent(let message))): received.append(message)
                case .closed: isClosed = true
                default: break
                }
            }
        }
        try await eventually { isClosed || received.contains { if case .windows = $0 { true } else { false } } }
        return !isClosed
    }

    func float(_ id: CGWindowID) async throws {
        peer?.send(.startStream(windowID: id))
        try await eventually { streams[id]?.state.withLock { !$0.aims.isEmpty } == true }
    }

    func stop() {
        peer?.close()
        server.stop()
        try? FileManager.default.removeItem(at: folder)
    }
}

@Suite(.serialized, .timeLimit(.minutes(1)))
struct SessionTests {
    private let mac = FakeMac()

    private func press(_ id: CGWindowID, _ phase: MouseInput.Phase = .down) -> ClientMessage {
        .mouse(MouseInput(windowID: id, phase: phase, button: 0, position: CGPoint(x: 0.5, y: 0.5), clickCount: 1, modifiers: 0))
    }

    private func key(_ text: String, _ id: CGWindowID, isDown: Bool = true) -> ClientMessage {
        .key(KeyInput(windowID: id, keyCode: 0, isDown: isDown, modifiers: 0, characters: text))
    }

    /// What it took from the messages before this one.
    private func log() async throws -> [String] {
        mac.peer?.send(.releaseAllInput)
        try await eventually { mac.control.log.last == "release" }
        defer { mac.control.log = [] }
        return mac.control.log.dropLast()
    }

    @Test func inputOnlyReachesFloatedWindows() async throws {
        defer { mac.stop() }
        try await mac.connect()
        try await mac.float(1)
        for id: CGWindowID in [1, 2, 77] {
            mac.peer?.send(press(id))
            mac.peer?.send(key("a", id))
            mac.peer?.send(.focus(windowID: id))
            mac.peer?.send(.resize(windowID: id, size: CGSize(width: 9, height: 9), fills: false))
        }
        #expect(try await log() == ["down 1", "key a 1", "focus 1", "resize 1 9"])
        #expect(mac.received.contains(.clicked(windowID: 2, problem: .windowGone)))
        mac.peer?.send(.stopStream(windowID: 1))
        mac.peer?.send(key("b", 1))
        #expect(try await log() == [])
        #expect(mac.streams[1]?.state.withLock { $0.isStopped } == true)
    }

    /// What is typed would end up in the password field.
    @Test func nothingIsTypedIntoTheLockScreen() async throws {
        defer { mac.stop() }
        try await mac.connect()
        try await mac.float(1)
        try await mac.float(RemoteWindow.screenID(0))
        mac.state.isLocked = true
        mac.peer?.send(press(1))
        mac.peer?.send(key("a", 1))
        mac.peer?.send(key("a", 1, isDown: false))
        mac.peer?.send(key("b", RemoteWindow.screenID(0)))
        // Only keys going up, so that none stays down, and the whole screen.
        #expect(try await log() == ["key a 1", "key b \(RemoteWindow.screenID(0))"])
        #expect(mac.received.contains(.clicked(windowID: 1, problem: .locked)))
    }

    /// macOS doesn't list a screen that is asleep.
    @Test func unlockingWakesTheScreenAndWaitsForIt() async throws {
        defer { mac.stop() }
        mac.state.isLocked = true
        mac.wakesAfter = 2
        try await mac.connect()
        mac.peer?.send(.unlock(user: "", password: "test"))
        try await eventually { mac.control.log.contains("unlock on 1") }
        #expect(!mac.received.contains { if case .unlockFailed = $0 { true } else { false } })
    }

    @Test func slowInputKeepsItsOrderAndHoldsUpNothingElse() async throws {
        defer { mac.stop() }
        try await mac.connect()
        try await mac.float(1)
        mac.control.isStuck = true
        mac.peer?.send(.focus(windowID: 1))
        mac.peer?.send(key("a", 1))
        mac.peer?.send(.requestKeyframe(windowID: 1))
        try await eventually { mac.streams[1]?.state.withLock { $0.keyframes } == 1 }
        #expect(mac.control.log == ["focus 1"])
        mac.control.isStuck = false
        #expect(try await log() == ["focus 1", "key a 1"])
    }

    /// The client asks for the menus of a window right after opening it.
    @Test func menusOfAWindowStillWaitingToOpenAreAnswered() async throws {
        defer { mac.stop() }
        try await mac.connect()
        try await mac.float(1)
        mac.control.isStuck = true
        mac.peer?.send(.focus(windowID: 1))
        mac.peer?.send(.startStream(windowID: 2))
        mac.peer?.send(.requestMenu(windowID: 2))
        try await Task.sleep(for: .milliseconds(100))
        mac.control.isStuck = false
        try await eventually { mac.received.contains { if case .menu(2, _) = $0 { true } else { false } } }
    }

    @Test func nothingOfASessionIsLeftBehind() async throws {
        let peer = PeerConnection(NWConnection(host: "127.0.0.1", port: 9, using: .tcp))
        weak var windows: FloatedWindows?
        do {
            let system = AgentSystem(), floated = FloatedWindows(peer: peer, system: system)
            _ = PopupTracker(peer: peer, system: system, windows: floated)
            windows = floated
        }
        #expect(windows == nil)
    }

    /// No button or key may stay down, and nothing more is typed.
    @Test func theEndLetsGoAndDropsTheRest() async throws {
        defer { mac.stop() }
        try await mac.connect()
        try await mac.float(1)
        mac.control.isStuck = true
        mac.peer?.send(.focus(windowID: 1))
        mac.peer?.send(key("a", 1))
        mac.peer?.send(.requestKeyframe(windowID: 1))
        try await eventually { mac.streams[1]?.state.withLock { $0.keyframes } == 1 }
        mac.server.endSession()
        #expect(mac.control.log == ["focus 1", "release"])
        mac.control.isStuck = false
        try await eventually { mac.control.log.count == 3 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(mac.control.log == ["focus 1", "release", "release"])
    }

    @Test func popupsFollowTheirWindow() async throws {
        defer { mac.stop() }
        try await mac.connect()
        try await mac.float(1)
        mac.windows.append(WindowInfo(id: 5, pid: 900, layer: 101, alpha: 1, frame: CGRect(x: 30, y: 50, width: 100, height: 80)))
        // A menu of another app.
        mac.windows.append(WindowInfo(id: 6, pid: 901, layer: 101, alpha: 1, frame: CGRect(x: 30, y: 50, width: 100, height: 80)))
        try await mac.eventuallyStreams(5)
        func shown() -> Popup? { mac.received.lazy.compactMap { if case .popups(let popups) = $0 { popups.first } else { nil } }.first }
        try await eventually { shown() != nil }
        let popup = try #require(shown())
        #expect(popup.parentID == 1 && popup.offset == CGPoint(x: 20, y: 40) && popup.isMenu)
        mac.peer?.send(press(5))
        mac.peer?.send(press(6))
        #expect(try await log() == ["down 5"])
        mac.windows.removeAll { $0.id == 5 }
        try await eventually { mac.received.contains(.popups([])) }
        #expect(mac.streams[5]?.state.withLock { $0.isStopped } == true && mac.streams[6] == nil)
    }

    @Test func aNewWindowIsAnnouncedButNotASheet() async throws {
        defer { mac.stop() }
        try await mac.connect()
        try await mac.float(1)
        try await Task.sleep(for: .milliseconds(100))
        mac.sheets = [8]
        mac.windows.append(WindowInfo(id: 7, pid: 900, layer: 0, alpha: 1, frame: CGRect(x: 100, y: 400, width: 300, height: 200), isOnScreen: true))
        mac.windows.append(WindowInfo(id: 8, pid: 900, layer: 0, alpha: 1, frame: CGRect(x: 60, y: 40, width: 200, height: 100), isOnScreen: true))
        try await eventually { mac.received.contains(.windowOpened(windowID: 7)) }
        try await mac.eventuallyStreams(8)
        // It was there before.
        #expect(!mac.received.contains(.windowOpened(windowID: 2)) && !mac.received.contains(.windowOpened(windowID: 8)))
    }

    @Test func aResizeLeavesRoomToGrow() async throws {
        defer { mac.stop() }
        try await mac.connect()
        try await mac.float(1)
        mac.peer?.send(.resizing(windowID: 1, size: CGSize(width: 450, height: 300)))
        let stream = try #require(mac.streams[1])
        try await eventually { stream.state.withLock { $0.aims.last?.hasRoom } == true }
        #expect(stream.state.withLock { $0.aims.last?.area.size } == CGSize(width: 990, height: 790))
        mac.windows[0].frame.size.width = 500
        mac.peer?.send(.resize(windowID: 1, size: CGSize(width: 500, height: 300), fills: false))
        #expect(try await log() == ["follow 1 450", "resize 1 500"])
        try await eventually { stream.state.withLock { $0.aims.last?.area.width == 500 && $0.aims.last?.hasRoom == false } }
    }

    /// A narrow space here, and an app that stays 600 wide.
    @Test func aWindowThatStaysTooWideTakesTheShapeOfItsSpace() async throws {
        defer { mac.stop() }
        try await mac.connect()
        try await mac.float(1)
        mac.windows[0].frame.size = CGSize(width: 900, height: 700)
        mac.control.onResize = { [mac] _, size in
            // It takes a moment, and must not be asked again for what it was before.
            Task {
                try? await Task.sleep(for: .milliseconds(120))
                mac.windows[0].frame.size = CGSize(width: max(600, size.width), height: size.height)
            }
        }
        mac.peer?.send(.resize(windowID: 1, size: CGSize(width: 400, height: 500), fills: true))
        try await eventually { mac.windows[0].frame.size == CGSize(width: 600, height: 750) }
        #expect(try await log() == ["resize 1 400", "resize 1 600"])
        // Dragged by an edge here, it only has to stop.
        mac.peer?.send(.resize(windowID: 1, size: CGSize(width: 400, height: 500), fills: false))
        try await eventually { mac.windows[0].frame.size == CGSize(width: 600, height: 500) }
        #expect(try await log().last == "resize 1 400")
        // Big enough is fine.
        mac.peer?.send(.resize(windowID: 1, size: CGSize(width: 610, height: 700), fills: true))
        try await eventually { mac.windows[0].frame.size == CGSize(width: 610, height: 700) }
        #expect(try await log().last == "resize 1 610")
    }

    /// By itself it would come with the whole window it is attached to.
    @Test func aSheetIsCutOutOfTheScreen() async throws {
        defer { mac.stop() }
        try await mac.connect()
        try await mac.float(1)
        mac.sheets = [8]
        let sheet = CGRect(x: 60, y: 40, width: 200, height: 150)
        mac.windows.insert(WindowInfo(id: 8, pid: 900, layer: 0, alpha: 1, frame: sheet, isOnScreen: true), at: 0)
        try await eventually { mac.streams[8]?.state.withLock { $0.aims.last?.area } == sheet }
        // Its corners too.
        try await eventually { mac.received.contains(.cornerRadius(windowID: 8, points: 16)) }
        #expect(mac.streams[8]?.state.withLock { $0.measured.first } == sheet)
        mac.windows[0].frame = sheet.offsetBy(dx: 30, dy: 20)
        try await eventually { mac.streams[8]?.state.withLock { $0.aims.last?.area } == sheet.offsetBy(dx: 30, dy: 20) }
        // A menu goes by itself.
        mac.windows.insert(WindowInfo(id: 9, pid: 900, layer: 101, alpha: 1, frame: sheet, isOnScreen: true), at: 0)
        try await eventually { mac.streams[9]?.state.withLock { $0.aims.last?.area } == CGRect(origin: .zero, size: sheet.size) }
    }

    // MARK: Files

    private func send(_ id: UInt32, _ text: String) {
        mac.peer?.send(.transferStarted(id: id, entries: [FileEntry(path: "0/a.txt", kind: .file(size: Int64(text.utf8.count)))]))
        mac.peer?.send(.file(FileChunk(transferID: id, entry: 0, data: Data(text.utf8))))
    }

    @Test func filesAreDroppedOnFloatedWindowsOnly() async throws {
        defer { mac.stop() }
        try await mac.connect()
        try await mac.float(1)
        send(1, "hello")
        mac.peer?.send(.dropFiles(transferID: 1, windowID: 1, position: .zero))
        send(2, "secret")
        mac.peer?.send(.dropFiles(transferID: 2, windowID: 2, position: .zero))
        try await eventually { mac.received.contains(.filesDropped(transferID: 1, problem: nil)) }
        try await eventually { mac.received.contains(.filesDropped(transferID: 2, problem: "The window didn't accept the files.")) }
        #expect(mac.dropped == ["hello"])
        // Only the ones an app may still be using stay.
        #expect(try FileManager.default.contentsOfDirectory(atPath: mac.folder.appending(path: "Dropped").path).count == 1)
    }

    @Test func aNewerCopyWinsOverFilesStillComing() async throws {
        defer { mac.stop() }
        try await mac.connect()
        try await mac.float(1)
        send(1, "hello")
        mac.peer?.send(.copyFiles(transferID: 1))
        try await eventually { mac.received.contains(.filesDropped(transferID: 1, problem: nil)) }
        #expect((mac.pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])?.map(\.lastPathComponent) == ["a.txt"])
        // Its turn doesn't come before the newer one.
        mac.control.isStuck = true
        mac.peer?.send(.focus(windowID: 1))
        send(2, "old")
        mac.peer?.send(.copyFiles(transferID: 2))
        mac.peer?.send(.clipboard(ClipboardContent(text: "new")))
        mac.peer?.send(.requestKeyframe(windowID: 1))
        try await eventually { mac.streams[1]?.state.withLock { $0.keyframes } == 1 }
        mac.control.isStuck = false
        try await eventually { mac.received.contains(.filesDropped(transferID: 2, problem: "Something else was copied meanwhile.")) }
        #expect(mac.pasteboard.string(forType: .string) == "new")
    }
}

extension FakeMac {
    func eventuallyStreams(_ id: CGWindowID) async throws { try await eventually { streams[id] != nil } }
}

@Suite(.serialized, .timeLimit(.minutes(1)))
struct AgentPairingTests {
    /// The agent keeps its port in real life, also while someone is connected.
    private let mac = FakeMac(port: UInt16.random(in: 40_000..<49_000))
    private let id = UUID()

    /// Returns the client's key.
    private func pair(_ id: UUID, code: String? = nil) async throws -> PeerKey {
        mac.peer?.send(.pair(id: id, name: "Laptop", code: code ?? mac.server.code.value))
        func secret() -> Data? { mac.received.lazy.compactMap { if case .paired(let key) = $0 { key } else { nil } }.last }
        try await eventually { secret() != nil }
        return PeerKey(client: id, secret: try #require(secret()))
    }

    @Test func aCodeWorksOnceAndTheKeyAfterwards() async throws {
        defer { mac.stop() }
        let code = mac.server.code
        #expect(try await mac.connect())
        let key = try await pair(id)
        #expect(mac.server.code == code)
        mac.peer?.send(.usesKey(id: id))
        try await eventually { mac.server.code != code }
        // It stayed connected all the while.
        try await mac.float(1)
        #expect(!mac.isClosed)
        #expect(try await mac.connect(with: key))
        #expect(try await !mac.connect(with: code.key))
        // Another start of the agent knows it, too.
        let saved: [PairedClient]? = SecretFile(name: "agent-clients", directory: mac.folder).load()
        #expect(saved == mac.server.clients && saved?.map(\.key) == [key] && saved?.first?.isConfirmed == true)
    }

    /// A client must not get a second key that outlives its removal.
    @Test func onlyTheCurrentCodeGivesAKey() async throws {
        defer { mac.stop() }
        let old = mac.server.code
        try await mac.connect()
        _ = try await pair(id)
        mac.peer?.send(.usesKey(id: id))
        try await eventually { mac.server.code != old }
        mac.peer?.send(.pair(id: UUID(), name: "Second", code: old.value))
        mac.peer?.send(.pair(id: UUID(), name: "Second", code: ""))
        try await mac.float(1)
        #expect(mac.server.clients.map(\.id) == [id])
    }

    /// Someone else pairs before the first has said that its key is safe.
    @Test func anUnconfirmedKeyStaysValid() async throws {
        defer { mac.stop() }
        try await mac.connect()
        let first = try await pair(id)
        try await mac.connect()
        let other = UUID()
        _ = try await pair(other)
        mac.peer?.send(.usesKey(id: other))
        try await eventually { mac.server.clients.contains { $0.id == other && $0.isConfirmed } }
        #expect(try await mac.connect(with: first))
    }

    @Test func aRemovedMacStaysOut() async throws {
        defer { mac.stop() }
        let code = mac.server.code
        try await mac.connect()
        let key = try await pair(id)
        // Before it has confirmed, so it still knows a valid code.
        #expect(mac.server.remove(try #require(mac.server.clients.first)))
        try await eventually { mac.isClosed }
        #expect(mac.server.clients.isEmpty)
        #expect(try await !mac.connect(with: key))
        #expect(try await !mac.connect(with: code.key))
        #expect(try await mac.connect())
    }

    @Test func theLogTellsWhoWasHereAndWhatTheyDid() async throws {
        defer { mac.stop() }
        try await mac.connect()
        let key = try await pair(id)
        mac.peer?.send(.usesKey(id: id))
        try await mac.float(1)
        #expect(try await !mac.connect(with: PairingCode.random().key))
        // As the client does to see if its tunnel is open.
        let port = try #require(mac.server.listeningPort.flatMap(NWEndpoint.Port.init(rawValue:)))
        let look = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        look.stateUpdateHandler = { if case .ready = $0 { look.cancel() } }
        look.start(queue: .main)
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await mac.connect(with: key))
        mac.server.endSession()
        let events = mac.server.activity.events
        let texts = events.map { "\($0.mac ?? "-"): \($0.text)" }
        #expect(texts.contains("Laptop: Connected through SSH"))
        #expect(texts.contains("Laptop: Paired, and the pairing code changed"))
        #expect(texts.contains("Laptop: Showed a window of App"))
        #expect(events.filter { $0.text == "Refused a connection through SSH" }.map(\.count) == [1])
        #expect(events.last?.text == "Disconnected")
        // Nothing that is nobody's business.
        #expect(!texts.contains { $0.contains("One") || $0.contains(mac.server.code.value) })
    }
}
