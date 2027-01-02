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
    var positions: [Double] = []

    func handle(_ input: MouseInput, in window: WindowTarget) async -> Bool {
        log.append("\(input.phase) \(window.id)")
        positions.append(input.position.x)
        return false
    }
    func handle(_ input: ScrollInput, in window: WindowTarget) async { log.append("scroll \(window.id)") }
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
    struct State { var keyframes = 0, isStarted = false, startTime = Duration.zero, filterTime = Duration.zero, isStopped = false, aims: [WindowStream.Aim] = [], measured: [CGRect] = [], rim = 0.0, isAttached = false, refusals = 0, isBlack: Bool?, isDrawnAlone: Bool?, onStop: (@Sendable (String) -> Void)? }
    let state = OSAllocatedUnfairLock(initialState: State())
    func start(_ aim: WindowStream.Aim) async throws {
        state.withLock { $0.aims.append(aim) }
        if state.withLock({ $0.refusals -= 1; return $0.refusals >= 0 }) { throw SCStreamError(.userDeclined) }
        let time = state.withLock { $0.startTime }
        if time > .zero { try await Task.sleep(for: time) }
        state.withLock { $0.isStarted = true }
    }
    /// Until it has started it takes nothing, like the real one.
    func update(_ aim: WindowStream.Aim, changesFilter: Bool) async throws {
        let time = state.withLock { $0.filterTime }
        if changesFilter, time > .zero { try await Task.sleep(for: time) }
        state.withLock { if $0.isStarted { $0.aims.append(aim) } }
    }
    func use(_ quality: StreamQuality, for aim: WindowStream.Aim) async throws {}
    func shape(for aim: WindowStream.Aim, findsRim: Bool) async -> WindowShape? {
        state.withLock {
            $0.measured.append(aim.area)
            return WindowShape(cornerRadius: 16, rim: findsRim ? $0.rim : aim.margin, isAttached: $0.isAttached && aim.margin > 0)
        }
    }
    var isBlack: Bool? { state.withLock { $0.isBlack } }
    func isDrawnAlone() async -> Bool? { state.withLock { $0.isDrawnAlone } }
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
    /// Listed as not on screen, though they are.
    var listedAsHidden: Set<CGWindowID> = []
    /// macOS doesn't list the screens for a moment.
    var hasLostScreens = false
    var dropped: [String] = []
    var icons: [pid_t: [CGRect]] = [901: [CGRect(x: 706, y: 3, width: 24, height: 24)], 902: [CGRect(x: 900, y: 0, width: 90, height: 30)]]
    var frontmostApp: pid_t = 900
    var logins: [String]? = ["Ana", "Ben"]
    var wakeAddresses = ["3c:22:fb:01:02:03"]
    var isSearchStuck = false
    /// How long listing the windows takes.
    var listingTime = Duration.zero
    /// Listed, but not on the screen.
    var unseen: Set<CGWindowID> = []
    var rims: [CGWindowID: Double] = [:]
    /// Menus that come with their window when they are captured by themselves.
    var attached: Set<CGWindowID> = []
    /// How often macOS refuses a capture before it lets it through.
    var refusals = 0
    /// Whether it refuses to list the windows, and how often it was asked.
    var refusesListing = false
    var listings = 0
    /// How long a capture takes to start.
    var startTime = Duration.zero
    var screenSize = CGSize(width: 1000, height: 800)
    var canFit = true
    var hasSecondScreen = false
    var audioDevices: [AudioDevice] = []
    let microphone = FakeMicrophonePlayer()
    var fits: [CGSize?] = []
    /// The roomy screens asked for, `nil` for each one taken away.
    var rooms: [CGSize?] = []
    var canMakeRoom = true
    /// False while another user has this Mac's screen.
    var isOnScreen = true
    /// How often a roomy screen was refused.
    var refusedRooms = 0
    /// How many of them were only left behind by a session that ended.
    var leftRooms = 0
    /// Since someone used this Mac's own keyboard or mouse.
    var sinceLocalInput: Duration?
    var library = AppLibrary()
    /// By bundle identifier.
    var running: [String: pid_t] = [:]
    var menus: [MenuEntry] = []
    /// What an app was told: to come forward, to quit, or what was chosen in its menus.
    var asked: [String] = []
    var onMenuItem: () -> Void = {}
    let notificationCenter: pid_t = 950
    var banners: [BannerElement] = []
    var bannerReads = 0
    let promptAgent: pid_t = 960
    var prompt: [SystemPrompt.Element] = []
    var promptAnswers: [String] = []
    /// How often the windows are still listed without a screen once it has been woken. `nil` while it's awake.
    var wakesAfter: Int?
    private var isWaking = false
    private(set) var server: AgentServer!
    private(set) var peer: PeerConnection?
    private(set) var received: [AgentMessage] = []
    private(set) var isClosed = false

    init(port: UInt16 = 0, registry: AgentRegistry? = nil, capturePause: Duration = .milliseconds(20), roomTries: Int = 3) {
        var system = AgentSystem(registry: registry)
        system.state = { [self] in state }
        system.logins = { [self] in logins }
        system.loadCatalog = { [self] _, attached in
            listings += 1
            if refusesListing { throw SCStreamError(.userDeclined) }
            if listingTime > .zero { try await Task.sleep(for: listingTime) }
            let all = windows.map { WindowCatalog.Window(id: $0.id, pid: $0.pid, title: $0.title, frame: $0.layer == 8 ? $0.visibleFrame : $0.frame, rim: $0.layer == 8 ? $0.margin : 0, isOnScreen: !listedAsHidden.contains($0.id)) }
            return WindowCatalog(
                all: Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) }),
                listed: [RemoteWindow(id: RemoteWindow.screenID(0), app: "Whole Screen", title: "Screen", frame: CGRect(origin: .zero, size: screenSize))]
                    + windows.filter { window in !attached.contains(window.id) && WindowRules.isMainLayer(window.layer, hasOrdinaryWindow: windows.contains { $0.pid == window.pid && $0.layer == 0 }) }
                        .map { RemoteWindow(id: $0.id, app: "App", title: $0.title, frame: $0.visibleFrame) },
                displays: isAsleep() || hasLostScreens ? [] : [.init(id: 1, frame: CGRect(origin: .zero, size: screenSize))]
                    + (hasSecondScreen ? [.init(id: 2, frame: CGRect(x: 5000, y: 0, width: 1000, height: 800))] : []))
        }
        system.mainDisplay = { 1 }
        system.wakeAddresses = { [self] in wakeAddresses }
        system.fitScreen = { [self] _, size in
            fits.append(size)
            if canFit { screenSize = size ?? CGSize(width: 1000, height: 800) }
            return canFit
        }
        system.isOnScreen = { [self] in isOnScreen }
        system.makeRoomyScreen = { [self] size, _, _ in
            if canMakeRoom { rooms.append(size) } else { refusedRooms += 1 }
            return canMakeRoom
        }
        system.roomyScreenTries = (roomTries, .milliseconds(20))
        system.removeRoomyScreen = { [self] _, isLeaving in
            rooms.append(nil)
            leftRooms += isLeaving ? 1 : 0
        }
        system.watchLocalInput = { _ in }
        system.sinceLocalInput = { [self] in sinceLocalInput }
        system.wakeScreen = { [self] in isWaking = true }
        system.onScreen = { [self] in windows.filter { !unseen.contains($0.id) } }
        system.frame = { [self] id in windows.first { $0.id == id }?.frame }
        system.isSheet = { [self] in sheets.contains($0.id) }
        system.menuBarIcons = { [self] _ in
            while isSearchStuck, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
            return icons
        }
        system.frontmostApp = { [self] in frontmostApp }
        system.loadLibrary = { [self] in library }
        system.runningApp = { [self] in running[$0] }
        system.activateApp = { [self] in asked.append("activate \($0)") }
        system.quitApp = { [self] in asked.append("quit \($0)") }
        system.readMenus = { [self] _ in menus }
        system.pressMenuItem = { [self] pid, path, title in
            asked.append("\(title) \(path) \(pid)")
            onMenuItem()
            return true
        }
        system.newWindowTime = .seconds(1)
        system.notificationCenter = { [notificationCenter] in notificationCenter }
        system.banners = { [self] _ in
            bannerReads += 1
            return banners
        }
        system.promptAgent = { [self] in windows.contains { $0.pid == promptAgent } ? promptAgent : nil }
        system.readPrompt = { [self] _ in prompt }
        system.answerPrompt = { [self] _, _, values, button in
            promptAnswers.append("\(button) \(values)")
            return true
        }
        system.promptPatience = .milliseconds(500)
        system.appID = { "id.\($0)" }
        system.audioDevices = { [self] in audioDevices }
        system.makeMicrophonePlayer = { [microphone] in
            microphone.device = $0.name
            return microphone
        }
        system.makeControl = { [control] in control }
        system.makeClipboard = { [pasteboard] in Clipboard(pasteboard: pasteboard) }
        system.makeStream = { [self] id, _, _, _, onStop in
            let stream = FakeStream()
            stream.state.withLock { $0.onStop = onStop }
            let rim = rims[id] ?? 0
            let isAttached = attached.contains(id)
            let startTime = startTime, refusals = refusals
            stream.state.withLock { ($0.rim, $0.isAttached, $0.startTime, $0.refusals) = (rim, isAttached, startTime, refusals) }
            streams[id] = stream
            return stream
        }
        system.drop = { [self] files, _, _ in
            dropped += files.map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "missing" }
            return true
        }
        system.capturePause = capturePause
        system.blackPictureWait = .milliseconds(20)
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

    @Test func tellsWhatWakesItAndWhenThatChanges() async throws {
        defer { mac.stop() }
        try await mac.connect()
        func told() -> [[String]] { mac.received.compactMap { if case .status(let status) = $0 { status.wakeAddresses } else { nil } } }
        #expect(told() == [["3c:22:fb:01:02:03"]])
        mac.wakeAddresses.append("3c:22:fb:01:02:04")
        try await eventually { told().count == 2 }
        #expect(told().last == mac.wakeAddresses)
    }

    /// Otherwise it would come straight back, and the two would take turns.
    @Test func tellsAClientThatAnotherTookOver() async throws {
        defer { mac.stop() }
        try await eventually { (mac.server.listeningPort ?? 0) > 0 }
        let port = try #require(mac.server.listeningPort.flatMap(NWEndpoint.Port.init(rawValue:)))
        let old = PeerConnection(NWConnection(host: "127.0.0.1", port: port, using: mac.server.code.key.connecting()))
        old.start()
        var messages: [AgentMessage] = []
        let end = Task { for await event in old.events { if case .packet(.message(.agent(let message))) = event { messages.append(message) } } }
        try await eventually { !messages.isEmpty }
        try await mac.connect()
        try await eventually { messages.last == .replaced }
        // Closing at once could lose the message, but a client that doesn't leave isn't kept.
        #expect(!old.isClosed)
        await end.value
        #expect(messages.last == .replaced && mac.peer?.isClosed == false)
        #expect(!mac.received.contains(.replaced))
    }

    /// Keynote's welcome screen is on the layer of modal panels, above another app's window.
    @Test func aWindowOnAnotherLayerCanBeOnTop() {
        func window(_ id: CGWindowID, _ pid: pid_t, _ layer: Int) -> WindowInfo {
            WindowInfo(id: id, pid: pid, layer: layer, alpha: 1, frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        }
        let windows = [window(9, 1, 2147483628), window(5, 2, 8), window(4, 3, 0), window(3, 2, 0)], point = CGPoint(x: 50, y: 50)
        #expect(WindowInfo.top(of: windows, at: point, for: 5)?.id == 5)
        #expect(WindowInfo.top(of: windows, at: point, for: 3)?.id == 4 && WindowInfo.top(of: windows, at: point, for: 4)?.id == 4)
        #expect(WindowInfo.top(of: windows, at: CGPoint(x: 150, y: 50), for: 5) == nil)
        #expect(WindowRules.isMainLayer(0, hasOrdinaryWindow: true) && WindowRules.isMainLayer(8, hasOrdinaryWindow: false))
        #expect(!WindowRules.isMainLayer(8, hasOrdinaryWindow: true) && !WindowRules.isMainLayer(3, hasOrdinaryWindow: false))
    }

    /// Such as a laptop that wakes up while the user works on another Mac.
    @Test func aReturningClientOnlyFollowsItself() async throws {
        defer { mac.stop() }
        try await mac.connect()
        let first = UUID()
        mac.peer?.send(.usesKey(id: first))
        try await mac.float(1)
        func come(back id: UUID) async throws -> [AgentMessage] {
            let port = try #require(mac.server.listeningPort.flatMap(NWEndpoint.Port.init(rawValue:)))
            let peer = PeerConnection(NWConnection(host: "127.0.0.1", port: port, using: mac.server.code.key.connecting()))
            peer.start()
            var messages: [AgentMessage] = []
            for await event in peer.events {
                switch event {
                case .ready: peer.send(.usesKey(id: id, isReturning: true))
                case .packet(.message(.agent(let message))):
                    messages.append(message)
                    if message == .replaced { return messages }
                    if case .windows = message { return messages }
                case .closed: return messages
                default: break
                }
            }
            return messages
        }
        #expect(try await come(back: UUID()) == [.replaced])
        #expect(!mac.isClosed && !mac.received.contains(.replaced))
        #expect(try await come(back: first).contains { if case .windows = $0 { true } else { false } })
        try await eventually { mac.received.contains(.replaced) }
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

    /// In a folder of its own, for this user and one with the next ID.
    private func makeRegistry() throws -> AgentRegistry {
        let folder = URL.temporaryDirectory.appending(path: "driftpanes-registry-\(UUID().uuidString)"), me = getuid()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return AgentRegistry(directory: folder, accounts: { [.init(id: me, account: "ana", name: "Ana"), .init(id: me + 1, account: "ben", name: "Ben")] }, name: "Studio")
    }

    @Test func saysWhereTheOthersAgentsAre() async throws {
        let registry = try makeRegistry(), me = registry.me, mac = FakeMac(registry: registry)
        defer { try? FileManager.default.removeItem(at: registry.directory) }
        try await mac.connect()
        func users() -> [MacUser]? { mac.received.compactMap { if case .status(let status) = $0 { status.users } else { nil } }.last }
        try await eventually { users()?.first?.port != nil }
        let port = try #require(mac.server.listeningPort)
        #expect(users() == [MacUser(id: me, name: "Ana", port: port, service: "Studio", isCurrent: true), MacUser(id: me + 1, name: "Ben", port: nil)])
        mac.stop()
        #expect(registry.users[0].port == nil)
        // It has ended, but what it had stays its own.
        var other = registry
        other.me = me + 1
        #expect(other.takenPorts == [port] && other.freeNumber(from: 1) == 2 && other.service(2) == "Studio (2)")
    }

    /// Anyone can write there, and must not be able to send a client to a port of their own as if it were someone else's.
    @Test func believesOnlyWhatTheUserWrote() throws {
        var registry = try makeRegistry()
        let folder = registry.directory, me = registry.me
        defer { try? FileManager.default.removeItem(at: folder) }
        try registry.announce(47800, number: 1)
        #expect(registry.users[0].port == 47800)
        let mine = folder.appending(path: ".driftpanes-agent-\(me).json"), others = folder.appending(path: ".driftpanes-agent-\(me + 1).json")
        try FileManager.default.copyItem(at: mine, to: others)
        #expect(registry.users[1].port == nil && registry.takenPorts.isEmpty && registry.freeNumber(from: 1) == 1)
        // Nor through a link.
        try FileManager.default.moveItem(at: mine, to: folder.appending(path: "real"))
        try FileManager.default.createSymbolicLink(at: mine, withDestinationURL: folder.appending(path: "real"))
        registry.me = me + 1
        #expect(registry.users[0].port == nil && registry.takenPorts.isEmpty)
    }

    @Test func saysWhoCanLogInOnlyWhileLocked() async throws {
        defer { mac.stop() }
        func logins() -> [[String]?] { mac.received.compactMap { if case .status(let status) = $0 { .some(status.logins) } else { nil } } }
        try await mac.connect()
        try await eventually { !logins().isEmpty }
        #expect(logins().allSatisfy { $0 == nil })
        mac.state.isLocked = true
        try await eventually { logins().last == ["Ana", "Ben"] }
        mac.logins = nil
        try await eventually { logins().last == .some(nil) }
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

    /// What to leave out may change meanwhile, too: after a reconnect the black screen comes with the windows.
    @Test func aCaptureThatIsStartingGetsItsLatestAim() async throws {
        defer { mac.stop() }
        try await mac.connect()
        mac.startTime = .milliseconds(400)
        try await mac.float(1)
        mac.windows[0].frame.size.width = 500
        try await eventually { mac.streams[1]?.state.withLock { $0.isStarted && $0.aims.last?.area.width == 500 } == true }
    }

    /// Its window is 75 points wider than what can be seen of it, on every side.
    @Test func anAlertThatIsAllThereIsComesWithoutItsRim() async throws {
        defer { mac.stop() }
        let whole = CGRect(x: 100, y: 100, width: 410, height: 480), seen = CGRect(x: 175, y: 175, width: 260, height: 330)
        mac.windows.append(WindowInfo(id: 9, pid: 905, layer: 8, alpha: 1, frame: whole, isOnScreen: true, margin: 75))
        try await mac.connect()
        try await mac.float(9)
        let lists = { mac.received.compactMap { if case .windows(let all) = $0 { all.first { $0.id == 9 }?.frame } else { nil } } }
        #expect(lists().allSatisfy { $0 == seen } && !lists().isEmpty)
        #expect(mac.streams[9]?.state.withLock { $0.aims.first?.area == seen && $0.aims.first?.hasBackground == true } == true)
        // The corners are measured without anything behind it.
        try await eventually { mac.streams[9]?.state.withLock { $0.measured.first?.size } == whole.size }
        try await eventually { mac.received.contains(.cornerRadius(windowID: 9, points: 16)) }
        mac.peer?.send(.resize(windowID: 9, size: CGSize(width: 500, height: 500), fills: false))
        mac.peer?.send(.focus(windowID: 9))
        try await eventually { mac.control.log.contains("focus 9") }
        #expect(!mac.control.log.contains { $0.hasPrefix("resize") })
        // It isn't taken for a change of size on every look.
        try await Task.sleep(for: .milliseconds(400))
        let count = lists().count
        try await Task.sleep(for: .milliseconds(800))
        #expect(lists().count == count)
    }

    @Test func goesOnWhenMacOSRefusesACaptureForAMoment() async throws {
        defer { mac.stop() }
        try await mac.connect()
        mac.refusals = 3
        try await mac.float(1)
        try await eventually { mac.streams[1]?.state.withLock { $0.isStarted } == true }
        #expect(!mac.received.contains { if case .streamFailed = $0 { true } else { false } })
        // Not when it's really not allowed.
        mac.state.canCapture = false
        mac.peer?.send(.startStream(windowID: 2))
        try await eventually { mac.received.contains { if case .streamFailed(2, _) = $0 { true } else { false } } }
    }

    /// Seen with Slack under a window of the same frame: its thumbnail showed it, its video stayed black until it was floated again.
    @Test func capturesAWindowAnewWhosePictureStaysBlack() async throws {
        let mac = FakeMac()
        defer { mac.stop() }
        try await mac.connect()
        try await mac.float(1)
        try await mac.float(2)
        let first = try #require(mac.streams[1]), other = try #require(mac.streams[2])
        // A window that is black itself keeps its capture.
        other.state.withLock { ($0.isBlack, $0.isDrawnAlone) = (true, false) }
        first.state.withLock { ($0.isBlack, $0.isDrawnAlone) = (true, true) }
        try await eventually { mac.streams[1] !== first && mac.streams[1]?.state.withLock { $0.isStarted } == true }
        #expect(first.state.withLock { $0.isStopped })
        #expect(mac.streams[1]?.state.withLock { $0.aims.first?.area } == first.state.withLock { $0.aims.last?.area })
        try await Task.sleep(for: .milliseconds(300))
        #expect(mac.streams[2] === other && !other.state.withLock { $0.isStopped })
        // The capture that was replaced may still end with an error, which is none of the new one.
        first.state.withLock { $0.onStop }?("late")
        try await Task.sleep(for: .milliseconds(200))
        #expect(mac.streams[1]?.state.withLock { $0.isStopped } == false)
        #expect(!mac.received.contains { if case .streamFailed = $0 { true } else { false } })
    }

    /// Behind the lock screen a black picture is no fault of the capture.
    @Test func keepsTheCaptureOfABlackPictureOnALockedMac() async throws {
        let mac = FakeMac()
        defer { mac.stop() }
        try await mac.connect()
        try await mac.float(1)
        let first = try #require(mac.streams[1])
        mac.state.isLocked = true
        try await eventually { mac.received.contains { if case .status(let status) = $0 { status.isLocked == true } else { false } } }
        first.state.withLock { ($0.isBlack, $0.isDrawnAlone) = (true, true) }
        try await Task.sleep(for: .milliseconds(1200))
        #expect(mac.streams[1] === first && !first.state.withLock { $0.isStopped })
        mac.state.isLocked = false
        try await eventually { mac.streams[1] !== first }
    }

    /// Each try could bring up macOS's question for a permission it already has.
    @Test func holdsOffWhenMacOSRefusesToListTheWindows() async throws {
        let mac = FakeMac(capturePause: .seconds(2))
        defer { mac.stop() }
        try await mac.connect()
        try await mac.float(1)
        mac.refusesListing = true
        let before = mac.listings
        try await eventually { mac.listings > before }
        let refused = mac.listings
        // Longer than it takes to look again.
        try await Task.sleep(for: .milliseconds(1200))
        #expect(mac.listings == refused)
        // A client that resized a window waits for the answer.
        mac.peer?.send(.resize(windowID: 1, size: CGSize(width: 400, height: 300), fills: false))
        try await eventually { mac.listings == refused + 1 }
        mac.refusesListing = false
        mac.windows.append(WindowInfo(id: 77, pid: 900, layer: 0, alpha: 1, frame: CGRect(x: 10, y: 10, width: 300, height: 200), title: "New", isOnScreen: true))
        try await eventually { mac.received.contains { if case .windows(let all) = $0 { all.contains { $0.id == 77 } } else { false } } }
    }

    /// Slack's are attached to its window, and would show all of that in the size of the menu.
    @Test func attachedMenusAreCutOutOfTheScreen() async throws {
        defer { mac.stop() }
        try await mac.connect()
        try await mac.float(1)
        mac.attached = [5, 6]
        func open(_ id: CGWindowID) {
            mac.windows.append(WindowInfo(id: id, pid: 900, layer: 101, alpha: 1, frame: CGRect(x: 30, y: 50, width: 300, height: 250), isOnScreen: true, margin: 75))
        }
        func popup(_ id: UInt32) -> Popup? { mac.received.lazy.compactMap { if case .popups(let all) = $0 { all } else { nil } }.last?.first { $0.id == id } }
        let seen = CGRect(x: 105, y: 125, width: 150, height: 100)
        open(5)
        try await eventually { popup(5)?.margin == 75 }
        try await eventually { popup(5)?.frame == seen && mac.streams[5]?.state.withLock { $0.aims.last?.area } == seen }
        #expect(popup(5)?.margin == 0 && popup(5)?.offset == CGPoint(x: 95, y: 115))
        // The next one is right from the start.
        mac.windows.removeAll { $0.id == 5 }
        open(6)
        try await eventually { popup(6) != nil && mac.streams[6]?.state.withLock { !$0.aims.isEmpty } == true }
        #expect(mac.streams[6]?.state.withLock { $0.aims.map(\.area) } == [seen] && mac.streams[6]?.state.withLock { $0.aims[0].hasBackground } == true)
        try await eventually { mac.received.contains(.cornerRadius(windowID: 6, points: WindowRules.menuCornerRadius)) }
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

    private let bar = WindowInfo(id: 40, pid: 1, layer: 24, alpha: 1, frame: CGRect(x: 0, y: 0, width: 1000, height: 30))
    private func popups() -> [Popup] { mac.received.lazy.reversed().compactMap { if case .popups(let popups) = $0 { popups } else { nil } }.first ?? [] }
    private func pressBar(_ id: CGWindowID, x: Double, y: Double = 0.5) -> ClientMessage {
        .mouse(MouseInput(windowID: id, phase: .down, button: 0, position: CGPoint(x: x, y: y), clickCount: 1, modifiers: 0))
    }

    @Test func theMenuBarShowsItsIconsAndTakesClicksOnly() async throws {
        defer { mac.stop() }
        let icons = RemoteWindow.menuBarID, apple = RemoteWindow.appleMenuID
        mac.windows.append(bar)
        try await mac.connect()
        // Not before it was asked for.
        mac.peer?.send(pressBar(icons, x: 0.5))
        #expect(try await log() == [])
        try await mac.float(icons)
        #expect(mac.streams[icons]?.state.withLock { $0.aims.first?.area } == CGRect(x: 700, y: 0, width: 300, height: 30))
        try await eventually { mac.received.contains(.menuBar(icons: CGSize(width: 300, height: 30))) }
        mac.peer?.send(pressBar(apple, x: 0.5))
        // Typing would reach the app in front.
        mac.peer?.send(key("a", icons))
        mac.peer?.send(key("a", 1))
        mac.peer?.send(.resize(windowID: icons, size: CGSize(width: 9, height: 9), fills: false))
        #expect(try await log() == ["down \(apple)"])
        // An app fills the screen, and would get the click.
        mac.windows.removeAll { $0.id == 40 }
        mac.peer?.send(pressBar(icons, x: 0.5))
        #expect(try await log() == [])
        try await eventually { mac.received.contains(.menuBar(icons: nil)) }
        // The button may have been down when that happened.
        mac.peer?.send(.mouse(MouseInput(windowID: icons, phase: .up, button: 0, position: .zero, clickCount: 1, modifiers: 0)))
        // `log` would take this release for its own.
        try await eventually { mac.control.log == ["release"] }
        mac.control.log = []
        #expect(try await log() == [])
        mac.windows.append(bar)
        try await Task.sleep(for: .milliseconds(100))
        mac.state.isLocked = true
        mac.peer?.send(pressBar(icons, x: 0.5))
        #expect(try await log() == [])
        mac.peer?.send(.stopStream(windowID: icons))
        try await eventually { mac.streams[icons]?.state.withLock { $0.isStopped } == true }
    }

    @Test func theScreenKeepsItsNewSizeOnlyWhileItIsShown() async throws {
        defer { mac.stop() }
        let id = RemoteWindow.screenID(0), size = CGSize(width: 1440, height: 900)
        try await mac.connect()
        // Not for a screen nobody sees.
        mac.peer?.send(.fitScreen(windowID: id, size: size))
        try await mac.float(id)
        #expect(mac.fits.isEmpty)
        mac.peer?.send(.fitScreen(windowID: id, size: size))
        try await eventually { mac.received.contains(.screenFitted(windowID: id, isFitted: true)) && mac.streams[id]?.state.withLock { $0.aims.last?.area.size } == size }
        mac.peer?.send(.stopStream(windowID: id))
        try await eventually { mac.fits == [size, nil] }
        mac.peer?.send(.startStream(windowID: id))
        mac.peer?.send(.fitScreen(windowID: id, size: size))
        try await eventually { mac.fits.count == 3 }
        mac.peer?.close()
        try await eventually { mac.fits == [size, nil, size, nil] }
    }

    @Test func theScreenKeepsItsOwnSizeWhileSomeoneIsAtThatMac() async throws {
        defer { mac.stop() }
        let id = RemoteWindow.screenID(0), size = CGSize(width: 1440, height: 900)
        try await mac.connect()
        try await mac.float(id)
        mac.sinceLocalInput = .seconds(5)
        mac.peer?.send(.fitScreen(windowID: id, size: size))
        try await eventually { mac.received.contains(.screenKept(windowID: id)) }
        // Whatever the client does.
        mac.peer?.send(press(id))
        try await eventually { mac.received.contains { if case .clicked(windowID: id, _) = $0 { true } else { false } } }
        #expect(mac.fits.isEmpty)
        // They left. A click was aimed at the picture of the old size, so only the pointer brings the size the client asked for.
        mac.sinceLocalInput = .seconds(120)
        mac.peer?.send(press(id, .up))
        mac.peer?.send(press(id))
        try await eventually { mac.received.count { if case .clicked(windowID: id, _) = $0 { true } else { false } } == 2 }
        #expect(mac.fits.isEmpty)
        mac.peer?.send(press(id, .move))
        try await eventually { mac.received.contains(.screenFitted(windowID: id, isFitted: true)) }
        #expect(mac.fits == [size])
        // They are back, and get their display as it was. Not as if just now: that would be taken for the display's own doing.
        mac.sinceLocalInput = .seconds(30)
        try await eventually { mac.fits == [size, nil] && mac.received.count { $0 == .screenKept(windowID: id) } == 2 }
        // The client stopped asking, so nothing waits for them to leave.
        mac.peer?.send(.fitScreen(windowID: id, size: nil))
        mac.sinceLocalInput = nil
        mac.peer?.send(press(id, .move))
        try await Task.sleep(for: .milliseconds(300))
        #expect(mac.fits == [size, nil])
    }

    /// Listing windows takes longer than the pause between two looks at the screen, each of which may ask for a new list.
    @Test(arguments: [[], [1]] as [Set<CGWindowID>])
    func clicksGoOnAfterTheScreenChangedItsSize(unseen: Set<CGWindowID>) async throws {
        defer { mac.stop() }
        let id = RemoteWindow.screenID(0)
        try await mac.connect()
        try await mac.float(id)
        try await mac.float(1)
        mac.listingTime = .milliseconds(120)
        mac.unseen = unseen
        try await Task.sleep(for: .milliseconds(300))
        // At different moments, so that some come while no list is being made.
        for width in 0..<10 {
            mac.peer?.send(.fitScreen(windowID: id, size: CGSize(width: 1440 + width, height: 900)))
            try await Task.sleep(for: .milliseconds(197))
        }
        mac.peer?.send(press(id))
        try await eventually { mac.received.contains(.clicked(windowID: id, problem: nil)) }
        mac.peer?.send(.curtain(false))
        mac.peer?.send(press(1))
        try await eventually { mac.received.contains { if case .clicked(windowID: 1, _) = $0 { true } else { false } } }
    }

    @Test func twoScreensKeepTheirNewSizes() async throws {
        defer { mac.stop() }
        mac.hasSecondScreen = true
        let ids = [RemoteWindow.screenID(0), RemoteWindow.screenID(1)], size = CGSize(width: 1440, height: 900)
        try await mac.connect()
        for id in ids {
            try await mac.float(id)
            mac.peer?.send(.fitScreen(windowID: id, size: size))
            try await eventually { mac.received.contains(.screenFitted(windowID: id, isFitted: true)) }
        }
        #expect(mac.fits == [size, size])
    }

    @Test func makesARoomyScreenUntilTheClientLeaves() async throws {
        defer { mac.stop() }
        try await mac.connect()
        let size = CGSize(width: 5120, height: 1440)
        mac.peer?.send(.roomyScreen(size: size, isSharp: false))
        try await eventually { mac.received.contains(.roomyScreenMade(true)) }
        #expect(mac.rooms == [size])
        // Nobody would take it away after the client.
        mac.peer?.close()
        try await eventually { mac.rooms == [size, nil] }
        // Left for a client that comes back, not taken away at once.
        #expect(mac.leftRooms == 1)
    }

    @Test func makesNoRoomyScreenWhileSomeoneIsAtThatMac() async throws {
        defer { mac.stop() }
        let size = CGSize(width: 5120, height: 1440)
        try await mac.connect()
        try await mac.float(1)
        mac.sinceLocalInput = .seconds(5)
        mac.peer?.send(.roomyScreen(size: size, isSharp: false))
        try await eventually { mac.received.contains(.roomyScreenHeld) }
        mac.peer?.send(press(1, .move))
        mac.peer?.send(press(1))
        try await eventually { mac.received.contains { if case .clicked(windowID: 1, _) = $0 { true } else { false } } }
        #expect(mac.rooms.isEmpty && mac.refusedRooms == 0)
        // They left: the client's pointer brings it.
        mac.sinceLocalInput = .seconds(120)
        mac.peer?.send(press(1, .move))
        try await eventually { mac.received.contains(.roomyScreenMade(true)) }
        #expect(mac.rooms == [size])
        // They are back, and get their displays as they were.
        mac.sinceLocalInput = .seconds(30)
        try await eventually { mac.rooms == [size, nil] && mac.received.count { $0 == .roomyScreenHeld } == 2 }
        #expect(mac.leftRooms == 0)
        // The client no longer wants one, so nothing waits for them to leave.
        mac.peer?.send(.roomyScreen(size: nil, isSharp: false))
        mac.sinceLocalInput = nil
        mac.peer?.send(press(1, .move))
        mac.peer?.send(press(1))
        try await eventually { mac.received.count { if case .clicked(windowID: 1, _) = $0 { true } else { false } } == 2 }
        #expect(mac.rooms == [size, nil])
    }

    @Test func aRoomyScreenTakesTheSizeGivenToTheRealOneAway() async throws {
        defer { mac.stop() }
        let id = RemoteWindow.screenID(0), size = CGSize(width: 1440, height: 900)
        try await mac.connect()
        try await mac.float(id)
        mac.peer?.send(.fitScreen(windowID: id, size: size))
        try await eventually { mac.fits == [size] }
        mac.peer?.send(.roomyScreen(size: CGSize(width: 5120, height: 1440), isSharp: false))
        try await eventually { mac.received.contains(.roomyScreenMade(true)) }
        #expect(mac.fits == [size, nil])
        // It has the client's size already: nothing to change, and no reason for the client to give up on fitting.
        let count = mac.received.count
        mac.peer?.send(.fitScreen(windowID: id, size: size))
        try await eventually { mac.received.dropFirst(count).contains(.screenFitted(windowID: id, isFitted: true)) }
        #expect(mac.fits == [size, nil])
    }

    @Test func takesTheRoomyScreenAwayWhenAskedAndSaysWhenThereIsNone() async throws {
        defer { mac.stop() }
        try await mac.connect()
        mac.peer?.send(.roomyScreen(size: CGSize(width: 2560, height: 1440), isSharp: true))
        try await eventually { mac.received.contains(.roomyScreenMade(true)) }
        mac.peer?.send(.roomyScreen(size: nil, isSharp: false))
        try await eventually { mac.rooms == [CGSize(width: 2560, height: 1440), nil] }
        #expect(mac.leftRooms == 0)
        // No size a display could have, and a Mac that can't make one.
        mac.peer?.send(.roomyScreen(size: CGSize(width: 10, height: 10), isSharp: false))
        try await eventually { mac.received.contains(.roomyScreenMade(false)) }
        mac.canMakeRoom = false
        let count = mac.received.count
        mac.peer?.send(.roomyScreen(size: CGSize(width: 2560, height: 1440), isSharp: false))
        try await eventually { mac.received.dropFirst(count).contains(.roomyScreenMade(false)) }
        #expect(mac.rooms.count == 2)
        // Only after it was asked a few times more.
        #expect(mac.refusedRooms == 4)
    }

    @Test func makesNoRoomyScreenWhileAnotherUserHasTheScreen() async throws {
        defer { mac.stop() }
        mac.isOnScreen = false
        try await mac.connect()
        mac.peer?.send(.roomyScreen(size: CGSize(width: 5120, height: 1440), isSharp: false))
        try await eventually { mac.received.contains(.roomyScreenMade(false)) }
        // Not even tried: the display would show up in the other user's session.
        #expect(mac.rooms.isEmpty)
        #expect(mac.refusedRooms == 0)
    }

    @Test func asksAgainForARoomyScreenTheWindowServerHasNoneOfYet() async throws {
        let mac = FakeMac(roomTries: 100)
        defer { mac.stop() }
        mac.canMakeRoom = false
        try await mac.connect()
        let size = CGSize(width: 5120, height: 1440)
        mac.peer?.send(.roomyScreen(size: size, isSharp: false))
        try await eventually { mac.refusedRooms >= 2 }
        // Nothing is said meanwhile, and input isn't held up.
        #expect(!mac.received.contains { if case .roomyScreenMade = $0 { true } else { false } })
        let released = mac.control.log.count { $0 == "release" }
        mac.peer?.send(.releaseAllInput)
        try await eventually { mac.control.log.count { $0 == "release" } > released }
        mac.canMakeRoom = true
        try await eventually { mac.received.contains(.roomyScreenMade(true)) }
        #expect(mac.rooms == [size])
        #expect(!mac.received.contains(.roomyScreenMade(false)))
    }

    @Test func stopsAskingForARoomyScreenThatIsNoLongerWanted() async throws {
        let mac = FakeMac(roomTries: 100)
        defer { mac.stop() }
        mac.canMakeRoom = false
        try await mac.connect()
        mac.peer?.send(.roomyScreen(size: CGSize(width: 5120, height: 1440), isSharp: false))
        try await eventually { mac.refusedRooms >= 1 }
        mac.peer?.send(.roomyScreen(size: nil, isSharp: false))
        try await eventually { mac.received.contains { if case .windows = $0 { true } else { false } } }
        try await Task.sleep(for: .milliseconds(60))
        let refused = mac.refusedRooms
        mac.canMakeRoom = true
        try await Task.sleep(for: .milliseconds(120))
        #expect(mac.refusedRooms == refused)
        #expect(mac.rooms.isEmpty)
        #expect(!mac.received.contains { if case .roomyScreenMade = $0 { true } else { false } })
    }

    @Test func saysWhenTheScreenCannotTakeThatSize() async throws {
        defer { mac.stop() }
        mac.canFit = false
        try await mac.connect()
        try await mac.float(RemoteWindow.screenID(0))
        mac.peer?.send(.fitScreen(windowID: RemoteWindow.screenID(0), size: CGSize(width: 1440, height: 900)))
        try await eventually { mac.received.contains(.screenFitted(windowID: RemoteWindow.screenID(0), isFitted: false)) }
    }

    @Test func aSlowSearchForIconsDoesNotHoldUpTheMenuBar() async throws {
        defer { mac.stop() }
        mac.isSearchStuck = true
        mac.windows.append(bar)
        try await mac.connect()
        try await mac.float(RemoteWindow.menuBarID)
        #expect(mac.streams[RemoteWindow.menuBarID]?.state.withLock { $0.aims.first?.area } == CGRect(x: 500, y: 0, width: 500, height: 30))
        mac.isSearchStuck = false
        try await eventually { mac.received.contains(.menuBar(icons: CGSize(width: 300, height: 30))) }
    }

    @Test func whatOpensFromTheMenuBarComesAlong() async throws {
        defer { mac.stop() }
        let icons = RemoteWindow.menuBarID
        func menu(_ id: CGWindowID, _ pid: pid_t, _ layer: Int, _ frame: CGRect) -> WindowInfo { WindowInfo(id: id, pid: pid, layer: layer, alpha: 1, frame: frame) }
        mac.windows += [bar, menu(50, 903, 25, CGRect(x: 700, y: 34, width: 200, height: 60))]
        try await mac.connect()
        try await mac.float(icons)
        mac.peer?.send(pressBar(icons, x: 0.1))
        #expect(try await log() == ["down \(icons)"])
        // Its menu, something elsewhere, and what was there already.
        // The window of a macOS 27 menu is bigger than what shows of it, and begins above the bar.
        var status = menu(51, 901, 101, CGRect(x: 625, y: -45, width: 350, height: 450))
        status.margin = 75
        mac.windows += [status, menu(52, 904, 101, CGRect(x: 100, y: 400, width: 200, height: 300))]
        try await eventually { popups().map(\.id) == [51] }
        #expect(popups().first?.parentID == icons && popups().first?.visibleOffset == CGPoint(x: 0, y: 30))
        mac.windows.append(menu(53, 901, 101, CGRect(x: 500, y: 200, width: 200, height: 100)))
        try await eventually { popups().map(\.id) == [51, 53] }
        try await mac.eventuallyStreams(53)
        for id: CGWindowID in [50, 52, 53] { mac.peer?.send(press(id)) }
        mac.peer?.send(key("a", icons))
        #expect(try await log() == ["down 53", "key a \(icons)"])
        mac.peer?.send(.closeMenus)
        #expect(try await log() == ["key  \(icons)", "key  \(icons)"])
        mac.windows.removeAll { $0.id == 51 || $0.id == 53 }
        try await eventually { popups().isEmpty }
        // A panel that leaves the keyboard to the app in front.
        mac.peer?.send(pressBar(icons, x: 0.9))
        #expect(try await log() == ["down \(icons)"])
        mac.windows.append(menu(54, 902, 25, CGRect(x: 760, y: 34, width: 236, height: 300)))
        try await eventually { popups().map(\.id) == [54] }
        mac.peer?.send(key("a", icons))
        #expect(try await log() == [])
        mac.frontmostApp = 902
        mac.peer?.send(key("b", icons))
        // Past another icon on the way out: the click that closes the panel is for its own.
        mac.peer?.send(.mouse(MouseInput(windowID: icons, phase: .move, button: 0, position: CGPoint(x: 0.1, y: 0.5), clickCount: 0, modifiers: 0)))
        mac.peer?.send(.closeMenus)
        #expect(try await log() == ["key b \(icons)", "move \(icons)", "down \(icons)", "up \(icons)"])
        #expect(mac.control.positions.suffix(3) == [0.1, 0.9, 0.9])
    }

    /// Such as Panes' grid, which another app opens in the middle of the screen, long after the click on the icon.
    @Test(arguments: [901, 905] as [pid_t])
    func whatIsChosenFromAMenuComesAlong(pid: pid_t) async throws {
        defer { mac.stop() }
        let icons = RemoteWindow.menuBarID
        func window(_ id: CGWindowID, _ pid: pid_t, _ layer: Int, _ frame: CGRect) -> WindowInfo { WindowInfo(id: id, pid: pid, layer: layer, alpha: 1, frame: frame, isOnScreen: true) }
        mac.windows.append(bar)
        try await mac.connect()
        try await mac.float(icons)
        mac.peer?.send(pressBar(icons, x: 0.1))
        #expect(try await log() == ["down \(icons)"])
        mac.windows.append(window(51, 901, 101, CGRect(x: 700, y: 30, width: 200, height: 300)))
        try await eventually { popups().map(\.id) == [51] }
        try await mac.eventuallyStreams(51)
        // Nobody chose this one.
        mac.windows.append(window(52, 906, 101, CGRect(x: 100, y: 400, width: 200, height: 300)))
        try await Task.sleep(for: .milliseconds(100))
        mac.peer?.send(.mouse(MouseInput(windowID: 51, phase: .up, button: 0, position: CGPoint(x: 0.5, y: 0.5), clickCount: 1, modifiers: 0)))
        #expect(try await log() == ["up 51"])
        // The grid leaves room for its shadow.
        mac.rims = [60: 20]
        // The menu may still be fading out. The one app has it open, the other hasn't.
        mac.windows += [window(60, pid, 101, CGRect(x: 300, y: 400, width: 200, height: 150)), window(61, 907, 0, CGRect(x: 100, y: 100, width: 300, height: 200))]
        try await eventually { popups().map(\.id) == [51, 60] && mac.received.contains(.windowOpened(windowID: 61)) }
        mac.windows.removeAll { $0.id == 51 }
        try await eventually { popups().map(\.id) == [60] }
        // It hangs where the menu was: 730 is where the icon was pressed.
        try await eventually { popups().first?.margin == 20 }
        #expect(popups().first?.visibleOffset == CGPoint(x: 730 - 80 - 700, y: 34))
        try await mac.eventuallyStreams(60)
        // Its preview of where a window goes, under the grid.
        mac.windows.append(window(62, pid, 100, CGRect(x: 0, y: 30, width: 500, height: 700)))
        try await Task.sleep(for: .milliseconds(150))
        #expect(popups().map(\.id) == [60])
        mac.peer?.send(press(60))
        mac.peer?.send(.closeMenus)
        #expect(try await log() == ["down 60", "key  \(icons)", "key  \(icons)"])
        #expect(!mac.received.contains(.windowOpened(windowID: 1)))
    }

    /// Such as a link in a chat that opens in the browser.
    @Test func anAppThatAClickBringsUpIsAnnounced() async throws {
        defer { mac.stop() }
        mac.windows.append(WindowInfo(id: 20, pid: 910, layer: 0, alpha: 1, frame: CGRect(x: 0, y: 0, width: 500, height: 400), isOnScreen: true))
        mac.windows.append(WindowInfo(id: 21, pid: 910, layer: 0, alpha: 1, frame: CGRect(x: 0, y: 0, width: 500, height: 400), isOnScreen: true))
        try await mac.connect()
        try await mac.float(1)
        func announced() -> [UInt32] { mac.received.compactMap { if case .appCameForward(let id) = $0 { id } else { nil } } }

        // Nobody clicked: someone at that Mac did it, or the app itself.
        mac.frontmostApp = 910
        try await Task.sleep(for: .milliseconds(500))
        mac.frontmostApp = 900
        mac.peer?.send(press(1))
        mac.peer?.send(press(1, .up))
        #expect(try await log() == ["down 1", "up 1"])
        try await Task.sleep(for: .milliseconds(100))
        mac.frontmostApp = 910
        try await eventually { announced() == [20] }

        // Once for each click, and not when the clicked app goes away.
        mac.frontmostApp = 900
        mac.peer?.send(press(1, .up))
        _ = try await log()
        mac.unseen = [1, 2]
        mac.frontmostApp = 910
        try await Task.sleep(for: .milliseconds(600))
        #expect(announced() == [20])
    }

    /// The user went on in a window of that app: it's in front because of that.
    @Test func anAppTheUserGoesToIsNotAnnounced() async throws {
        defer { mac.stop() }
        mac.windows.append(WindowInfo(id: 20, pid: 910, layer: 0, alpha: 1, frame: CGRect(x: 0, y: 0, width: 500, height: 400), isOnScreen: true))
        try await mac.connect()
        try await mac.float(1)
        try await mac.float(20)
        mac.peer?.send(press(1, .up))
        mac.peer?.send(.focus(windowID: 20))
        _ = try await log()
        mac.frontmostApp = 910
        try await Task.sleep(for: .milliseconds(600))
        #expect(!mac.received.contains(.appCameForward(windowID: 20)))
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

    /// Finder's sheet for erasing a disk changes size as it opens. The correction after a slow start must not end after a later one.
    @Test func aSheetThatChangesWhileItsCaptureStartsEndsWithTheLastFrame() async throws {
        defer { mac.stop() }
        try await mac.connect()
        try await mac.float(1)
        mac.sheets = [8]
        mac.startTime = .milliseconds(300)
        let sheet = CGRect(x: 60, y: 40, width: 200, height: 210), smaller = sheet.insetBy(dx: 0, dy: 15), final = sheet.insetBy(dx: 0, dy: 30)
        mac.windows.insert(WindowInfo(id: 8, pid: 900, layer: 0, alpha: 1, frame: sheet, isOnScreen: true), at: 0)
        try await eventually { mac.streams[8]?.state.withLock { !$0.aims.isEmpty } == true }
        mac.streams[8]?.state.withLock { $0.filterTime = .milliseconds(300) }
        mac.windows[0].frame = smaller
        try await eventually { mac.streams[8]?.state.withLock { $0.isStarted } == true }
        mac.windows[0].frame = final
        try await eventually { mac.streams[8]?.state.withLock { $0.aims.last?.area } == final }
        try await Task.sleep(for: .milliseconds(600))
        #expect(mac.streams[8]?.state.withLock { $0.aims.last?.area } == final)
    }

    /// An app has its open panel ready before it shows it, so on a busy Mac the list may still say that it's hidden.
    @Test func aSheetIsCutOutAlsoWhenTheListIsOld() async throws {
        defer { mac.stop() }
        try await mac.connect()
        try await mac.float(1)
        mac.sheets = [8]
        mac.listedAsHidden = [8]
        let sheet = CGRect(x: 60, y: 40, width: 200, height: 150)
        mac.windows.insert(WindowInfo(id: 8, pid: 900, layer: 0, alpha: 1, frame: sheet, isOnScreen: true), at: 0)
        try await eventually { mac.streams[8]?.state.withLock { !$0.aims.isEmpty } == true }
        #expect(mac.streams[8]?.state.withLock { $0.aims.map(\.area) } == [sheet])
    }

    @Test func aSheetIsCutOutOnceTheScreenIsListed() async throws {
        defer { mac.stop() }
        try await mac.connect()
        try await mac.float(1)
        mac.sheets = [8]
        mac.hasLostScreens = true
        try await Task.sleep(for: .milliseconds(700))
        let sheet = CGRect(x: 60, y: 40, width: 200, height: 150)
        mac.windows.insert(WindowInfo(id: 8, pid: 900, layer: 0, alpha: 1, frame: sheet, isOnScreen: true), at: 0)
        try await eventually { mac.streams[8]?.state.withLock { $0.aims.last?.area } == CGRect(origin: .zero, size: sheet.size) }
        // It doesn't move.
        mac.hasLostScreens = false
        try await eventually { mac.streams[8]?.state.withLock { $0.aims.last?.area } == sheet }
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
