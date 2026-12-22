import AppKit
import DriftCore
import Network
import Testing
@testable import DriftClient

/// Plays the remote Mac over a real encrypted connection.
final class FakeAgent {
    let code = PairingCode.random()
    private(set) var received: [Message] = []
    private(set) var chunks: [FileChunk] = []
    private(set) var peer: PeerConnection?
    private var listener: NWListener?

    func start() async throws -> NWEndpoint.Port {
        let listener = try NWListener(using: code.networkParameters(), on: .any)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] raw in
            let peer = PeerConnection(raw)
            peer.start()
            Task { @MainActor in
                self?.peer = peer
                for await event in peer.events {
                    if case .packet(.message(let message)) = event { self?.received.append(message) }
                    if case .packet(.file(let chunk)) = event { self?.chunks.append(chunk) }
                }
            }
        }
        listener.start(queue: .main)
        try await eventually { listener.port.map { $0.rawValue > 0 } ?? false }
        return try #require(listener.port)
    }

    func stop() {
        peer?.close()
        listener?.cancel()
    }
}

func eventually(_ condition: () -> Bool) async throws {
    for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    try #require(condition())
}

func temporaryFile() -> SecretFile<[SavedConnection]> {
    SecretFile(name: "test-\(UUID().uuidString)", directory: .temporaryDirectory)
}

@Suite(.serialized, .timeLimit(.minutes(1)))
struct ClientTests {
    private let agent = FakeAgent()
    private let model = ClientModel(file: temporaryFile(),
                                    clipboard: Clipboard(pasteboard: .withUniqueName()))
    private let editor = RemoteWindow(id: 1, app: "Editor", title: "Notes", frame: CGRect(x: 50, y: 60, width: 400, height: 300))

    private func connectAndFloat() async throws -> RemoteWindowController {
        _ = NSApplication.shared
        let port = try await agent.start()
        model.connect(to: SavedConnection(name: "Fake", route: .address(host: "127.0.0.1", port: port.rawValue), code: agent.code.formatted))
        try await eventually { agent.peer != nil && model.phase == .connected("Fake") }
        agent.peer?.send(.windows([editor]))
        try await eventually { model.windows == [editor] }
        model.toggle(editor)
        try await eventually { agent.received.contains(.startStream(windowID: 1)) }
        return try #require(model.controllers[1])
    }

    private func finish() {
        model.disconnect()
        agent.stop()
    }

    private func mouse(_ type: NSEvent.EventType, _ x: Double, _ y: Double, in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
                                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    private func key(_ characters: String, code: UInt16, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                      characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    @Test func floatsAWindowOfTheRemoteSizeAndForwardsClicks() async throws {
        defer { finish() }
        let controller = try await connectAndFloat()
        #expect(controller.window.frame.size == CGSize(width: 400, height: 300))
        let view = try #require(controller.view(for: 1))
        // AppKit's origin is bottom-left, the protocol's is top-left.
        view.mouseDown(with: try mouse(.leftMouseDown, 100, 225, in: controller.window))
        try await eventually {
            agent.received.contains(.mouse(MouseInput(windowID: 1, phase: .down, button: 0, position: CGPoint(x: 0.25, y: 0.25), clickCount: 1, modifiers: 0)))
        }
    }

    @Test func popupsAttachToTheirWindowAndGoAway() async throws {
        defer { finish() }
        let controller = try await connectAndFloat()
        let menu = Popup(id: 9, parentID: 1, frame: CGRect(x: 80, y: 100, width: 120, height: 90), offset: CGPoint(x: 30, y: 40), isMenu: true)
        agent.peer?.send(.popups([menu]))
        try await eventually { controller.popups[9] != nil }
        let parent = controller.window.frame
        let popup = try #require(controller.popups[9]).window
        #expect(popup.frame == CGRect(x: parent.minX + 30, y: parent.maxY - 40 - 90, width: 120, height: 90))
        #expect(!popup.canBecomeKey)
        agent.peer?.send(.popups([]))
        try await eventually { controller.popups.isEmpty }
        #expect(controller.window.childWindows?.isEmpty ?? true)
    }

    @Test func titleBarDragMovesTheLocalWindow() async throws {
        defer { finish() }
        let controller = try await connectAndFloat()
        let view = try #require(controller.view(for: 1))
        let start = controller.window.frame.origin
        view.mouseDown(with: try mouse(.leftMouseDown, 200, 290, in: controller.window))
        view.mouseDragged(with: try mouse(.leftMouseDragged, 210, 295, in: controller.window))
        agent.peer?.send(.windowDragStarted(windowID: 1))
        try await eventually { controller.window.frame.origin != start }
        #expect(controller.window.frame.origin == CGPoint(x: start.x + 10, y: start.y + 5))
        // The rest of the drag stays local.
        let sent = agent.received.count
        view.mouseDragged(with: try mouse(.leftMouseDragged, 205, 290, in: controller.window))
        view.mouseUp(with: try mouse(.leftMouseUp, 200, 290, in: controller.window))
        #expect(controller.window.frame.origin == CGPoint(x: start.x + 15, y: start.y + 5))
        #expect(!view.isMouseDown)
        try await Task.sleep(for: .milliseconds(50))
        #expect(!agent.received.dropFirst(sent).contains { if case .mouse = $0 { true } else { false } })
    }

    @Test func shortcutsCarryTheirLetterAndRelease() async throws {
        defer { finish() }
        let controller = try await connectAndFloat()
        let view = try #require(controller.view(for: 1))
        controller.window.makeFirstResponder(view)
        // Command-A on a French keyboard is key 12.
        #expect(view.performKeyEquivalent(with: try key("a", code: 12, flags: .command)))
        try await eventually {
            agent.received.contains { if case .key(let key) = $0 { key.keyCode == 12 && key.isDown && key.characters == "a" } else { false } }
                && agent.received.contains { if case .key(let key) = $0 { key.keyCode == 12 && !key.isDown } else { false } }
        }
    }

    @Test func typedTextIsSentAsTextAndReturnAsAKey() async throws {
        defer { finish() }
        let controller = try await connectAndFloat()
        let view = try #require(controller.view(for: 1))
        view.insertText("é👍", replacementRange: NSRange(location: NSNotFound, length: 0))
        view.keyDown(with: try key("\r", code: 36))
        try await eventually {
            agent.received.contains { if case .key(let key) = $0 { key.characters == "é👍" } else { false } }
                && agent.received.contains { if case .key(let key) = $0 { key.keyCode == 36 && key.isDown } else { false } }
        }
    }

    @Test func iconsAndThumbnailsArriveOnlyWhileTheListIsVisible() async throws {
        defer { finish() }
        _ = try await connectAndFloat()
        #expect(!agent.received.contains { if case .watchThumbnails(.some, _) = $0 { true } else { false } })
        model.isListVisible = true
        try await eventually { agent.received.contains { if case .watchThumbnails(.some, _) = $0 { true } else { false } } }

        let picture = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                                                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?
            .representation(using: .png, properties: [:]))
        agent.peer?.send(.appIcon(app: "Editor", png: picture))
        agent.peer?.send(.thumbnail(windowID: 1, jpeg: picture))
        agent.peer?.send(.thumbnail(windowID: 77, jpeg: picture))
        try await eventually { model.icons["Editor"] != nil && model.thumbnails[1] != nil }
        agent.peer?.send(.windows([]))
        try await eventually { model.thumbnails.isEmpty }

        model.isListVisible = false
        try await eventually { agent.received.contains(.watchThumbnails(width: nil)) }
    }

    /// The video layer doesn't clip itself, so black corners would show without the mask.
    @Test func pictureAndCornerMaskFollowTheWindow() async throws {
        defer { finish() }
        let controller = try await connectAndFloat()
        let layer = try #require(controller.view(for: 1)?.layer)
        agent.peer?.send(.cornerRadius(windowID: 1, points: 16))
        controller.window.setContentSize(CGSize(width: 300, height: 200))
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 200)
        func path() -> CGPath? { (layer.mask as? CAShapeLayer)?.path }
        try await eventually { path()?.boundingBox == bounds && path()?.contains(CGPoint(x: 1, y: 1)) == false }
        #expect(layer.sublayers?.first?.frame == bounds)
        #expect(path()?.contains(CGPoint(x: 150, y: 1)) == true)
    }

    @Test func selectsAllWindowsAndNone() async throws {
        defer { finish() }
        let controller = try await connectAndFloat()
        let second = RemoteWindow(id: 2, app: "Notes", title: "List", frame: CGRect(x: 0, y: 0, width: 300, height: 200), isOnScreen: true)
        agent.peer?.send(.windows(model.windows + [second]))
        try await eventually { model.windows.count == 2 }
        for window in model.windows { model.setFloating(window, true) }
        #expect(model.floating == Set(model.windows.map(\.id)))
        // The one that was open already stays as it is.
        #expect(model.controllers[1] === controller)
        for window in model.windows { model.setFloating(window, false) }
        #expect(model.floating.isEmpty)
    }

    @Test func quitsTheRemoteAppAndKeepsItsWindowUntilItIsGone() async throws {
        defer { finish() }
        _ = try await connectAndFloat()
        model.quit(app: model.windows[0].app)
        try await eventually { agent.received.contains(.quitApp(windowID: 1)) }
        #expect(model.floating == [1])
        agent.peer?.send(.windows([]))
        try await eventually { model.floating.isEmpty }
    }

    @Test func asksForSharperPicturesOnlyWhileTheListIsVisible() async throws {
        defer { finish() }
        _ = try await connectAndFloat()
        model.isListVisible = false
        model.thumbnailWidth = 512
        model.isListVisible = true
        try await eventually { agent.received.contains(.watchThumbnails(width: 512)) }
        model.thumbnailWidth = 768
        try await eventually { agent.received.contains(.watchThumbnails(width: 768)) }
        model.isListVisible = false
        try await eventually { agent.received.last == .watchThumbnails(width: nil) }
    }

    @Test func playsSoundOnlyWhileItIsOn() async throws {
        defer { finish() }
        var heard: [Sound] = []
        let sound = Sound(sampleRate: 48_000, samples: Data([1, 2, 3, 4]))
        model.playSound = { heard.append($0) }
        _ = try await connectAndFloat()
        try await eventually { agent.received.contains(.hearApps(true)) }
        agent.peer?.send(.sound(sound))
        try await eventually { heard == [sound] }
        model.hearsApps = false
        defer { model.hearsApps = true }
        try await eventually { agent.received.contains(.hearApps(false)) }
        // Still on its way when sound was turned off.
        agent.peer?.send(.sound(sound))
        agent.peer?.send(.windows([]))
        try await eventually { model.windows.isEmpty }
        #expect(heard.count == 1)
    }

    @Test func opensAnAppAndShowsItsWindow() async throws {
        defer { finish() }
        _ = try await connectAndFloat()
        model.loadApps()
        try await eventually { agent.received.contains(.requestApps) }
        let app = InstalledApp(id: "com.example.notes", name: "Notes")
        agent.peer?.send(.apps([app]))
        try await eventually { model.apps == [app] }
        model.open(app)
        try await eventually { agent.received.contains(.openApp(id: app.id)) }
        let window = RemoteWindow(id: 2, app: "Notes", title: "", frame: CGRect(x: 0, y: 0, width: 300, height: 200), isOnScreen: true)
        agent.peer?.send(.windows(model.windows + [window]))
        agent.peer?.send(.windowOpened(windowID: 2))
        try await eventually { model.floating == [1, 2] }
    }

    @Test func droppedFilesAreSentBeforeTheDrop() async throws {
        defer { finish() }
        _ = try await connectAndFloat()
        let file = URL.temporaryDirectory.appending(path: "driftpane-\(UUID().uuidString).txt")
        // More than one chunk.
        let content = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0) })
        try content.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        var progress: [Double?] = []
        model.files.upload([file], to: 1, at: CGPoint(x: 0.5, y: 0.25)) { progress.append($0) }
        try await eventually { agent.received.contains(.dropFiles(transferID: 1, windowID: 1, position: CGPoint(x: 0.5, y: 0.25))) }
        #expect(agent.received.contains(.transferStarted(id: 1, entries: [
            FileEntry(path: "0/\(file.lastPathComponent)", kind: .file(size: 300_000), permissions: 0o644)])))
        #expect(agent.chunks.reduce(Data()) { $0 + $1.data } == content)

        agent.peer?.send(.filesDropped(transferID: 1, problem: "The window didn't accept the files."))
        try await eventually { model.errorMessage != nil && progress.last == .some(nil) }
    }

    @Test func fetchesADraggedRemoteFile() async throws {
        defer { finish() }
        _ = try await connectAndFloat()
        let destination = URL.temporaryDirectory.appending(path: "driftpane-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: destination) }
        async let result: Void = model.files.download(dragID: 4, index: 0, to: destination)
        try await eventually { agent.received.contains(.requestFile(dragID: 4, index: 0, transferID: 1)) }
        agent.peer?.send(.transferStarted(id: 1, entries: [FileEntry(path: "0/remote.txt", kind: .file(size: 5))]))
        agent.peer?.send(.file(FileChunk(transferID: 1, entry: 0, data: Data("hello".utf8))))
        agent.peer?.send(.transferFinished(id: 1, problem: nil))
        try await result
        #expect(try String(contentsOf: destination, encoding: .utf8) == "hello")
    }

    @Test func aLostConnectionEndsADownload() async throws {
        defer { finish() }
        _ = try await connectAndFloat()
        let destination = URL.temporaryDirectory.appending(path: "driftpane-\(UUID().uuidString).txt")
        let result = Task { try await model.files.download(dragID: 4, index: 0, to: destination) }
        try await eventually { agent.received.contains(.requestFile(dragID: 4, index: 0, transferID: 1)) }
        model.disconnect()
        await #expect(throws: FileTransferError.disconnected) { try await result.value }
    }

    /// What window managers such as Panes do: a new size without a drag.
    @Test func resizingWithoutADragReachesTheAgentOnce() async throws {
        defer { finish() }
        let controller = try await connectAndFloat()
        controller.window.setContentSize(CGSize(width: 300, height: 200))
        controller.window.setContentSize(CGSize(width: 320, height: 240))
        func sizes() -> [CGSize] { agent.received.compactMap { if case .resize(_, let size) = $0 { size } else { nil } } }
        try await eventually { !sizes().isEmpty }
        #expect(sizes() == [CGSize(width: 320, height: 240)])
    }

    @Test func staysInTheSpaceAWindowManagerGaveIt() async throws {
        defer { finish() }
        let window = try await connectAndFloat().window
        window.setContentSize(CGSize(width: 300, height: 200))
        try await eventually { agent.received.contains(.resize(windowID: 1, size: CGSize(width: 300, height: 200))) }
        // The app doesn't go below 400 × 250.
        var editor = editor
        editor.frame.size = CGSize(width: 400, height: 250)
        agent.peer?.send(.windows([editor]))
        try await eventually { model.windows == [editor] }
        #expect(window.frame.size == CGSize(width: 300, height: 187.5) || window.frame.size == CGSize(width: 300, height: 188))
        // Given enough space, it's back to its real size.
        window.setContentSize(CGSize(width: 500, height: 300))
        try await eventually { agent.received.contains(.resize(windowID: 1, size: CGSize(width: 500, height: 300))) }
        editor.frame.size = CGSize(width: 500, height: 300)
        agent.peer?.send(.windows([editor]))
        try await eventually { model.windows == [editor] }
        #expect(window.frame.size == CGSize(width: 500, height: 300))
    }

    @Test func overviewShowsTheAppsWindowsAndOpensOne() async throws {
        defer { finish() }
        _ = try await connectAndFloat()
        let second = RemoteWindow(id: 2, app: "Editor", title: "Draft", frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        let other = RemoteWindow(id: 3, app: "Browser", title: "Page", frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        let screen = RemoteWindow(id: RemoteWindow.screenID(0), app: "Whole Screen", title: "", frame: CGRect(x: 0, y: 0, width: 1600, height: 900))
        agent.peer?.send(.windows([screen, editor, second, other]))
        try await eventually { model.windows.count == 4 }
        #expect(model.overview(of: "Editor").map(\.id) == [1, 2])
        #expect(model.overview(of: nil).map(\.id) == [3, 1, 2])
        model.overviewApp = "Editor"
        model.isOverviewShown = true
        try await eventually { agent.received.contains(.watchThumbnails(width: 768, app: "Editor")) }
        model.isOverviewShown = false
        try await eventually { agent.received.contains(.watchThumbnails(width: nil)) }
        model.bringToFront(second)
        #expect(model.floating == [1, 2])
    }

    @Test func overviewShortcutStaysHere() async throws {
        defer { finish() }
        let window = try await connectAndFloat().window
        func press(_ flags: NSEvent.ModifierFlags) throws -> Bool {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                                                      context: nil, characters: "\u{F701}", charactersIgnoringModifiers: "\u{F701}", isARepeat: false, keyCode: 125))
            return window.contentView!.performKeyEquivalent(with: event)
        }
        #expect(try !press([.control, .option, .function, .numericPad]))
        #expect(try press([.command, .function, .numericPad]))
    }

    @Test func zoomFillsTheScreenAndGoesBack() async throws {
        defer { finish() }
        let window = try await connectAndFloat().window
        let before = window.frame, usable = try #require(window.screen ?? .main).visibleFrame
        agent.peer?.send(.windowZoomed(windowID: 1))
        try await eventually { window.frame == usable }
        try await eventually { agent.received.contains(.resize(windowID: 1, size: usable.size)) }
        // The app stops a little short.
        var editor = editor
        editor.frame.size = CGSize(width: usable.width - 7, height: usable.height - 2)
        agent.peer?.send(.windows([editor]))
        try await eventually { window.frame.size == editor.frame.size }
        agent.peer?.send(.windowZoomed(windowID: 1))
        try await eventually { window.frame == before }
    }

    @Test func wholeScreenKeepsItsShapeAndIsNeverResized() async throws {
        defer { finish() }
        _ = try await connectAndFloat()
        let screen = RemoteWindow(id: RemoteWindow.screenID(0), app: "Whole Screen", title: "Display", frame: CGRect(x: 0, y: 0, width: 1600, height: 900))
        let other = RemoteWindow(id: 9, app: "browser", title: "Page", frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        agent.peer?.send(.windows([editor, screen, other]))
        try await eventually { model.groups.map(\.app) == ["Whole Screen", "browser", "Editor"] }
        model.showWholeScreen()
        let controller = try #require(model.controllers[screen.id])
        #expect(controller.window.styleMask.contains(.titled))
        controller.window.setContentSize(CGSize(width: 800, height: 600))
        controller.window.contentView?.layoutSubtreeIfNeeded()
        #expect(controller.view(for: screen.id)?.frame == CGRect(x: 0, y: 75, width: 800, height: 450))
        try await Task.sleep(for: .milliseconds(300))
        #expect(!agent.received.contains { if case .resize = $0 { true } else { false } })
        // Its menus are in the picture.
        #expect(!agent.received.contains(.requestMenu(windowID: screen.id)))
    }

    @Test func newWindowsOfTheSameAppFloatAndClosedOnesGo() async throws {
        defer { finish() }
        _ = try await connectAndFloat()
        let second = RemoteWindow(id: 2, app: "Editor", title: "Alert", frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        agent.peer?.send(.windows([editor, second]))
        agent.peer?.send(.windowOpened(windowID: 2))
        try await eventually { model.floating == [1, 2] }
        agent.peer?.send(.windows([second]))
        try await eventually { model.floating == [2] }
    }
}

@Suite(.serialized, .timeLimit(.minutes(1)))
struct ConnectionListTests {
    @Test func listIsSavedEditedAndDeleted() {
        let file = temporaryFile()
        let model = ClientModel(file: file)
        var office = SavedConnection(name: "Office", route: .ssh(destination: "me@office", port: 2222), code: "A")
        model.save(office)
        model.save(SavedConnection(name: "Lab", route: .address(host: "10.0.0.5", port: 47800), code: "B"))
        office.name = "Office Mac"
        model.save(office)
        #expect(ClientModel(file: file).connections.map(\.name) == ["Office Mac", "Lab"])
        #expect(ClientModel(file: file).connections.first == office)
        model.delete(office)
        #expect(ClientModel(file: file).connections.map(\.name) == ["Lab"])
    }

    @Test func sshArguments() throws {
        let arguments = try SSHTunnel.arguments(destination: "me@office", port: 2222, localPort: 5000)
        #expect(arguments.suffix(6) == ["-p", "2222", "-L", "127.0.0.1:5000:127.0.0.1:47800", "--", "me@office"])
        #expect(try !SSHTunnel.arguments(destination: "office", port: nil, localPort: 5000).contains("-p"))
        #expect(try SSHTunnel.arguments(destination: "office", port: nil, agentPort: 50000, localPort: 5000).contains("127.0.0.1:5000:127.0.0.1:50000"))
    }

    @Test func screenSharingAddresses() throws {
        #expect(try ScreenSharing.url(host: "10.0.0.5").absoluteString == "vnc://10.0.0.5")
        #expect(try ScreenSharing.url(host: "fd00::1").absoluteString == "vnc://[fd00::1]")
    }

    @Test func editorKeepsTheAgentPort() throws {
        var draft = ConnectionDraft()
        draft.kind = .ssh
        draft.host = "office"
        draft.code = PairingCode.random().value
        #expect(draft.connection?.route == .ssh(destination: "office", port: nil, agentPort: nil))
        draft.agentPort = "50000"
        let connection = try #require(draft.connection)
        #expect(connection.route == .ssh(destination: "office", port: nil, agentPort: 50000))
        #expect(ConnectionDraft(connection).connection == connection)
        draft.agentPort = "80"
        #expect(draft.connection == nil)
    }

    /// Lists saved before the agent port existed must keep loading.
    @Test func readsConnectionsWithoutAnAgentPort() throws {
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"A","code":"B","route":{"ssh":{"destination":"office"}}}"#
        let connection = try JSONDecoder().decode(SavedConnection.self, from: Data(old.utf8))
        #expect(connection.route == .ssh(destination: "office", port: nil, agentPort: nil))
    }

    /// Forwards in the user's config that can't be set up must not end the tunnel.
    @Test func sshToleratesOtherForwardsFailing() throws {
        #expect(try SSHTunnel.arguments(destination: "office", port: nil, localPort: 5000).contains("ExitOnForwardFailure=no"))
    }

    /// Opt-in: connects to a saved connection by name and reports what the agent allows. Prints no window titles.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DRIFTPANE_CONNECT"] != nil))
    func connectsToARealAgent() async throws {
        let environment = ProcessInfo.processInfo.environment
        let name = try #require(environment["DRIFTPANE_CONNECT"])
        let model = ClientModel(clipboard: Clipboard(pasteboard: .withUniqueName()))
        var connection = try #require(model.connections.first { $0.name == name })
        if case .ssh(let destination, let port, _) = connection.route, let agentPort = environment["DRIFTPANE_AGENT_PORT"].flatMap({ UInt16($0) }) {
            connection.route = .ssh(destination: destination, port: port, agentPort: agentPort)
        }
        model.isListVisible = true
        model.connect(to: connection)
        for _ in 0..<300 where model.status == nil && model.errorMessage == nil { try await Task.sleep(for: .milliseconds(100)) }
        try await Task.sleep(for: .seconds(5))
        print("LIVE phase=\(model.phase) status=\(String(describing: model.status)) windows=\(model.windows.count) (on screen \(model.windows.count { $0.isOnScreen })) thumbnails=\(model.thumbnails.count) icons=\(model.icons.count) error=\(model.errorMessage ?? "none")")
        #expect(model.phase == .connected(name))
        model.disconnect()
    }

    @Test(arguments: [("WhatsApp", "WhatsApp"), ("\u{200E}WhatsApp", "WhatsApp"), ("../../x", "x"), ("../..", "Remote App"), ("", "Remote App")])
    func dockIconNamesStayInTheirFolder(app: String, name: String) {
        #expect(DockIcons.fileName(for: app) == name)
    }

    /// Opt-in: puts a real icon in the Dock and clicks it. Needs Accessibility and the path of a built client.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DRIFTPANE_DOCK"] != nil))
    func dockIconReportsClicksAndLeaves() async throws {
        let dockPID = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first).processIdentifier
        var clicked: [String] = [], quit: [String] = []
        let dock = DockIcons(executable: URL(filePath: ProcessInfo.processInfo.environment["DRIFTPANE_DOCK"]!)) { clicked.append($0) } onQuit: { quit.append($0) } onStop: { _ in }
        func item() -> AXUIElement? {
            func children(_ element: AXUIElement) -> [AXUIElement] {
                var value: CFTypeRef?
                AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value)
                return value as? [AXUIElement] ?? []
            }
            return children(AXUIElementCreateApplication(dockPID)).flatMap(children).first {
                var title: CFTypeRef?
                AXUIElementCopyAttributeValue($0, kAXTitleAttribute as CFString, &title)
                return title as? String == "Driftpane Dock Test"
            }
        }
        dock.show(["Driftpane Dock Test": NSWorkspace.shared.icon(forFile: "/System/Applications/Notes.app")])
        try await eventually { item() != nil }
        try await Task.sleep(for: .milliseconds(1500))
        #expect(clicked.isEmpty)
        AXUIElementPerformAction(try #require(item()), kAXPressAction as CFString)
        try await eventually { clicked.contains("Driftpane Dock Test") }
        // Quitting is up to the remote app, so the icon stays.
        let helper = try #require(NSWorkspace.shared.runningApplications.first { $0.localizedName == "Driftpane Dock Test" })
        helper.terminate()
        try await eventually { quit == ["Driftpane Dock Test"] }
        #expect(!helper.isTerminated)
        dock.show([:])
        try await eventually { item() == nil }
    }

    /// Opt-in: clicks into the window whose title contains DRIFTPANE_TYPE_INTO, types a line and saves with Command-S.
    /// Point it at a scratch document only.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DRIFTPANE_TYPE_INTO"] != nil))
    func typesIntoARealWindow() async throws {
        _ = NSApplication.shared
        let environment = ProcessInfo.processInfo.environment
        let title = try #require(environment["DRIFTPANE_TYPE_INTO"])
        var connection = try #require(ClientModel().connections.first { $0.name == environment["DRIFTPANE_CONNECT"] })
        if case .ssh(let destination, let port, _) = connection.route {
            connection.route = .ssh(destination: destination, port: port, agentPort: environment["DRIFTPANE_AGENT_PORT"].flatMap { UInt16($0) })
        }
        let model = ClientModel(clipboard: Clipboard(pasteboard: .withUniqueName()))
        defer { model.disconnect() }
        model.connect(to: connection)
        for _ in 0..<200 where !model.windows.contains(where: { $0.title.contains(title) }) { try await Task.sleep(for: .milliseconds(100)) }
        print("LIVE status=\(String(describing: model.status)) windows=\(model.windows.count) error=\(model.errorMessage ?? "none")")
        let target = try #require(model.windows.first { $0.title.contains(title) })
        model.toggle(target)
        let controller = try #require(model.controllers[target.id])
        let view = try #require(controller.view(for: target.id))
        try await Task.sleep(for: .seconds(2))
        let window = controller.window
        window.makeFirstResponder(view)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: CGPoint(x: window.frame.width / 2, y: window.frame.height / 3), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
        }
        try await Task.sleep(for: .milliseconds(500))
        view.insertText("Typed from the other Mac: é 👍", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(500))
        let save = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
                                                 context: nil, characters: "s", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1))
        #expect(view.performKeyEquivalent(with: save))
        try await Task.sleep(for: .seconds(2))
    }

    @Test(arguments: ["-oProxyCommand=touch /tmp/x", "", "host extra"])
    func refusesDestinationsThatCouldBeOptions(destination: String) {
        #expect(throws: SSHTunnel.Failure.self) { try SSHTunnel.arguments(destination: destination, port: nil, localPort: 1) }
    }

    /// The real `ssh`, against a port where nothing listens.
    @Test func reportsWhySSHFailed() async throws {
        let model = ClientModel(file: temporaryFile())
        model.connect(to: SavedConnection(name: "Nowhere", route: .ssh(destination: "127.0.0.1", port: 1), code: PairingCode.random().value))
        try await eventually { model.errorMessage != nil }
        #expect(model.errorMessage?.contains("Connection refused") == true)
        #expect(model.phase == .disconnected)
    }

    /// Stands in for `ssh` with a script that forwards the port the way `-L` does.
    @Test func connectsThroughATunnelAndClosesIt() async throws {
        let agent = FakeAgent()
        let port = try await agent.start()
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appending(path: "ssh")
        try """
        #!/usr/bin/python3
        import os, socket, sys, threading
        open("\(folder.path)/pid", "w").write(str(os.getpid()))
        local = int(sys.argv[sys.argv.index("-L") + 1].split(":")[1])
        def pump(a, b):
            try:
                while data := a.recv(65536): b.sendall(data)
                b.shutdown(socket.SHUT_WR)
            except OSError: pass
        server = socket.create_server(("127.0.0.1", local))
        while True:
            near = server.accept()[0]
            far = socket.create_connection(("127.0.0.1", \(port.rawValue)))
            for pair in ((near, far), (far, near)): threading.Thread(target=pump, args=pair, daemon=True).start()
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let model = ClientModel(file: temporaryFile(), sshExecutable: script)
        model.connect(to: SavedConnection(name: "Tunnel", route: .ssh(destination: "office", port: nil), code: agent.code.value))
        try await eventually { model.phase == .connected("Tunnel") }
        let pid = try #require(pid_t(String(contentsOf: folder.appending(path: "pid"), encoding: .utf8)))
        #expect(kill(pid, 0) == 0)
        // Screen Sharing gets a tunnel of its own, always on the same port, and only one.
        var opened: [URL] = []
        let sharing = ScreenSharing(sshExecutable: script) { opened.append($0) }
        let connection = SavedConnection(name: "Tunnel", route: .ssh(destination: "me@office", port: nil), code: "")
        try await sharing.show(connection, found: nil)
        try await sharing.show(connection, found: nil)
        let expected = "vnc://me@127.0.0.1:\(ScreenSharing.localPort(for: connection.id))"
        #expect(opened.map(\.absoluteString) == [expected, expected])
        sharing.stop()
        model.disconnect()
        try await eventually { kill(pid, 0) != 0 }
        agent.stop()
    }
}

struct MenuMirrorTests {
    private let main: NSMenu = {
        let menu = NSMenu()
        for title in ["Driftpane", "Edit"] { menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = NSMenu(title: title) }
        return menu
    }()
    private func entries(canCopy: Bool) -> [MenuEntry] {
        [MenuEntry(title: "Apple", children: []), MenuEntry(title: "Editor", children: []),
         MenuEntry(title: "Edit", children: [MenuEntry(title: "Undo"), MenuEntry(title: ""), MenuEntry(title: "Copy", isEnabled: canCopy)])]
    }

    @Test func showsRemoteMenusThenRestoresLocalOnes() throws {
        let mirror = MenuMirror(mainMenu: main, keeping: 1)
        var picked: ([Int], String)?
        mirror.onPick = { picked = ($0, $1) }
        mirror.show(entries(canCopy: false))
        #expect(main.items.map(\.title) == ["Driftpane", "Editor", "Edit"])
        let edit = try #require(main.items[2].submenu)
        #expect(edit.items[1].isSeparatorItem)
        #expect(!edit.items[2].isEnabled)

        mirror.show(entries(canCopy: true))
        #expect(main.items[2].submenu === edit, "Same structure must update in place")
        edit.performActionForItem(at: 2)
        #expect(picked?.0 == [2, 2])
        #expect(picked?.1 == "Copy")

        mirror.restoreLocalMenus()
        #expect(main.items.map(\.title) == ["Driftpane", "Edit"])
        mirror.restoreLocalMenus()
        #expect(main.items.count == 2)
    }
}

@Suite struct DockPlaceTests {
    private let screen = CGRect(x: 0, y: 0, width: 1600, height: 1000)

    @Test func pointsAwayFromTheDockOnEverySide() {
        let bottom = DockPlace(pointer: CGPoint(x: 800, y: 30), screen: screen, usable: CGRect(x: 0, y: 80, width: 1600, height: 890))
        #expect(bottom.edge == .maxY && bottom.point == CGPoint(x: 800, y: 80))
        let left = DockPlace(pointer: CGPoint(x: 30, y: 500), screen: screen, usable: CGRect(x: 80, y: 0, width: 1520, height: 970))
        #expect(left.edge == .maxX && left.point == CGPoint(x: 80, y: 500))
        let right = DockPlace(pointer: CGPoint(x: 1570, y: 500), screen: screen, usable: CGRect(x: 0, y: 0, width: 1520, height: 970))
        #expect(right.edge == .minX && right.point == CGPoint(x: 1520, y: 500))
    }

    @Test func guessesTheNearestSideWhenTheDockHides() {
        let place = DockPlace(pointer: CGPoint(x: 700, y: 25), screen: screen, usable: CGRect(x: 0, y: 0, width: 1600, height: 970))
        #expect(place.edge == .maxY && place.point == CGPoint(x: 700, y: 70))
    }
}
