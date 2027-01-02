import AppKit
import CoreMedia
import CoreVideo
import DriftCore
import Network
import SwiftUI
import Testing
@testable import DriftClient

/// Plays the remote Mac over a real encrypted connection.
final class FakeAgent {
    let code = PairingCode.random()
    private(set) var received: [ClientMessage] = []
    private(set) var shared: [SharedMessage] = []
    private(set) var chunks: [FileChunk] = []
    private(set) var sounds: [Sound] = []
    private(set) var peer: PeerConnection?
    private var listener: NWListener?

    func start(on port: NWEndpoint.Port = .any) async throws -> NWEndpoint.Port {
        let listener = try NWListener(using: PeerKey.accepting([code.key]), on: port)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] raw in
            let peer = PeerConnection(raw)
            peer.start()
            Task { @MainActor in
                self?.peer = peer
                for await event in peer.events {
                    if case .packet(.message(.client(let message))) = event { self?.received.append(message) }
                    if case .packet(.message(.shared(let message))) = event { self?.shared.append(message) }
                    if case .packet(.sound(let sound)) = event { self?.sounds.append(sound) }
                    if case .packet(.file(let chunk)) = event {
                        self?.chunks.append(chunk)
                        peer.handled(chunk)
                    }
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
    for _ in 0..<2000 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    try #require(condition())
}

/// Without the name, the user and the wake addresses.
private func describe(_ status: AgentStatus?) -> String {
    guard let status else { return "none" }
    return "version \(status.version ?? 0), captures \(status.canCapture), controls \(status.canControl), locked \(status.isLocked == true)"
}

func temporaryFile() -> SecretFile<[SavedConnection]> {
    SecretFile(name: "test-\(UUID().uuidString)", directory: .temporaryDirectory)
}

@Suite(.serialized, .timeLimit(.minutes(1)))
struct ClientTests {
    private let agent = FakeAgent()
    private let pasteboard: NSPasteboard
    private let model: ClientModel
    private let editor = RemoteWindow(id: 1, app: "Editor", title: "Notes", frame: CGRect(x: 50, y: 60, width: 400, height: 300))

    init() {
        pasteboard = .withUniqueName()
        model = ClientModel(store: ConnectionStore(file: temporaryFile()), clipboard: Clipboard(pasteboard: pasteboard))
    }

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

    @Test func theMenuBarSlidesOutAndBringsItsMenus() async throws {
        defer { finish() }
        _ = try await connectAndFloat()
        agent.peer?.send(.status(AgentStatus(name: "Fake", canCapture: true, canControl: true)))
        try await eventually { model.status != nil }
        #expect(model.menuBar == nil)
        model.showsMenuBar = true
        let strip = try #require(model.menuBar), screen = try #require(NSScreen.main)
        let icons = RemoteWindow.menuBarID
        strip.slideOut(at: EdgePlace(screen: screen, side: .maxY, pointer: screen.frame.origin, depth: screen.frame.maxY - screen.visibleFrame.maxY))
        try await eventually { agent.received.contains(.startStream(windowID: icons)) }
        #expect(strip.shownMessage == "Loading…")
        agent.peer?.send(.menuBar(icons: nil))
        try await eventually { strip.shownMessage == "No menu bar there right now" }
        agent.peer?.send(.menuBar(icons: CGSize(width: 300, height: 30)))
        try await eventually { strip.shownMessage == "Loading…" }
        try await Task.sleep(for: .milliseconds(300))
        // At the right end, whatever its width.
        #expect(abs(strip.panelFrame.maxX - (screen.frame.maxX - 8)) <= 1)
        agent.peer?.send(.popups([Popup(id: 9, parentID: icons, frame: CGRect(x: 700, y: 30, width: 200, height: 300), offset: CGPoint(x: 0, y: 30), isMenu: true),
                                  Popup(id: 8, parentID: 1, frame: .zero, offset: .zero)]))
        try await eventually { strip.popupFrames.count == 1 }
        #expect(abs(strip.popupFrames[0].maxY - strip.panelFrame.minY) <= 5 && strip.hasMenus)
        agent.peer?.send(.popups([Popup(id: 10, parentID: icons, frame: CGRect(x: 625, y: -45, width: 350, height: 450), offset: CGPoint(x: -75, y: -45), isMenu: true, margin: 75)]))
        try await eventually { strip.popupFrames.first?.size == CGSize(width: 200, height: 300) }
        #expect(abs(strip.popupFrames[0].maxY - strip.panelFrame.minY) <= 5)
        // Something was chosen: it stays out for what comes of it, and an app's window is shown.
        agent.peer?.send(.popups([]))
        try await eventually { !strip.hasMenus }
        #expect(strip.isInUse)
        agent.peer?.send(.windows([RemoteWindow(id: 77, app: "Chosen", title: "Settings", frame: CGRect(x: 0, y: 0, width: 300, height: 200))]))
        agent.peer?.send(.windowOpened(windowID: 77))
        try await eventually { model.floating.contains(77) }
        agent.peer?.send(.popups([Popup(id: 11, parentID: icons, frame: CGRect(x: 700, y: 34, width: 200, height: 150), offset: CGPoint(x: 0, y: 34), isMenu: true)]))
        try await eventually { strip.hasMenus }
        agent.peer?.send(.status(AgentStatus(name: "Fake", canCapture: true, canControl: true, isLocked: true)))
        try await eventually { strip.shownMessage == "Locked" }
        strip.slideIn()
        try await eventually { agent.received.contains(.closeMenus) }
        #expect(!agent.received.contains(.stopStream(windowID: icons)))
        model.showsMenuBar = false
        try await eventually { agent.received.contains(.stopStream(windowID: icons)) }
        #expect(model.menuBar == nil)
    }

    @Test func theDockSlidesOutAndOpensApps() async throws {
        defer { finish() }
        _ = try await connectAndFloat()
        agent.peer?.send(.status(AgentStatus(name: "Fake", canCapture: true, canControl: true)))
        try await eventually { model.status != nil }
        model.showsDock = true
        let strip = try #require(model.dockStrip), screen = try #require(NSScreen.main)
        #expect(strip.shownMessage == "Loading…")
        try await eventually { agent.received.contains(.requestApps) }
        agent.peer?.send(.apps([InstalledApp(id: "chess", name: "Chess", isInDock: true, dockPosition: 1), InstalledApp(id: "other", name: "Other", isInDock: false),
                                InstalledApp(id: "editor", name: "Editor", isRunning: true, isInDock: true, dockPosition: 0)]))
        try await eventually { strip.shownApps == ["editor", "chess"] && strip.shownMessage == nil }
        strip.slideOut(at: EdgePlace(screen: screen, side: .minY, pointer: CGPoint(x: screen.frame.minX, y: screen.frame.minY), depth: 120))
        #expect(abs(strip.frame.midX - screen.frame.midX) <= 1 && strip.frame.minY == screen.frame.minY + 120)
        #expect(agent.received.filter { $0 == .requestApps }.count == 1)
        // Once it's out and laid out.
        try await eventually {
            if let tile = strip.tileFrame("chess") { strip.pointerMoved(to: CGPoint(x: strip.frame.minX + tile.midX, y: strip.frame.minY + tile.midY)) }
            return strip.shownLabel == "Chess"
        }
        // What is here comes forward, without asking the other Mac.
        var isDone = false
        model.onDockDone = { isDone = true }
        strip.press("editor")
        #expect(isDone && strip.openingApps.isEmpty)
        strip.press("chess")
        #expect(strip.openingApps == ["chess"])
        try await eventually { agent.received.contains(.openApp(id: "chess")) }
        #expect(!agent.received.contains(.openApp(id: "editor")))
        agent.peer?.send(.windows([editor, RemoteWindow(id: 5, app: "Chess", title: "Game", frame: CGRect(x: 0, y: 0, width: 300, height: 200))]))
        agent.peer?.send(.windowOpened(windowID: 5))
        try await eventually { model.floating.contains(5) && strip.openingApps.isEmpty }
        agent.peer?.send(.status(AgentStatus(name: "Fake", canCapture: true, canControl: true, isLocked: true)))
        try await eventually { strip.shownMessage == "Locked" }
        let count = agent.received.filter { $0 == .openApp(id: "chess") }.count
        strip.press("chess")
        #expect(agent.received.filter { $0 == .openApp(id: "chess") }.count == count)
        strip.slideIn()
        #expect(strip.shownLabel == nil && strip.frames.isEmpty)
        model.showsDock = false
        #expect(model.dockStrip == nil)
    }

    @Test func aRightClickInTheDockHasTheAppsWindows() async throws {
        defer { finish() }
        _ = try await connectAndFloat()
        agent.peer?.send(.status(AgentStatus(name: "Fake", canCapture: true, canControl: true)))
        try await eventually { model.status != nil }
        model.showsDock = true
        let strip = try #require(model.dockStrip)
        var done = 0
        model.onDockDone = { done += 1 }
        agent.peer?.send(.apps([InstalledApp(id: "editor", name: "Editor", isRunning: true, isInDock: true, dockPosition: 0), InstalledApp(id: "chess", name: "Chess", isInDock: true, dockPosition: 1)]))
        agent.peer?.send(.windows([editor] + [2, 3].map { RemoteWindow(id: $0, app: "Editor", title: "Draft \($0)", frame: CGRect(x: 0, y: 0, width: 300, height: 200)) }))
        try await eventually { strip.shownApps == ["editor", "chess"] && model.windows.count == 3 }
        func titles(_ id: String) -> [String]? { strip.menu(of: id)?.items.map { $0.isSeparatorItem ? "-" : $0.title } }
        func pick(_ title: String, of id: String) throws {
            let menu = try #require(strip.menu(of: id))
            menu.performActionForItem(at: menu.indexOfItem(withTitle: title))
        }
        #expect(titles("editor") == ["Notes", "Draft 2", "Draft 3", "-", "Show All Windows", "New Window", "-", "Quit"])
        #expect(strip.menu(of: "editor")?.items.map(\.state).prefix(3) == [.on, .off, .off])
        #expect(titles("chess") == ["Open"])

        try pick("Draft 2", of: "editor")
        #expect(model.floating == [1, 2] && done == 1)
        try pick("Show All Windows", of: "editor")
        #expect(model.floating == [1, 2, 3] && done == 2)
        try pick("New Window", of: "editor")
        #expect(strip.openingApps == ["editor"] && done == 3)
        try await eventually { agent.received.contains(.newWindow(appID: "editor")) }
        agent.peer?.send(.appFailed(name: "Editor", reason: "None came."))
        try await eventually { strip.openingApps.isEmpty && model.errorMessage == "Editor didn't open a window. None came." }
        try pick("Quit", of: "editor")
        try await eventually { agent.received.contains(.quitRunningApp(appID: "editor")) }
        try pick("Open", of: "chess")
        try await eventually { agent.received.contains(.openApp(id: "chess")) }

        #expect(!strip.isInUse)
        agent.peer?.send(.status(AgentStatus(name: "Fake", canCapture: true, canControl: true, isLocked: true)))
        try await eventually { strip.shownMessage == "Locked" }
        #expect(strip.menu(of: "editor") == nil)
        agent.peer?.send(.status(AgentStatus(name: "Fake", canCapture: true, canControl: true, version: 17)))
        try await eventually { strip.shownMessage == nil }
        #expect(titles("editor") == ["Notes", "Draft 2", "Draft 3", "-", "Show All Windows"])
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
        // The rim macOS puts around menus isn't shown, but it's part of the picture that clicks are counted in.
        let rimmed = Popup(id: 10, parentID: 1, frame: CGRect(x: 5, y: 25, width: 300, height: 250), offset: CGPoint(x: -45, y: -35), isMenu: true, margin: 75)
        agent.peer?.send(.popups([rimmed]))
        try await eventually { controller.popups[10] != nil }
        let entry = try #require(controller.popups[10])
        #expect(entry.window.frame == CGRect(x: parent.minX + 30, y: parent.maxY - 40 - 100, width: 150, height: 100))
        entry.view.mouseDown(with: try mouse(.leftMouseDown, 0, 100, in: entry.window))
        try await eventually {
            agent.received.contains(.mouse(MouseInput(windowID: 10, phase: .down, button: 0, position: CGPoint(x: 0.25, y: 0.3), clickCount: 1, modifiers: 0)))
        }
        agent.peer?.send(.popups([]))
        try await eventually { controller.popups.isEmpty }
        #expect(controller.window.childWindows ?? [] == [controller.halo])
    }

    @Test func theHaloKnowsWhereItCannotBeSeen() {
        let screen = CGRect(x: 0, y: 0, width: 1600, height: 1000), usable = CGRect(x: 0, y: 80, width: 1600, height: 890)
        #expect(CoveredSides(of: usable, on: screen, usable: usable) == [.top, .left, .right])
        #expect(CoveredSides(of: CGRect(x: 0, y: 0, width: 800, height: 970), on: screen, usable: usable) == [.top, .bottom, .left])
        #expect(CoveredSides(of: usable.insetBy(dx: 10, dy: 10), on: screen, usable: usable) == [])
    }

    @Test func theLineInsideAWindowThinsOutInTheCorners() {
        let window = CGRect(x: 0, y: 0, width: 400, height: 300)
        /// Counted from the arc of the top left corner inwards, at an angle from straight up.
        func thickness(_ sides: CoveredSides, _ degrees: Double) -> Double {
            let line = sides.line(in: window, radius: 26, width: 2), angle = degrees * .pi / 180
            return Double((0..<80).count { step in
                let distance = 26 - (Double(step) + 0.5) / 20
                return line.contains(CGPoint(x: 26 - sin(angle) * distance, y: 274 + cos(angle) * distance))
            }) / 20
        }
        #expect(abs(thickness(.top, 0) - 2) < 0.1 && (0.5...1.3).contains(thickness(.top, 20)) && thickness(.top, 45) < 0.3 && thickness(.top, 80) == 0)
        // Along both sides it's the same all the way.
        #expect([0, 30, 45, 90].allSatisfy { abs(thickness([.top, .left], $0) - 2) < 0.1 })
        let line = CoveredSides.top.line(in: window, radius: 26, width: 2)
        #expect(line.contains(CGPoint(x: 200, y: 299)) && !line.contains(CGPoint(x: 1, y: 150)) && !line.contains(CGPoint(x: 200, y: 1)))
        #expect(CoveredSides.top.line(in: window, radius: 0, width: 2).contains(CGPoint(x: 1, y: 299)))
    }

    @Test func aHaloInTheColorOfTheConnectionFollowsTheWindow() async throws {
        defer { finish() }
        let macs = Macs(store: model.store)
        macs.add(model)
        let controller = try await connectAndFloat()
        let window = controller.window, reach: CGFloat = 60
        let halo = try #require(controller.halo)
        #expect(halo.isVisible && halo.ignoresMouseEvents && !halo.canBecomeKey && halo.style == HaloStyle(color: model.color))
        #expect(halo.frame == window.frame.insetBy(dx: -reach, dy: -reach))
        window.setFrame(window.frame.insetBy(dx: 20, dy: 10).offsetBy(dx: 15, dy: 5), display: true)
        #expect(halo.frame == window.frame.insetBy(dx: -reach, dy: -reach))
        window.setFrameOrigin(CGPoint(x: window.frame.minX + 30, y: window.frame.minY))
        #expect(halo.frame == window.frame.insetBy(dx: -reach, dy: -reach))
        #expect(halo.covered == [])
        let screen = try #require(window.screen)
        window.setFrameOrigin(CGPoint(x: window.frame.minX, y: screen.visibleFrame.maxY - window.frame.height))
        #expect(halo.covered == .top)
        // The editor's changes show at once.
        var connection = SavedConnection(id: try #require(model.id), name: "Fake", route: .address(host: "127.0.0.1", port: 1), code: agent.code.value, color: .purple)
        model.store.save(connection)
        #expect(controller.halo === halo && halo.style.color == .purple)
        // Also while its slider moves, and back if that is canceled.
        model.store.haloPreview = (connection.id, HaloStyle(color: .purple, size: .border))
        #expect(halo.frame == window.frame.insetBy(dx: -2, dy: -2))
        model.store.haloPreview = (connection.id, nil)
        #expect(controller.halo == nil)
        model.store.haloPreview = nil
        #expect(controller.halo?.frame == window.frame.insetBy(dx: -reach, dy: -reach))
        connection.haloSize = .off
        model.store.save(connection)
        #expect(controller.halo == nil && !halo.isVisible)
        connection.haloSize = .small
        model.store.save(connection)
        let last = try #require(controller.halo)
        #expect(last.isVisible && last.frame == window.frame.insetBy(dx: -30, dy: -30))
        controller.close()
        #expect(!last.isVisible)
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
        // The rest of the drag stays local. What came before may still be on its way.
        func mouseInputs() -> Int { agent.received.count { if case .mouse = $0 { true } else { false } } }
        try await eventually { mouseInputs() >= 2 }
        let sent = mouseInputs()
        view.mouseDragged(with: try mouse(.leftMouseDragged, 205, 290, in: controller.window))
        view.mouseUp(with: try mouse(.leftMouseUp, 200, 290, in: controller.window))
        #expect(controller.window.frame.origin == CGPoint(x: start.x + 15, y: start.y + 5))
        #expect(!view.isMouseDown)
        try await Task.sleep(for: .milliseconds(50))
        #expect(mouseInputs() == sent)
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

    @available(macOS 14.4, *)
    @Test func anAppsMenuInTheWindowListQuitsIt() async throws {
        defer { finish() }
        _ = try await connectAndFloat()
        agent.peer?.send(.status(AgentStatus(name: "Fake", canCapture: true, canControl: true)))
        agent.peer?.send(.apps([InstalledApp(id: "chess", name: "Chess", isRunning: true)]))
        let chess = RemoteWindow(id: 2, app: "Chess", title: "Game", frame: CGRect(x: 0, y: 0, width: 300, height: 200), isOnScreen: true)
        let tool = RemoteWindow(id: 3, app: "Tool", title: "Tool", frame: CGRect(x: 0, y: 0, width: 300, height: 200), isOnScreen: true)
        agent.peer?.send(.windows([editor, chess, tool]))
        try await eventually { model.windows.count == 3 && model.apps.count == 1 && model.status != nil }
        func menu(_ app: String, _ window: RemoteWindow? = nil) -> NSMenu {
            let menu = NSHostingMenu(rootView: AppMenu(model: model, app: app, window: window))
            menu.update()
            return menu
        }
        func titles(_ menu: NSMenu) -> [String] { menu.items.map { $0.isSeparatorItem ? "-" : $0.title } }
        #expect(titles(menu("Chess")) == ["Game", "-", "New Window", "-", "Quit Chess"])
        #expect(titles(menu("Chess", chess)) == ["Show on This Mac", "-", "New Window", "-", "Quit Chess"])
        // Not in the agent's list of apps, so only through a window that is here.
        #expect(titles(menu("Tool", tool)) == ["Show on This Mac"])
        #expect(titles(menu(editor.app, editor)) == ["Stop Mirroring", "-", "Quit \(editor.app)"])

        let quit = menu("Chess", chess)
        quit.performActionForItem(at: quit.indexOfItem(withTitle: "Quit Chess"))
        try await eventually { agent.received.contains(.quitRunningApp(appID: "chess")) }
        model.choose(.quit, ofApp: editor.app)
        try await eventually { agent.received.contains(.quitApp(windowID: 1)) }

        agent.peer?.send(.status(AgentStatus(name: "Fake", canCapture: true, canControl: true, isLocked: true)))
        try await eventually { model.lock != nil }
        let locked = menu("Chess", chess)
        #expect(locked.item(withTitle: "Quit Chess")?.isEnabled == false)
        let count = agent.received.count { $0 == .quitRunningApp(appID: "chess") }
        model.choose(.quit, ofApp: "Chess")
        try await Task.sleep(for: .milliseconds(200))
        #expect(agent.received.count { $0 == .quitRunningApp(appID: "chess") } == count)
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
        let sound = Sound(sampleRate: 48_000, packet: Data([1, 2, 3, 4]))
        model.playSound = { heard.append($0) }
        _ = try await connectAndFloat()
        try await eventually { agent.received.contains(.streamSound(true)) }
        agent.peer?.send(.sound(sound))
        try await eventually { heard == [sound] }
        model.hearsApps = false
        defer { model.hearsApps = true }
        try await eventually { agent.received.contains(.streamSound(false)) }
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
        // Nothing else tells that it's on its way.
        func signs() -> [String] { OpeningSign.shared.rows.filter { $0.id.mac == ObjectIdentifier(model) }.map(\.app) }
        try await eventually { signs() == ["Notes"] }
        let window = RemoteWindow(id: 2, app: "Notes", title: "", frame: CGRect(x: 0, y: 0, width: 300, height: 200), isOnScreen: true)
        agent.peer?.send(.windows(model.windows + [window]))
        agent.peer?.send(.windowOpened(windowID: 2))
        try await eventually { model.floating == [1, 2] }
        #expect(signs().isEmpty && model.opening.apps.isEmpty)

        model.open(app)
        try await eventually { signs() == ["Notes"] }
        agent.peer?.send(.appFailed(name: "Notes", reason: ""))
        try await eventually { signs().isEmpty }
        // One that is here at once shows no sign.
        model.open(app)
        agent.peer?.send(.windowOpened(windowID: 2))
        try await eventually { model.opening.apps.isEmpty }
        try await Task.sleep(for: .milliseconds(400))
        #expect(signs().isEmpty)
        model.open(app)
        try await eventually { signs() == ["Notes"] }
        model.disconnect()
        #expect(signs().isEmpty)
    }

    /// The sign stayed over Chrome's window: it had come some other way than by the agent's word.
    @Test func theSignGoesWithAnyWindowOfTheApp() async throws {
        defer { finish() }
        let controller = try await connectAndFloat()
        let app = InstalledApp(id: "com.example.notes", name: "Notes")
        agent.peer?.send(.apps([app]))
        try await eventually { model.apps == [app] }
        func signs() -> [String] { OpeningSign.shared.rows.filter { $0.id.mac == ObjectIdentifier(model) }.map(\.app) }
        let window = RemoteWindow(id: 2, app: "Notes", title: "", frame: CGRect(x: 0, y: 0, width: 300, height: 200), isOnScreen: true)
        // The agent's word is there before its list.
        model.recentTime = .zero
        model.open(app)
        try await eventually { signs() == ["Notes"] }
        agent.peer?.send(.windowOpened(windowID: 2))
        agent.peer?.send(.windows(model.windows + [window]))
        try await eventually { model.floating == [1, 2] }
        #expect(signs().isEmpty && model.opening.apps.isEmpty)

        // A click led to it.
        model.controllers[2]?.close()
        try await eventually { model.floating == [1] }
        model.open(app)
        try await eventually { signs() == ["Notes"] }
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        agent.peer?.send(.appCameForward(windowID: 2))
        try await eventually { model.floating == [1, 2] }
        #expect(signs().isEmpty && model.opening.apps.isEmpty)

        // It came behind the others, and is still the one that was asked for when the agent says so.
        let hidden = RemoteWindow(id: 3, app: "Notes", title: "", frame: CGRect(x: 0, y: 0, width: 300, height: 200), isOnScreen: false)
        model.controllers[2]?.close()
        try await eventually { model.floating == [1] }
        agent.peer?.send(.windows(model.windows + [hidden]))
        try await eventually { model.windows.count == 3 }
        model.unfocus()
        model.open(app)
        try await eventually { signs() == ["Notes"] }
        agent.peer?.send(.appCameForward(windowID: 3))
        try await eventually { model.floating == [1, 3] && signs().isEmpty }
        let behind = try #require(model.controllers[3]?.window)
        try await eventually { behind.isMiniaturized }
        agent.peer?.send(.windowOpened(windowID: 3))
        try await eventually { !behind.isMiniaturized }
    }

    /// On a busy Mac WhatsApp took a minute and a half. The sign went away before, and the window never came.
    @Test func waitsForAnAppThatTakesLong() async throws {
        defer { finish() }
        _ = try await connectAndFloat()
        let app = InstalledApp(id: "com.example.notes", name: "Notes")
        agent.peer?.send(.apps([app]))
        try await eventually { model.apps == [app] }
        model.recentTime = .zero
        model.open(app)
        let window = RemoteWindow(id: 2, app: "Notes", title: "", frame: CGRect(x: 0, y: 0, width: 300, height: 200), isOnScreen: true)
        agent.peer?.send(.windows(model.windows + [window]))
        agent.peer?.send(.windowOpened(windowID: 2))
        try await eventually { model.floating == [1, 2] }
        // Never without a word.
        model.openingPatience = .milliseconds(100)
        model.open(app)
        try await eventually { model.errorMessage?.hasPrefix("Notes is taking very long") == true }
        #expect(model.opening.apps.isEmpty)
    }

    @Test func launcherStaysAboveTheDock() async throws {
        defer { finish() }
        _ = try await connectAndFloat()
        let screen = try #require(NSScreen.main)
        let place = DockPlace(pointer: CGPoint(x: screen.frame.midX, y: screen.frame.minY + 25), screen: screen.frame, usable: screen.visibleFrame)
        let anchor = NSPanel(contentRect: CGRect(origin: place.point, size: CGSize(width: 1, height: 1)), styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        anchor.isReleasedWhenClosed = false
        anchor.orderFrontRegardless()
        let popover = NSPopover(launcher: LauncherView(model: model, close: {}, showWindows: {}))
        defer { popover.close(); anchor.close() }
        popover.show(relativeTo: anchor.contentView!.bounds, of: anchor.contentView!, preferredEdge: place.edge)
        agent.peer?.send(.apps((1...40).map { InstalledApp(id: "\($0)", name: "App \($0)") }))
        try await eventually { model.apps.count == 40 }
        #expect(popover.contentSize == LauncherView.size)
        #expect(try #require(popover.contentViewController?.view.window).frame.minY >= screen.visibleFrame.minY)
    }

    /// Two fit next to each other, five are in a menu.
    @Test(arguments: [2, 5])
    func numbersSwitchBetweenMacs(count: Int) async throws {
        let ids = (0..<count).map { _ in NSObject() }
        let macs = ids.map { MacSwitcher.Mac(id: ObjectIdentifier($0), name: "Build Server", color: .blue) }
        var picked = macs[0].id
        let window = NSWindow(contentViewController: NSHostingController(rootView: MacSwitcher(macs: macs, selection: Binding { picked } set: { picked = $0 }).frame(width: 316)))
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                characters: "2", charactersIgnoringModifiers: "2", isARepeat: false, keyCode: 19))
        #expect(window.performKeyEquivalent(with: key))
        try await eventually { picked == macs[1].id }
    }

    @Test func marksWindowsThatAreNotLive() async throws {
        defer { finish() }
        let view = try #require(try await connectAndFloat().view(for: 1))
        #expect(view.waitingReason == .loading)
        // As if nothing had arrived for too long.
        model.stallTime = .seconds(-1)
        try await eventually { model.isStalled && view.waitingReason == .stalled }
        model.stallTime = .seconds(60)
        try await eventually { !model.isStalled && view.waitingReason == .loading }
    }

    @Test func saysWhatHappensToAClick() async throws {
        defer { finish() }
        let controller = try await connectAndFloat()
        let view = try #require(controller.view(for: 1)), window = controller.window
        agent.peer?.send(.status(AgentStatus(name: "Fake", canCapture: true, canControl: true)))
        try await sendPicture(to: view)
        try press(200, 150, in: view, window)
        #expect(view.waitingReason == nil)
        try await eventually { view.waitingReason == .clicking }
        agent.peer?.send(.clicked(windowID: 1, problem: .covered))
        try await eventually { view.waitingReason == .failed(.covered) }
        agent.peer?.send(.clicked(windowID: 1, problem: nil))
        try await eventually { view.waitingReason == nil }
    }

    /// Or a click would do nothing, and typing would end up in the password field.
    @Test func sendsNothingToALockedMac() async throws {
        defer { finish() }
        let controller = try await connectAndFloat()
        let view = try #require(controller.view(for: 1)), window = controller.window
        try await sendPicture(to: view)
        agent.peer?.send(.status(AgentStatus(name: "Fake", canCapture: true, canControl: true, isLocked: true, lockedSince: .now, user: "Ana")))
        try await eventually { view.waitingReason == .locked }
        let lock = try #require(model.lock)
        #expect(view.lock === lock && view.subviews.count == 1)
        view.keyDown(with: try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                        context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0)))
        lock.unlock(with: "")
        #expect(!lock.isUnlocking)
        #expect(lock.user == "Ana" && !lock.isOtherUser)
        lock.user = "Ben"
        #expect(lock.isOtherUser)
        lock.unlock(with: "made up")
        try await eventually { agent.received.contains { if case .unlock("Ben", "made up") = $0 { true } else { false } } }
        #expect(!agent.received.contains { if case .key = $0 { true } else { false } })
        agent.peer?.send(.unlockFailed(.stillLocked))
        try await eventually { !lock.isUnlocking && lock.problem != nil }
        agent.peer?.send(.status(AgentStatus(name: "Fake", canCapture: true, canControl: true)))
        try await eventually { view.waitingReason == nil }
        #expect(model.lock == nil && view.subviews.isEmpty)
        try press(200, 150, in: view, window)
        try await eventually { clicks == 1 }
    }

    @Test func answersAPromptOfMacOS() async throws {
        defer { finish() }
        _ = try await connectAndFloat()
        var prompt = SystemPrompt(id: 9, elements: [.text("App wants to update."), .field(.init(name: "Username", value: "ana")), .field(.init(name: "Password", isSecret: true)),
                                                    .button("OK", isDefault: true), .button("Cancel", isDefault: false)])
        agent.peer?.send(.systemPrompt(prompt))
        try await eventually { model.promptPanel?.isVisible == true }
        let form = try #require(model.promptPanel?.model)
        form.answer(0, values: ["ana", "made up"])
        try await eventually { agent.received.contains(.answerPrompt(id: 9, values: ["ana", "made up"], button: 0)) }
        #expect(form.isAnswering)
        prompt.refusals = 1
        agent.peer?.send(.systemPrompt(prompt))
        try await eventually { !form.isAnswering }
        #expect(model.promptPanel?.model === form)
        // What was typed stays here.
        form.answer(1, values: ["ana", "made up"])
        try await eventually { agent.received.contains(.answerPrompt(id: 9, values: [], button: 1)) }
        agent.peer?.send(.systemPrompt(nil))
        try await eventually { model.promptPanel == nil }
        agent.peer?.send(.systemPrompt(prompt))
        try await eventually { model.promptPanel != nil }
        model.disconnect()
        #expect(model.promptPanel == nil)
    }

    @Test func offersTheLoginsOfALockedMac() async throws {
        defer { finish() }
        _ = try await connectAndFloat()
        var status = AgentStatus(name: "Fake", canCapture: true, canControl: true, isLocked: true, user: "Ana")
        agent.peer?.send(.status(status))
        try await eventually { model.lock != nil }
        let lock = try #require(model.lock)
        #expect(lock.choices == nil)
        status.logins = ["Ana", "Ben"]
        agent.peer?.send(.status(status))
        try await eventually { lock.choices == ["Ana", "Ben"] }
        #expect(lock.user == "Ana" && model.lock === lock)
        // What is chosen has to be in the menu, and what went wrong was about the one before.
        lock.failed(.notFound)
        #expect(lock.problem != nil)
        lock.user = "Cleo"
        #expect(lock.problem == nil)
        #expect(lock.choices == ["Ana", "Ben", "Cleo"])
        lock.user = "Ana"
        status.logins = ["Ana"]
        agent.peer?.send(.status(status))
        try await eventually { lock.choices == nil }
    }

    /// Both without Screen Sharing.
    @Test func getsPastTheLockScreenInOtherWays() async throws {
        defer { finish() }
        let controller = try await connectAndFloat()
        let ana = MacUser(id: 501, name: "Ana", port: 1, isCurrent: true), ben = MacUser(id: 502, name: "Ben", port: 2), cleo = MacUser(id: 503, name: "Cleo", port: nil)
        var status = AgentStatus(name: "Fake", canCapture: true, canControl: true, isLocked: true, user: "Ana")
        (status.users, status.logins) = ([ana, ben, cleo], ["Ana", "Ben", "Cleo"])
        agent.peer?.send(.status(status))
        try await eventually { model.lock != nil }
        let lock = try #require(model.lock)

        // Only someone else, and only with an agent.
        var opened: [MacUser] = []
        model.onOpenUser = { opened.append($0) }
        #expect(!lock.canOpenWindows)
        lock.user = "Cleo"
        #expect(!lock.canOpenWindows)
        lock.user = "Ben"
        #expect(lock.canOpenWindows)
        lock.showWindows()
        #expect(opened == [ben])

        model.unlock(from: 1)
        #expect(lock.problem != nil && model.controllers.count == 1)
        let screen = RemoteWindow(id: RemoteWindow.screenID(0), app: "Whole Screen", title: "Display", frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        agent.peer?.send(.windows([editor, screen]))
        try await eventually { model.windows.count == 2 }
        model.unlock(from: 1)
        #expect(lock.problem == nil)
        try await eventually { agent.received.contains(.startStream(windowID: screen.id)) }
        // It shows the lock screen itself, not the card over it.
        #expect(model.controllers[screen.id]?.view(for: screen.id)?.lock == nil)
        status.isLocked = false
        agent.peer?.send(.status(status))
        try await eventually { model.lock == nil && model.controllers[screen.id] == nil }
        #expect(model.controllers[1] === controller)

        // One that was open anyway stays.
        model.toggle(screen)
        status.isLocked = true
        agent.peer?.send(.status(status))
        try await eventually { model.lock != nil }
        model.unlock(from: 1)
        status.isLocked = false
        agent.peer?.send(.status(status))
        try await eventually { model.lock == nil }
        #expect(model.controllers[screen.id] != nil)
    }

    @Test func opensTheWindowsOfSomeoneElseOnTheSameMac() async throws {
        let bens = FakeAgent()
        defer {
            bens.stop()
            finish()
        }
        let port = try await agent.start().rawValue, bensPort = try await bens.start().rawValue, store = model.store
        let macs = Macs(store: store) { [pasteboard] in Clipboard(pasteboard: pasteboard) }
        macs.add(model)
        let saved = SavedConnection(name: "Fake", route: .address(host: "127.0.0.1", port: port), code: agent.code.value, color: .blue)
        store.save(saved)
        model.connect(to: saved)
        try await eventually { agent.peer != nil && model.isConnected }
        #expect(model.users.isEmpty)
        let ana = MacUser(id: 501, name: "Ana", port: port, isCurrent: true)
        var ben = MacUser(id: 502, name: "Ben", port: nil), status = AgentStatus(name: "Fake", canCapture: true, canControl: true, version: 11)
        status.users = [ana, ben]
        agent.peer?.send(.status(status))
        try await eventually { model.users.count == 2 }
        #expect(store.connections[0].userID == 501)
        // Not logged in, and the one who is here already.
        macs.open(ben, on: model)
        macs.open(ana, on: model)
        #expect(macs.introduction == nil && macs.access(to: ben, on: model) == .unavailable && macs.access(to: ana, on: model) == .shown)

        ben.port = bensPort
        #expect(macs.access(to: ben, on: model) == .needsCode)
        macs.open(ben, on: model)
        let introduction = try #require(macs.introduction)
        #expect(store.connections.count == 1)
        macs.finish(introduction, code: bens.code)
        #expect(macs.introduction == nil && store.connections.count == 2)
        let second = try #require(store.connections.last)
        #expect(second.name == "Fake – Ben" && second.mac == saved.id && second.route == .address(host: "127.0.0.1", port: bensPort) && second.color != .blue)
        try await eventually { macs.connected.count == 2 }
        let other = try #require(macs.connected.last)
        #expect(macs.shown === other && model.isConnected)

        // Paired, so no code is needed, and the agent may have moved.
        var paired = second
        paired.key = SavedConnection.Key(id: second.id, secret: PeerKey.randomSecret())
        paired.route = .address(host: "127.0.0.1", port: 1)
        store.save(paired)
        macs.open(ben, on: model)
        #expect(macs.introduction == nil && store.connections.last?.route == second.route && macs.connected.count == 2)
        #expect(macs.access(to: ben, on: model) == .connected)
        other.disconnect()
        #expect(macs.access(to: ben, on: model) == .paired)
        // The way back.
        #expect(store.connection(for: ana, besides: second, route: saved.route)?.id == saved.id)
        // The editor was opened before the agent had told whose it is.
        var draft = paired
        (draft.userID, draft.mac, draft.route) = (nil, nil, second.route)
        store.saveEdited(draft)
        #expect(store.connections.last?.userID == 502 && store.connections.last?.mac == saved.id)
    }

    @Test func aConnectionAddedByHandIsFoundAgain() {
        let store = model.store, ben = MacUser(id: 502, name: "Ben", port: 47801, service: "Fake (2)")
        let anas = SavedConnection(name: "Fake", route: .ssh(destination: "fake", port: nil), code: "")
        store.save(anas)
        let route = anas.route.leading(to: ben)
        #expect(route == .ssh(destination: "fake", port: nil, agentPort: 47801))
        #expect(store.connection(for: ben, besides: anas, route: route!) == nil)
        var bens = SavedConnection(name: "Ben", route: route!, code: "")
        store.save(bens)
        #expect(store.connection(for: ben, besides: anas, route: route!)?.id == bens.id)
        // Someone else's by now.
        bens.userID = 503
        store.save(bens)
        #expect(store.connection(for: ben, besides: anas, route: route!) == nil)
    }

    @Test func theUserMenuSaysWhatPickingSomeoneDoes() {
        let ben = MacUser(id: 502, name: "Ben", port: 1)
        #expect([.shown, .connected, .paired, .needsCode, .unavailable].map { UserMenu.Row(user: ben, access: $0).title }
            == ["Ben", "Ben – Connected", "Ben", "Ben…", "Ben – Agent Not Open"])
    }

    @Test func leadsToTheOthersTheSameWay() {
        let ben = MacUser(id: 502, name: "Ben", port: 47801, service: "Studio (2)"), ana = MacUser(id: 501, name: "Ana", port: Service.defaultPort, service: "Studio")
        typealias Route = SavedConnection.Route
        #expect(Route.network(serviceName: "Studio").leading(to: ben) == .network(serviceName: "Studio (2)"))
        #expect(Route.address(host: "studio.local", port: Service.defaultPort).leading(to: ben) == .address(host: "studio.local", port: 47801))
        #expect(Route.ssh(destination: "me@studio", port: 22, agentPort: 47801).leading(to: ana) == .ssh(destination: "me@studio", port: 22))
        #expect(Route.network(serviceName: "Studio").leading(to: MacUser(id: 503, name: "Cleo", port: nil)) == nil)
    }

    @Test func deletingOneUsersConnectionKeepsTheOthers() {
        let store = model.store, first = SavedConnection(name: "Studio", route: .network(serviceName: "Studio"), code: "")
        var ben = SavedConnection(name: "Studio – Ben", route: .network(serviceName: "Studio (2)"), code: ""), cleo = ben
        cleo.id = UUID()
        cleo.name = "Work"
        (ben.mac, cleo.mac) = (first.id, first.id)
        let another = SavedConnection(name: "Another", route: .network(serviceName: "Another"), code: "")
        [first, another, ben, cleo].forEach { store.save($0) }
        #expect(store.listed.map(store.listedName) == ["Studio", "Ben", "Work", "Another"])
        store.delete(first)
        #expect(store.listed.map(\.name) == ["Another", "Studio – Ben", "Work"])
        #expect(store.connections.first { $0.id == ben.id }?.mac == nil && store.connections.last?.mac == ben.id)
        #expect(store.listedName(of: store.connections[1]) == "Studio – Ben")
    }

    @Test func blackScreenLastsUntilSomeoneThereEndsIt() async throws {
        defer { finish() }
        let controller = try await connectAndFloat()
        let view = try #require(controller.view(for: 1))
        try await sendPicture(to: view)
        func asked(_ isOn: Bool) -> Int { agent.received.count { if case .curtain(isOn) = $0 { true } else { false } } }
        // Without having chosen anything.
        #expect(model.hidesScreen)
        try await eventually { asked(true) == 1 }
        agent.peer?.send(.curtainEnded(.escape))
        try await eventually { view.waitingReason == .uncovered }
        #expect(!model.hidesScreen)
        // A window that opens now says so too, once it has a picture.
        model.toggle(editor)
        #expect(model.controllers[1] == nil)
        model.toggle(editor)
        let late = try #require(model.controllers[1]?.view(for: 1))
        #expect(late !== view)
        #expect(late.waitingReason == .loading)
        try await sendPicture(to: late)
        #expect(late.waitingReason == .uncovered)
        model.hidesScreen = true
        try await eventually { asked(true) == 2 && model.curtainEnd == nil }
        model.hidesScreen = false
        try await eventually { asked(false) == 1 }
    }

    @Test func picksAnAppFromTheSidebar() async throws {
        defer { finish() }
        _ = try await connectAndFloat()
        let app = try #require(model.groups.first { !$0.isScreen }).app
        model.listedApp = app
        model.isListVisible = true
        let width = model.thumbnailWidth
        try await eventually { agent.received.contains(.watchThumbnails(width: width, app: app)) }
        #expect(!agent.received.contains(.watchThumbnails(width: width)))
        // With its last window the app leaves the list, and the others show again.
        agent.peer?.send(.windows([RemoteWindow(id: 9, app: "Other", title: "", frame: CGRect(x: 0, y: 0, width: 300, height: 200))]))
        try await eventually { model.listedApp == nil }
        try await eventually { agent.received.contains(.watchThumbnails(width: width)) }
    }

    @Test(arguments: ConnectionDraft.Kind.allCases)
    func theEditorFitsOnASmallScreen(kind: ConnectionDraft.Kind) {
        var draft = ConnectionDraft()
        draft.kind = kind
        #expect(NSHostingController(rootView: ConnectionEditor(draft: draft) { _ in }).view.fittingSize.height <= 600)
    }

    @Test func settingsOpenOnceWithTheUsualShortcut() throws {
        let delegate = AppDelegate(macs: Macs(store: model.store))
        let item = try #require(delegate.makeMainMenu().items.first?.submenu?.items.first { $0.title == "Settings…" })
        #expect(item.keyEquivalent == "," && item.keyEquivalentModifierMask == .command && item.target === delegate)
        delegate.settings.show()
        let window = try #require(delegate.settings.window)
        delegate.settings.show()
        #expect(delegate.settings.window === window && window.isVisible)
        window.close()
        #expect(delegate.settings.window == nil)
    }

    @Test func windowListMakesRoomForTheSidebar() async throws {
        defer { finish() }
        let macs = Macs(store: model.store)
        macs.add(model)
        let delegate = AppDelegate(macs: macs)
        UserDefaults.standard.removeObject(forKey: AppDelegate.listSizeKey)
        defer { UserDefaults.standard.removeObject(forKey: AppDelegate.listSizeKey) }
        weak var shown: NSWindow?
        let window = NSWindow(main: MainView(macs: macs) { isList in Task { if let shown { delegate.fit(shown, toList: isList) } } })
        shown = window
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.delegate = delegate
        window.setContentSize(MainView.connectionsSize)
        let usable = try #require(NSScreen.main).visibleFrame
        window.setFrameOrigin(CGPoint(x: usable.maxX - 440, y: usable.minY))
        window.orderFrontRegardless()
        func content() -> CGSize { window.contentRect(forFrameRect: window.frame).size }
        try await eventually { window.contentLayoutRect.size == MainView.connectionsSize && !window.styleMask.contains(.resizable) }
        _ = try await connectAndFloat()
        try await eventually { content() == CGSize(width: 860, height: 640) && window.styleMask.contains(.resizable) }
        #expect(usable.insetBy(dx: -1, dy: -1).contains(window.frame))
        // The connections have one size, and the list gets its own back after them.
        window.setContentSize(CGSize(width: 900, height: 600))
        macs.isChoosing = true
        try await eventually { window.contentLayoutRect.size == MainView.connectionsSize && !window.styleMask.contains(.resizable) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(window.contentLayoutRect.size == MainView.connectionsSize)
        macs.isChoosing = false
        try await eventually { content() == CGSize(width: 900, height: 600) }
        // Still so once SwiftUI has laid it out.
        try await Task.sleep(for: .milliseconds(300))
        #expect(content() == CGSize(width: 900, height: 600))
    }

    @Test func qualityIsSentAndKept() async throws {
        defer { finish() }
        let port = try await agent.start()
        var connection = SavedConnection(name: "Fake", route: .address(host: "127.0.0.1", port: port.rawValue), code: agent.code.formatted)
        connection.quality = .highPerformance
        model.store.save(connection)
        model.connect(to: connection)
        try await eventually { agent.received.contains(.quality(.highPerformance)) }
        model.quality = .standard
        try await eventually { agent.received.contains(.quality(.standard)) }
        #expect(model.store.connections.first?.quality == .standard)
        // Connecting to another Mac leaves this one's as it is.
        model.connect(to: SavedConnection(name: "Other", route: .address(host: "127.0.0.1", port: 1), code: agent.code.formatted, quality: .highPerformance))
        #expect(model.store.connections.first?.quality == .standard && model.quality == .highPerformance)
    }

    @Test func exchangesTheCodeForAKeyOfItsOwn() async throws {
        defer { finish() }
        let port = try await agent.start()
        let connection = SavedConnection(name: "Fake", route: .address(host: "127.0.0.1", port: port.rawValue), code: agent.code.value)
        model.store.save(connection)
        // The same Mac by another way, and a different one.
        model.store.save(SavedConnection(name: "Fake SSH", route: .ssh(destination: "fake", port: nil, agentPort: nil), code: agent.code.formatted))
        model.store.save(SavedConnection(name: "Other", route: .network(serviceName: "Other"), code: PairingCode.random().value))
        model.connect(to: connection)
        try await eventually { agent.peer != nil && model.isConnected }
        // Nobody asked for one yet.
        agent.peer?.send(.paired(key: Data(count: 32)))
        agent.peer?.send(.status(AgentStatus(name: "Fake", canCapture: true, canControl: true)))
        try await eventually { agent.received.contains { if case .pair(connection.id, _, agent.code.value) = $0 { true } else { false } } }
        #expect(model.store.connections[0].key == nil)
        let secret = PeerKey.randomSecret()
        agent.peer?.send(.paired(key: secret))
        try await eventually { agent.received.contains(.usesKey(id: connection.id)) }
        let key = SavedConnection.Key(id: connection.id, secret: secret)
        #expect(model.store.connections.map(\.key) == [key, key, nil])
        // Another one was never asked for.
        agent.peer?.send(.paired(key: PeerKey.randomSecret()))
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.store.connections.map(\.key) == [key, key, nil])

        // The editor keeps the key, unless there is another code.
        var draft = ConnectionDraft(model.store.connections[0])
        #expect(draft.isPaired && draft.code.isEmpty)
        draft.name = "Renamed"
        model.store.saveEdited(try #require(draft.connection))
        #expect(model.store.connections[0].key == key && model.store.connections[0].name == "Renamed")
        draft.code = PairingCode.random().formatted
        model.store.saveEdited(try #require(draft.connection))
        #expect(model.store.connections[0].key == nil)
    }

    /// The editor may have turned it into a connection to another Mac, which doesn't know the key.
    @Test func aKeyIsNotSavedWithAnotherCode() {
        let store = ConnectionStore(file: temporaryFile()), settings = ConnectionSettings(store: store)
        var connection = SavedConnection(name: "Fake", route: .network(serviceName: "Fake"), code: PairingCode.random().value)
        store.save(connection)
        settings.use(connection)
        connection.code = PairingCode.random().value
        store.saveEdited(connection)
        #expect(!settings.pair(with: PeerKey.randomSecret()))
        #expect(settings.current?.key == nil && store.connections[0].key == nil)
    }

    /// Or it would be used once, and lost with the code already changed.
    @Test func aKeyThatCannotBeSavedIsNotUsed() throws {
        let folder = URL.temporaryDirectory.appending(path: "driftpanes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ConnectionStore(file: SecretFile(name: "list", directory: folder)), code = PairingCode.random().value
        let connection = SavedConnection(name: "Fake", route: .network(serviceName: "Fake"), code: code)
        #expect(store.save(connection))
        // A file where the folder was.
        try FileManager.default.removeItem(at: folder.appending(path: "Driftpane"))
        try Data().write(to: folder.appending(path: "Driftpane"))
        let settings = ConnectionSettings(store: store)
        settings.use(connection)
        #expect(!settings.pair(with: PeerKey.randomSecret()))
        #expect(settings.current?.key == nil && store.connections[0].key == nil && store.errorMessage != nil)
    }

    @Test func tellsWhichSideIsOlder() {
        func problem(_ version: Int?, _ app: String?, client: String? = "0.2.0") -> ClientModel.VersionProblem? {
            var status = AgentStatus(name: "", canCapture: true, canControl: true, appVersion: app)
            status.version = version
            return ClientModel.versionProblem(of: status, client: client)
        }
        let current = AgentStatus.currentVersion
        #expect(problem(current, "0.2.0") == nil && problem(current, "0.3.0") == nil && problem(current, nil) == nil && problem(current, "0.1.0", client: nil) == nil)
        #expect(problem(current, "0.1.9") == .agentIsOlder)
        // Trial versions of the same release.
        #expect(problem(current, "0.1.6.5", client: "0.1.6.7") == nil && problem(current, "0.1.6.5", client: "0.1.7") == .agentIsOlder)
        #expect(problem(nil, nil) == .agentIsOlder && problem(current - 1, "0.2.0") == .agentIsOlder)
        #expect(problem(current + 1, "0.3.0") == .clientIsOlder)
    }

    @Test func droppedFilesAreSentBeforeTheDrop() async throws {
        defer { finish() }
        _ = try await connectAndFloat()
        let file = URL.temporaryDirectory.appending(path: "driftpanes-\(UUID().uuidString).txt")
        // More than one chunk.
        let content = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0) })
        try content.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        var progress: [Double?] = []
        model.files.upload([file], to: 1, at: CGPoint(x: 0.5, y: 0.25)) { progress.append($0) }
        try await eventually { agent.received.contains(.dropFiles(transferID: 1, windowID: 1, position: CGPoint(x: 0.5, y: 0.25))) }
        #expect(agent.shared.contains(.transferStarted(id: 1, entries: [
            FileEntry(path: "0/\(file.lastPathComponent)", kind: .file(size: 300_000), permissions: 0o644)])))
        #expect(agent.chunks.reduce(Data()) { $0 + $1.data } == content)

        agent.peer?.send(.filesDropped(transferID: 1, problem: "The window didn't accept the files."))
        try await eventually { model.errorMessage != nil && progress.last == .some(nil) }
    }

    @Test func fetchesADraggedRemoteFile() async throws {
        defer { finish() }
        _ = try await connectAndFloat()
        let destination = URL.temporaryDirectory.appending(path: "driftpanes-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: destination) }
        async let result: Void = model.files.download(dragID: 4, index: 0, to: destination)
        try await eventually { agent.received.contains(.requestFile(dragID: 4, index: 0, transferID: 1)) }
        agent.peer?.send(.transferStarted(id: 1, entries: [FileEntry(path: "0/remote.txt", kind: .file(size: 5))]))
        agent.peer?.send(.file(FileChunk(transferID: 1, entry: 0, data: Data("hello".utf8))))
        agent.peer?.send(.transferFinished(id: 1, problem: nil))
        try await result
        #expect(try String(contentsOf: destination, encoding: .utf8) == "hello")
    }

    /// Floats a window of an agent that can do it, with a file of this size on the clipboard.
    private func copyFile(size: Int) async throws -> (RemoteView, URL) {
        let controller = try await connectAndFloat()
        agent.peer?.send(.status(AgentStatus(name: "Fake", canCapture: true, canControl: true)))
        try await eventually { model.status != nil }
        let file = URL.temporaryDirectory.appending(path: "driftpanes-\(UUID().uuidString).txt")
        #expect(FileManager.default.createFile(atPath: file.path, contents: Data(count: size)))
        pasteboard.clearContents()
        pasteboard.writeObjects([file as NSURL])
        return (try #require(controller.view(for: 1)), file)
    }

    private func enterWindow() { model.controllers[1]?.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification)) }

    private func isPaste(_ message: ClientMessage) -> Bool { if case .key(let key) = message { key.isDown && key.characters == "v" } else { false } }

    @Test func aSmallCopiedFileGoesAlongAndPasteWaitsForIt() async throws {
        defer { finish() }
        let (view, file) = try await copyFile(size: 100_000)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(agent.chunks.isEmpty)
        enterWindow()
        view.keyDown(with: try key("v", code: 9, flags: .command))
        try await eventually { agent.received.contains(.copyFiles(transferID: 1)) }
        #expect(agent.chunks.reduce(0) { $0 + $1.data.count } == 100_000)
        #expect(!agent.received.contains(where: isPaste))
        agent.peer?.send(.filesDropped(transferID: 1, problem: nil))
        try await eventually { agent.received.contains(where: isPaste) }
        // The files are there now, so it goes straight through.
        view.keyDown(with: try key("v", code: 9, flags: .command))
        try await eventually { agent.received.filter(isPaste).count == 2 }
        #expect(!agent.received.contains(.copyFiles(transferID: 2)))
    }

    @Test func aLargeCopiedFileWaitsForPasteWhichDoesNotInterruptTyping() async throws {
        defer { finish() }
        let (view, file) = try await copyFile(size: Int(CopiedFiles.smallSize) + 1)
        defer { try? FileManager.default.removeItem(at: file) }
        enterWindow()
        try await eventually { agent.shared.contains(.clipboard(ClipboardContent(text: file.lastPathComponent))) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(agent.chunks.isEmpty)
        view.keyDown(with: try key("v", code: 9, flags: .command))
        #expect(view.note == "Copying…")
        view.keyDown(with: try key("a", code: 0, flags: .command))
        try await eventually { agent.received.contains(.copyFiles(transferID: 1)) }
        agent.peer?.send(.filesDropped(transferID: 1, problem: nil))
        try await eventually { view.note == "Ready to paste" }
        #expect(!agent.received.contains(where: isPaste))
    }

    /// A paste must give what was copied last, on whichever Mac.
    @Test func somethingNewerThereIsPastedInsteadOfTheFiles() async throws {
        defer { finish() }
        let (view, file) = try await copyFile(size: Int(CopiedFiles.smallSize) + 1)
        defer { try? FileManager.default.removeItem(at: file) }
        func copyHere() {
            pasteboard.clearContents()
            pasteboard.writeObjects([file as NSURL])
            enterWindow()
        }
        func press(_ letter: String, _ code: UInt16) throws { view.keyDown(with: try key(letter, code: code, flags: .command)) }
        var pastes = 0
        func pastesAtOnce() async throws {
            pastes += 1
            try press("v", 9)
            #expect(view.note == nil)
            try await eventually { agent.received.filter(isPaste).count == pastes }
        }
        // Right after ⌘C, before the other Mac has told about it.
        copyHere()
        try press("c", 8)
        try await pastesAtOnce()
        // Copied from a menu there, or a password.
        copyHere()
        agent.peer?.send(.clipboard(ClipboardContent(text: "newer")))
        try await eventually { pasteboard.string(forType: .string) == "newer" }
        try await pastesAtOnce()
        for _ in 1...2 {
            copyHere()
            // While the files are on their way: their note goes, and they are not put on the clipboard there.
            try press("v", 9)
            #expect(view.note != nil)
            agent.peer?.send(.copiedPrivately)
            try await eventually { view.note == nil }
            try await pastesAtOnce()
            #expect(!agent.received.contains { if case .copyFiles = $0 { true } else { false } })
        }
        // And here: the note doesn't stay for files that aren't wanted any more.
        copyHere()
        try press("v", 9)
        pasteboard.clearContents()
        pasteboard.setString("mine", forType: .string)
        enterWindow()
        #expect(view.note == nil)
    }

    @Test func filesNotCopiedOverAreReportedAndNotPasted() async throws {
        defer { finish() }
        let (view, file) = try await copyFile(size: 10)
        defer { try? FileManager.default.removeItem(at: file) }
        enterWindow()
        view.keyDown(with: try key("v", code: 9, flags: .command))
        try await eventually { agent.received.contains(.copyFiles(transferID: 1)) }
        agent.peer?.send(.filesDropped(transferID: 1, problem: "No space."))
        try await eventually { model.errorMessage?.contains("No space.") == true }
        #expect(!agent.received.contains(where: isPaste) && view.note == nil)
    }

    @Test func filesCopiedThereCanBePastedHere() async throws {
        defer { finish() }
        _ = try await connectAndFloat()
        let folder = URL.temporaryDirectory.appending(path: "driftpanes-\(UUID().uuidString)")
        model.files.copiesFolder = folder
        defer { try? FileManager.default.removeItem(at: folder) }
        func pasted() -> [URL] { pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [] }
        func answer(_ id: UInt32) {
            agent.peer?.send(.transferStarted(id: id, entries: [FileEntry(path: "0/a.txt", kind: .file(size: 5)), FileEntry(path: "1/b", kind: .folder)]))
            agent.peer?.send(.file(FileChunk(transferID: id, entry: 0, data: Data("hello".utf8))))
            agent.peer?.send(.transferFinished(id: id, problem: nil))
        }
        agent.peer?.send(.filesCopied(id: 3, names: ["a.txt", "b"], size: 5))
        try await eventually { agent.received.contains(.requestCopiedFiles(id: 3, transferID: 1)) }
        #expect(pasteboard.string(forType: .string) == "a.txt\nb")
        answer(1)
        try await eventually { pasted().map(\.lastPathComponent) == ["a.txt", "b"] }
        #expect(try String(contentsOf: pasted()[0], encoding: .utf8) == "hello")
        // They don't go back to where they came from.
        enterWindow()
        try await eventually { agent.received.contains(.focus(windowID: 1)) }
        #expect(!agent.shared.contains { if case .clipboard = $0 { true } else { false } })

        // What the user copies here meanwhile stays, and nothing is left behind.
        agent.peer?.send(.filesCopied(id: 4, names: ["a.txt", "b"], size: 5))
        try await eventually { agent.received.contains(.requestCopiedFiles(id: 4, transferID: 2)) }
        pasteboard.clearContents()
        pasteboard.setString("mine", forType: .string)
        answer(2)
        try await eventually { (try? FileManager.default.contentsOfDirectory(atPath: folder.path).count) == 1 }
        #expect(pasteboard.string(forType: .string) == "mine")

        // Too large, whether the other Mac says so or not.
        agent.peer?.send(.filesCopied(id: 5, names: ["big"], size: CopiedFiles.maximumSize + 1))
        agent.peer?.send(.filesCopied(id: 6, names: ["liar"], size: 1))
        try await eventually { agent.received.contains(.requestCopiedFiles(id: 6, transferID: 3)) }
        agent.peer?.send(.transferStarted(id: 3, entries: [FileEntry(path: "0/liar", kind: .file(size: CopiedFiles.maximumSize + 1))]))
        try await eventually { model.errorMessage != nil }
        #expect(!agent.received.contains { if case .requestCopiedFiles(5, _) = $0 { true } else { false } })
        // So is too many.
        model.errorMessage = nil
        agent.peer?.send(.filesCopied(id: 7, names: ["many"], size: 0))
        try await eventually { agent.received.contains(.requestCopiedFiles(id: 7, transferID: 4)) }
        agent.peer?.send(.transferStarted(id: 4, entries: (0...CopiedFiles.maximumCount).map { FileEntry(path: "0/\($0)", kind: .folder) }))
        try await eventually { model.errorMessage != nil }
    }

    @Test func aLostConnectionEndsADownload() async throws {
        defer { finish() }
        _ = try await connectAndFloat()
        let destination = URL.temporaryDirectory.appending(path: "driftpanes-\(UUID().uuidString).txt")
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
        func sizes() -> [CGSize] { agent.received.compactMap { if case .resize(_, let size, _) = $0 { size } else { nil } } }
        try await eventually { !sizes().isEmpty }
        #expect(sizes() == [CGSize(width: 320, height: 240)])
    }

    @Test func staysInTheSpaceAWindowManagerGaveIt() async throws {
        defer { finish() }
        let window = try await connectAndFloat().window
        window.setContentSize(CGSize(width: 300, height: 200))
        try await eventually { agent.received.contains(.resize(windowID: 1, size: CGSize(width: 300, height: 200), fills: true)) }
        // The app doesn't go below 400 × 250.
        var editor = editor
        editor.frame.size = CGSize(width: 400, height: 250)
        agent.peer?.send(.windows([editor]))
        try await eventually { model.windows == [editor] }
        #expect(window.frame.size == CGSize(width: 300, height: 187.5) || window.frame.size == CGSize(width: 300, height: 188))
        // Given enough space, it's back to its real size.
        window.setContentSize(CGSize(width: 500, height: 300))
        try await eventually { agent.received.contains(.resize(windowID: 1, size: CGSize(width: 500, height: 300), fills: true)) }
        editor.frame.size = CGSize(width: 500, height: 300)
        agent.peer?.send(.windows([editor]))
        try await eventually { model.windows == [editor] }
        #expect(window.frame.size == CGSize(width: 500, height: 300))
    }

    @Test func asksForAScreenAsBigAsThisOne() async throws {
        defer { finish() }
        _ = try await connectAndFloat()
        func asked(_ wanted: Bool) -> Bool {
            agent.received.contains { if case .roomyScreen(let size, _) = $0 { (size != nil) == wanted } else { false } }
        }
        #expect(!asked(true))
        model.givesRoom = true
        try await eventually { asked(true) }
        if let screen = NSScreen.screens.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) {
            #expect(agent.received.contains(.roomyScreen(size: screen.frame.size, isSharp: screen.backingScaleFactor >= 2)))
        }
        model.givesRoom = false
        try await eventually { asked(false) }
        // A Mac that can't make one says so, and the user hears of it. It isn't asked again until they turn it on anew.
        func requests() -> Int { agent.received.count { if case .roomyScreen = $0 { true } else { false } } }
        model.givesRoom = true
        try await eventually { requests() == 3 }
        agent.peer?.send(.roomyScreenMade(false))
        try await eventually { model.errorMessage != nil }
        model.updateRoom()
        model.givesRoom = false
        try await Task.sleep(for: .milliseconds(100))
        #expect(requests() == 3)
        model.givesRoom = true
        try await eventually { requests() == 4 }
    }

    @Test func fillsASpaceTheOtherScreenHasNoRoomFor() async throws {
        defer { finish() }
        let controller = try await connectAndFloat(), window = controller.window
        window.setContentSize(CGSize(width: 300, height: 200))
        try await eventually { agent.received.contains(.resize(windowID: 1, size: CGSize(width: 300, height: 200), fills: true)) }
        // The screen there is no higher than 100. In the shape of the space, the picture can fill it.
        var editor = editor
        editor.frame.size = CGSize(width: 300, height: 100)
        agent.peer?.send(.windows([editor]))
        try await eventually { agent.received.contains(.resize(windowID: 1, size: CGSize(width: 150, height: 100), fills: false)) }
        #expect(window.frame.size == CGSize(width: 300, height: 200))
        editor.frame.size = CGSize(width: 150, height: 100)
        agent.peer?.send(.windows([editor]))
        try await eventually { model.windows == [editor] }
        #expect(window.frame.size == CGSize(width: 300, height: 200))
        // Not for someone who would rather have it sharp.
        controller.enlarges = { false }
        window.setContentSize(CGSize(width: 400, height: 300))
        try await eventually { agent.received.contains(.resize(windowID: 1, size: CGSize(width: 400, height: 300), fills: true)) }
        editor.frame.size = CGSize(width: 400, height: 100)
        agent.peer?.send(.windows([editor]))
        try await eventually { model.windows == [editor] }
        #expect(window.frame.size == CGSize(width: 400, height: 100))
        #expect(agent.received.filter { if case .resize = $0 { true } else { false } }.count == 3)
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

    @Test func previewStandsInUntilTheVideoStarts() async throws {
        defer { finish() }
        let view = try #require(try await connectAndFloat().view(for: 1))
        #expect(view.isEmpty)
        let image = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 6, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
                                                  isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        agent.peer?.send(.thumbnail(windowID: 1, jpeg: try #require(image.representation(using: .jpeg, properties: [:]))))
        try await eventually { !view.isEmpty }
        // Opened again, it's there at once.
        model.toggle(editor)
        model.toggle(editor)
        #expect(model.controllers[1]?.view(for: 1)?.isEmpty == false)
    }

    /// A white window with its three buttons, as video.
    private func sendPicture(to view: RemoteView) async throws {
        let size = CGSize(width: 400, height: 300)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 400, 300, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        let picture = try #require(buffer)
        CVPixelBufferLockBaseAddress(picture, [])
        let context = try #require(CGContext(data: CVPixelBufferGetBaseAddress(picture), width: 400, height: 300, bitsPerComponent: 8,
                                             bytesPerRow: CVPixelBufferGetBytesPerRow(picture), space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        context.setFillColor(.white)
        context.fill(CGRect(origin: .zero, size: size))
        for (index, color) in [CGColor(red: 1, green: 0.37, blue: 0.34, alpha: 1), CGColor(red: 1, green: 0.74, blue: 0.18, alpha: 1),
                               CGColor(red: 0.16, green: 0.78, blue: 0.25, alpha: 1)].enumerated() {
            context.setFillColor(color)
            context.fillEllipse(in: CGRect(x: 18 + index * 23, y: 300 - 33, width: 14, height: 14))
        }
        CVPixelBufferUnlockBaseAddress(picture, [])
        let peer = agent.peer
        let encoder = try HEVCEncoder(width: 400, height: 300) { sets, content, data in
            if let sets { peer?.send(.videoFormat(windowID: 1, parameterSets: sets, pixelsPerPoint: 1)) }
            peer?.send(.video(VideoFrame(windowID: 1, isKeyframe: sets != nil, content: content, data: data)))
        }
        try encoder.encode(picture, content: nil, at: CMClockGetTime(CMClockGetHostTimeClock()), forceKeyframe: true)
        encoder.finish()
        try await eventually { Mirror(reflecting: view).descendant("shownPicture") as? DecodedPicture != nil }
    }

    /// Points from the top left of the picture, which fills the window.
    private func press(_ x: Double, _ y: Double, in view: RemoteView, _ window: NSWindow) throws {
        let point = CGPoint(x: x / 400 * window.frame.width, y: (1 - y / 300) * window.frame.height)
        view.mouseDown(with: try mouse(.leftMouseDown, point.x, point.y, in: window))
        view.mouseUp(with: try mouse(.leftMouseUp, point.x, point.y, in: window))
    }

    private var clicks: Int { agent.received.count { if case .mouse(let input) = $0 { input.phase == .down } else { false } } }

    @Test func yellowButtonMinimizesHereFirst() async throws {
        defer { finish() }
        let controller = try await connectAndFloat()
        let view = try #require(controller.view(for: 1)), window = controller.window
        try await sendPicture(to: view)
        try press(200, 150, in: view, window)
        try await eventually { clicks == 1 }
        try press(48, 26, in: view, window)
        controller.windowDidMiniaturize(Notification(name: NSWindow.didMiniaturizeNotification))
        try await eventually { clicks == 2 }
        // The remote window comes to the front for its click.
        let down = try #require(agent.received.lastIndex { if case .mouse(let input) = $0 { input.phase == .down } else { false } })
        #expect(agent.received[..<down].last == .focus(windowID: 1))
    }

    @Test func redButtonHidesHereFirstAndComesBackForAQuestion() async throws {
        defer { finish() }
        let controller = try await connectAndFloat()
        let view = try #require(controller.view(for: 1)), window = controller.window
        try await sendPicture(to: view)
        #expect(window.isVisible)
        try press(25, 26, in: view, window)
        #expect(!window.isVisible)
        try await eventually { clicks == 1 }
        let question = Popup(id: 9, parentID: 1, frame: CGRect(x: 0, y: 0, width: 100, height: 80), offset: CGPoint(x: 20, y: 20))
        agent.peer?.send(.popups([question]))
        try await eventually { window.isVisible }
        agent.peer?.send(.popups([]))
        try await eventually { controller.popups.isEmpty }
        // Answered, and closed.
        try press(25, 26, in: view, window)
        try await eventually { clicks == 2 }
        agent.peer?.send(.windows([]))
        try await eventually { model.controllers.isEmpty }
        #expect(!window.isVisible)
    }

    /// A remote window that fills a 49-inch screen, on one of an ordinary shape.
    @Test func aWindowFromAWideScreenTakesTheShapeOfThisOne() async throws {
        let available = try #require(NSScreen.main).visibleFrame.size
        var sent: [CGSize] = []
        let wide = CGSize(width: 5120, height: 1410)
        var remote = RemoteWindow(id: 1, app: "Test", title: "", frame: CGRect(origin: .zero, size: wide))
        let controller = RemoteWindowController(remote, files: FileTransfers(), send: { if case .resize(_, let size, _) = $0 { sent.append(size) } }, onFocus: {}, onClose: {})
        defer { controller.close() }
        controller.answerTime = .milliseconds(100)
        let start = controller.window.frame.size
        #expect(start.width <= available.width + 1 && abs(start.width / start.height - wide.width / wide.height) < 0.05)
        func answer(_ size: CGSize) {
            remote.frame.size = size
            controller.update(remote)
        }
        func isFilled() -> Bool { abs(controller.window.frame.width - available.width) < 2 && abs(controller.window.frame.height - available.height) < 8 }
        controller.window.setFrame(CGRect(origin: .zero, size: available), display: false)
        try await eventually { !sent.isEmpty }
        // Never more than it can have there.
        #expect(sent == [available])
        answer(available)
        #expect(isFilled())
        // Much later it comes back from the Dock, a little lower than before.
        try await Task.sleep(for: .milliseconds(150))
        remote.isOnScreen = false
        controller.update(remote)
        remote.isOnScreen = true
        answer(CGSize(width: available.width, height: available.height - 5))
        #expect(isFilled())
        // Maximized there again, it has to fit here.
        answer(wide)
        #expect(controller.window.frame.width <= available.width + 1)
        // Zooming and going back asks for the size it had there, not for the small one here.
        controller.zoom()
        try await eventually { sent.count == 2 }
        #expect(sent[1] == available)
        answer(available)
        controller.zoom()
        try await eventually { sent.count == 3 }
        #expect(abs(sent[2].width - wide.width) < 5 && abs(sent[2].height - wide.height) < 5)
    }

    /// Full screen on a wide display and back, for example. It was tiny here from then on.
    @Test func aWindowThatOutgrewThisScreenGetsItsOldSizeBack() throws {
        let available = try #require(NSScreen.main).visibleFrame.size
        let small = CGSize(width: 900, height: 600)
        var remote = RemoteWindow(id: 1, app: "Test", title: "", frame: CGRect(origin: .zero, size: small))
        let controller = RemoteWindowController(remote, files: FileTransfers(), send: { _ in }, onFocus: {}, onClose: {})
        defer { controller.close() }
        #expect(controller.window.frame.size == small)
        for size in [CGSize(width: 5120, height: 1410), CGSize(width: 2560, height: 1410)] {
            remote.frame.size = size
            controller.update(remote)
            #expect(controller.window.frame.width <= available.width + 1 && controller.window.frame.height <= available.height + 1)
        }
        remote.frame.size = small
        controller.update(remote)
        #expect(controller.window.frame.size == small)
    }

    @Test func zoomFillsTheScreenAndGoesBack() async throws {
        defer { finish() }
        let window = try await connectAndFloat().window
        let before = window.frame, usable = try #require(window.screen ?? .main).visibleFrame
        agent.peer?.send(.windowZoomed(windowID: 1))
        try await eventually { window.frame == usable }
        try await eventually { agent.received.contains(.resize(windowID: 1, size: usable.size, fills: true)) }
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

    @Test func aWideScreenIsZoomedToAPartOrTakesThisShape() async throws {
        defer { finish() }
        _ = try await connectAndFloat()
        var screen = RemoteWindow(id: RemoteWindow.screenID(0), app: "Whole Screen", title: "Display", frame: CGRect(x: 0, y: 0, width: 5120, height: 1440))
        agent.peer?.send(.windows([editor, screen]))
        try await eventually { model.windows.count == 2 }
        model.showWholeScreen()
        let controller = try #require(model.controllers[screen.id]), view = try #require(controller.view(for: screen.id)), here = try #require(controller.localScreenSize)
        func layOut() throws -> CGRect {
            let content = try #require(controller.window.contentView)
            content.layoutSubtreeIfNeeded()
            return content.bounds
        }
        controller.show(.part(.right))
        var bounds = try layOut()
        #expect(abs(bounds.width / bounds.height - here.width / here.height) < 0.02)
        #expect(abs(view.frame.maxX - bounds.maxX) < 2 && abs(view.frame.height - bounds.height) < 2 && view.frame.minX < -100)
        controller.show(.part(.center))
        bounds = try layOut()
        #expect(abs(view.frame.midX - bounds.midX) < 2)
        #expect(!agent.received.contains { if case .fitScreen = $0 { true } else { false } })

        controller.show(.fitted)
        try await eventually { agent.received.contains(.fitScreen(windowID: screen.id, size: here)) }
        screen.frame.size = here
        agent.peer?.send(.screenFitted(windowID: screen.id, isFitted: true))
        agent.peer?.send(.windows([editor, screen]))
        try await eventually { model.windows.contains { $0.frame.size == here } }
        bounds = try layOut()
        #expect(abs(view.frame.width - bounds.width) < 2 && model.fitsScreen)
        // Next time right away.
        controller.close()
        let count = agent.received.count
        model.showWholeScreen()
        try await eventually { agent.received.dropFirst(count).contains(.fitScreen(windowID: screen.id, size: here)) }
        agent.peer?.send(.screenFitted(windowID: screen.id, isFitted: false))
        try await eventually { !model.fitsScreen && model.errorMessage != nil }
    }

    @Test func settingsChangeWhileConnected() async throws {
        defer { finish() }
        let port = try await agent.start()
        let macs = Macs(store: model.store)
        macs.add(model)
        let saved = SavedConnection(name: "Fake", route: .address(host: "127.0.0.1", port: port.rawValue), code: agent.code.formatted, color: .blue)
        model.store.save(saved)
        model.connect(to: saved)
        try await eventually { agent.peer != nil && model.isConnected }
        // Someone there pressed Esc.
        agent.peer?.send(.curtainEnded(.escape))
        try await eventually { !model.hidesScreen }
        try await eventually { agent.received.contains { if case .quality = $0 { true } else { false } } }
        let before = agent.received.count

        macs.editSettings(of: model)
        var draft = try #require(macs.edited)
        draft.name = "Renamed"
        draft.quality = .highPerformance
        draft.color = .red
        macs.saveEdited(try #require(draft.connection))
        #expect(model.name == "Renamed" && model.color == .red && model.isConnected)
        // Another address may be another Mac: this one keeps its name until the end.
        macs.editSettings(of: model)
        draft = try #require(macs.edited)
        (draft.name, draft.port) = ("Other Mac", "5000")
        macs.saveEdited(try #require(draft.connection))
        #expect(model.name == "Renamed" && model.isConnected)
        #expect(model.store.connections.map(\.name) == ["Other Mac"] && model.store.connections[0].route == .address(host: "127.0.0.1", port: 5000))
        try await eventually { agent.received.dropFirst(before).contains(.quality(.highPerformance)) }
        // Nobody asked for the black screen again.
        #expect(!model.hidesScreen && !agent.received.dropFirst(before).contains(.curtain(true)))

        model.hidesScreen = true
        try await eventually { agent.received.dropFirst(before).contains(.curtain(true)) }
        macs.editSettings(of: model)
        draft = try #require(macs.edited)
        draft.hidesScreen = false
        macs.saveEdited(try #require(draft.connection))
        try await eventually { agent.received.last { if case .curtain = $0 { true } else { false } } == .curtain(false) }
        #expect(!model.hidesScreen && model.store.connections[0].hidesScreen == false)
    }

    @Test func theEditorTurnsTheBlackScreenOffAndOnAgainAfterEsc() async throws {
        defer { finish() }
        let port = try await agent.start()
        let macs = Macs(store: model.store)
        macs.add(model)
        let saved = SavedConnection(name: "Fake", route: .address(host: "127.0.0.1", port: port.rawValue), code: agent.code.value, color: .blue)
        model.store.save(saved)
        model.connect(to: saved)
        try await eventually { agent.peer != nil && model.isConnected && agent.received.contains(.curtain(true)) }
        agent.peer?.send(.curtainEnded(.escape))
        try await eventually { model.curtainEnd == .escape }
        let before = agent.received.count

        for hides in [false, true] {
            macs.editSettings(of: model)
            var draft = try #require(macs.edited)
            draft.hidesScreen = hides
            // Changed in the whole screen's window while the settings are open.
            if !hides { model.fitsScreen = true }
            macs.saveEdited(try #require(draft.connection))
            #expect(model.hidesScreen == hides && model.curtainEnd == nil)
            #expect(model.fitsScreen && model.store.connections[0].hidesScreen == hides)
        }
        try await eventually { agent.received.dropFirst(before).last { if case .curtain = $0 { true } else { false } } == .curtain(true) }
    }

    @Test func anAppThatAClickBroughtUpOpensHere() async throws {
        defer { finish() }
        let controller = try await connectAndFloat()
        let browser = [2, 3].map { RemoteWindow(id: $0, app: "Browser", title: "", frame: CGRect(x: 0, y: 0, width: 300, height: 200)) }
        agent.peer?.send(.windows([editor] + browser))
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        agent.peer?.send(.appCameForward(windowID: 2))
        try await eventually { model.floating == [1, 2] }
        // Only the one in front, and it isn't closed when it's here already.
        agent.peer?.send(.appCameForward(windowID: 2))
        agent.peer?.send(.appCameForward(windowID: 99))
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.floating == [1, 2])
    }

    @Test func newWindowsOfTheSameAppFloatAndClosedOnesGo() async throws {
        defer { finish() }
        _ = try await connectAndFloat()
        let second = RemoteWindow(id: 2, app: "Editor", title: "Alert", frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        agent.peer?.send(.windows([editor, second]))
        agent.peer?.send(.windowOpened(windowID: 2))
        try await eventually { model.floating == [1, 2] }
        // Nobody asked for this one.
        let uninvited = RemoteWindow(id: 3, app: "Other", title: "", frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        agent.peer?.send(.windows([editor, second, uninvited]))
        agent.peer?.send(.windowOpened(windowID: 3))
        try await eventually { model.windows.count == 3 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.floating == [1, 2])
        agent.peer?.send(.windows([second]))
        try await eventually { model.floating == [2] }
    }
}

@Suite(.serialized, .timeLimit(.minutes(1)))
struct SeveralMacsTests {
    private let one = FakeAgent(), other = FakeAgent()
    private let macs: Macs
    private let pasteboard = NSPasteboard.withUniqueName()

    init() {
        let pasteboard = pasteboard
        macs = Macs(store: ConnectionStore(file: temporaryFile())) { Clipboard(pasteboard: pasteboard) }
    }

    private func finish() {
        macs.disconnectAll()
        one.stop()
        other.stop()
    }

    /// The same window ID on both, as real Macs may have.
    private func connect(_ agent: FakeAgent, _ name: String) async throws -> ClientModel {
        _ = NSApplication.shared
        let port = try await agent.start()
        let connection = SavedConnection(name: name, route: .address(host: "127.0.0.1", port: port.rawValue), code: agent.code.formatted, color: macs.store.unusedColor)
        macs.store.save(connection)
        macs.connect(to: connection)
        let model = try #require(macs.session(for: connection))
        try await eventually { agent.peer != nil && model.isConnected }
        let window = RemoteWindow(id: 1, app: "Safari", title: name, frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        agent.peer?.send(.windows([window]))
        try await eventually { model.windows == [window] }
        model.toggle(window)
        return model
    }

    @Test func staysConnectedToBoth() async throws {
        defer { finish() }
        let first = try await connect(one, "One"), second = try await connect(other, "Other")
        #expect(macs.connected.count == 2 && macs.shown === second)
        #expect(first.floating == [1] && second.floating == [1])
        #expect(first.color != second.color)
        // Goes there instead of connecting again.
        macs.connect(to: try #require(macs.store.connections.first))
        #expect(macs.connected.count == 2 && macs.shown === first)
        // Only what can be seen gets pictures.
        macs.isListVisible = true
        #expect(first.isListVisible && !second.isListVisible)
        macs.show(second)
        #expect(!first.isListVisible && second.isListVisible)
        second.disconnect()
        #expect(macs.shown === first && first.isListVisible && first.floating == [1])
    }

    /// Someone may be typing a password for the other one.
    @Test func aNewWindowLeavesTheKeyboardToTheOtherMac() async throws {
        defer { finish() }
        let first = try await connect(one, "One"), second = try await connect(other, "Other")
        second.controllers[1]?.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        let old = try #require(first.windows.first)
        one.peer?.send(.windows([old, RemoteWindow(id: 2, app: "Safari", title: "New", frame: old.frame)]))
        one.peer?.send(.windowOpened(windowID: 2))
        try await eventually { first.floating == [1, 2] }
        #expect(second.hasFocusedWindow && !first.hasFocusedWindow)
        #expect(!one.received.contains(.focus(windowID: 2)))
    }

    @Test func foldsAMacAwayAndRemembersIt() async throws {
        defer { finish() }
        let first = try await connect(one, "One"), second = try await connect(other, "Other")
        first.listedApp = "Safari"
        first.isExpanded = false
        #expect(first.listedApp == nil && second.isExpanded)
        #expect(macs.store.connections.map(\.isCollapsed) == [true, nil])
        // The editor doesn't show it, and mustn't lose it.
        #expect(ConnectionDraft(macs.store.connections[0]).connection?.isCollapsed == true)
        first.isExpanded = true
        #expect(macs.store.connections[0].isCollapsed == false)
    }

    @Test func oneFailingLeavesTheOther() async throws {
        defer { finish() }
        let first = try await connect(one, "One"), second = try await connect(other, "Other")
        other.peer?.close()
        try await eventually { second.phase == .disconnected }
        #expect(macs.errorMessage?.contains("Other") == true)
        #expect(macs.connected.count == 1 && macs.shown === first && first.controllers[1] != nil)
        macs.errorMessage = nil
        #expect(macs.errorMessage == nil)
    }

    @Test func oneWindowHasTheKeyboardAndTheClipboardReachesBoth() async throws {
        defer { finish() }
        let first = try await connect(one, "One"), second = try await connect(other, "Other")
        func focus(_ model: ClientModel) { model.controllers[1]?.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification)) }
        func got(_ agent: FakeAgent, _ text: String) -> Bool { agent.shared.contains(.clipboard(ClipboardContent(text: text))) }
        pasteboard.clearContents()
        pasteboard.setString("copied", forType: .string)
        focus(first)
        #expect(first.hasFocusedWindow && !second.hasFocusedWindow && macs.target === first)
        focus(second)
        #expect(!first.hasFocusedWindow && second.hasFocusedWindow && macs.target === second)
        try await eventually { got(one, "copied") && got(other, "copied") }
        // Copied on one, pasted on the other.
        other.peer?.send(.clipboard(ClipboardContent(text: "from the other")))
        try await eventually { pasteboard.string(forType: .string) == "from the other" }
        focus(first)
        try await eventually { got(one, "from the other") }
        #expect(!got(other, "from the other"))
        // Closing one Mac leaves the other's window its keyboard.
        second.disconnect()
        #expect(first.hasFocusedWindow)
    }
}

@Suite(.serialized, .timeLimit(.minutes(1)))
struct ConnectionListTests {
    @Test func listIsSavedEditedAndDeleted() {
        let file = temporaryFile()
        let store = ConnectionStore(file: file)
        var office = SavedConnection(name: "Office", route: .ssh(destination: "me@office", port: 2222), code: "A", color: .red)
        store.save(office)
        store.save(SavedConnection(name: "Lab", route: .address(host: "10.0.0.5", port: 47800), code: "B", color: .blue))
        office.name = "Office Mac"
        store.save(office)
        #expect(ConnectionStore(file: file).connections.map(\.name) == ["Office Mac", "Lab"])
        #expect(ConnectionStore(file: file).connections.first == office)
        store.delete(office)
        #expect(ConnectionStore(file: file).connections.map(\.name) == ["Lab"])
    }

    @Test func newAndOlderConnectionsGetDifferentColors() throws {
        let file = temporaryFile()
        try file.save((1...3).map { SavedConnection(name: "\($0)", route: .address(host: "10.0.0.\($0)", port: 47800), code: "A", color: $0 == 1 ? .orange : nil) })
        let store = ConnectionStore(file: file)
        #expect(store.connections.map(\.color) == [.orange, .blue, .purple])
        #expect(store.unusedColor == .green)
        #expect(ConnectionDraft(store.connections[0]).color == .orange)
        // Once all are taken, the first one again.
        for color in ConnectionColor.allCases.dropFirst(3) { store.save(SavedConnection(name: "", route: .address(host: "a", port: 1), code: "", color: color)) }
        #expect(store.unusedColor == .blue)
    }

    @Test func badgesTravelAsText() {
        for color in ConnectionColor.allCases {
            for isLocked in [false, true] {
                let badge = DockIcons.Badge(color: color, isLocked: isLocked)
                #expect(DockIcons.Badge(line: badge.line) == badge)
            }
        }
        #expect(DockIcons.Badge(line: "lock") == nil && DockIcons.Badge(line: "") == nil)
    }

    /// Lists from before there was a choice.
    @Test func olderListsAreStandard() throws {
        let connection = SavedConnection(name: "Lab", route: .address(host: "10.0.0.5", port: 47800), code: "B")
        let data = try JSONEncoder().encode(connection)
        #expect(!String(decoding: data, as: UTF8.self).contains("quality"))
        #expect(ConnectionDraft(try JSONDecoder().decode(SavedConnection.self, from: data)).quality == .standard)
    }

    @Test func editorKeepsTheQuality() {
        var draft = ConnectionDraft(SavedConnection(name: "Lab", route: .address(host: "10.0.0.5", port: 47800), code: PairingCode.random().value))
        draft.quality = .highPerformance
        #expect(draft.connection?.quality == .highPerformance)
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
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DRIFTPANES_CONNECT"] != nil))
    func connectsToARealAgent() async throws {
        let environment = ProcessInfo.processInfo.environment
        let name = try #require(environment["DRIFTPANES_CONNECT"])
        let model = ClientModel(clipboard: Clipboard(pasteboard: .withUniqueName()))
        var connection = try #require(model.store.connections.first { $0.name == name })
        if case .ssh(let destination, let port, _) = connection.route, let agentPort = environment["DRIFTPANES_AGENT_PORT"].flatMap({ UInt16($0) }) {
            connection.route = .ssh(destination: destination, port: port, agentPort: agentPort)
        }
        model.isListVisible = true
        model.pairs = false
        model.connect(to: connection)
        for _ in 0..<300 where model.status == nil && model.errorMessage == nil { try await Task.sleep(for: .milliseconds(100)) }
        try await Task.sleep(for: .seconds(5))
        print("LIVE phase=\(model.phase) status=\(describe(model.status)) windows=\(model.windows.count) (on screen \(model.windows.count { $0.isOnScreen })) thumbnails=\(model.thumbnails.count) icons=\(model.icons.count) error=\(model.errorMessage ?? "none")")
        #expect(model.phase == .connected(name))
        model.disconnect()
    }

    /// Opt-in: connects to all saved connections named in DRIFTPANES_CONNECT_ALL, separated by commas, at the same time.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DRIFTPANES_CONNECT_ALL"] != nil))
    func connectsToSeveralRealAgents() async throws {
        let names = try #require(ProcessInfo.processInfo.environment["DRIFTPANES_CONNECT_ALL"]).split(separator: ",").map(String.init)
        let macs = Macs { Clipboard(pasteboard: .withUniqueName()) }
        defer { macs.disconnectAll() }
        for name in names {
            macs.connect(to: try #require(macs.store.connections.first { $0.name == name }))
            macs.shown?.pairs = false
        }
        for _ in 0..<400 where macs.connected.count < names.count || macs.connected.contains(where: \.windows.isEmpty) { try await Task.sleep(for: .milliseconds(100)) }
        try await Task.sleep(for: .seconds(8))
        for mac in macs.connected {
            print("LIVE \(mac.name) color=\(mac.color) windows=\(mac.windows.count) icons=\(mac.icons.count) control=\(mac.status?.canControl == true) locked=\(mac.lock != nil) direct=\(mac.isDirect)")
        }
        print("LIVE error=\(macs.errorMessage ?? "none")")
        #expect(macs.connected.count == names.count)
    }

    @Test(arguments: [("WhatsApp", "WhatsApp"), ("\u{200E}WhatsApp", "WhatsApp"), ("../../x", "x"), ("../..", "Remote App"), ("", "Remote App")])
    func dockIconNamesStayInTheirFolder(app: String, name: String) {
        #expect(DockIcons.fileName(for: app) == name)
    }

    /// Opt-in: puts a real icon in the Dock and clicks it. Needs Accessibility and the path of a built client.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DRIFTPANES_DOCK"] != nil))
    func dockIconReportsClicksAndLeaves() async throws {
        let dockPID = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first).processIdentifier
        var clicked: [String] = [], quit: [String] = []
        let mac = UUID()
        let dock = DockIcons(executable: URL(filePath: ProcessInfo.processInfo.environment["DRIFTPANES_DOCK"]!)) { clicked.append($0.app) } onQuit: { quit.append($0.app) } onStop: { _ in }
        func item() -> AXUIElement? {
            func children(_ element: AXUIElement) -> [AXUIElement] {
                var value: CFTypeRef?
                AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value)
                return value as? [AXUIElement] ?? []
            }
            return children(AXUIElementCreateApplication(dockPID)).flatMap(children).first {
                var title: CFTypeRef?
                AXUIElementCopyAttributeValue($0, kAXTitleAttribute as CFString, &title)
                return title as? String == "Driftpanes Dock Test"
            }
        }
        dock.show([DockIcons.Key(mac: mac, app: "Driftpanes Dock Test"): DockIcons.Icon(
            picture: NSWorkspace.shared.icon(forFile: "/System/Applications/Notes.app"), badge: DockIcons.Badge(color: .orange), mac: "Test")])
        try await eventually { item() != nil }
        try await Task.sleep(for: .milliseconds(1500))
        #expect(clicked.isEmpty)
        AXUIElementPerformAction(try #require(item()), kAXPressAction as CFString)
        try await eventually { clicked.contains("Driftpanes Dock Test") }
        // Quitting is up to the remote app, so the icon stays.
        let helper = try #require(NSWorkspace.shared.runningApplications.first { $0.localizedName == "Driftpanes Dock Test" })
        helper.terminate()
        try await eventually { quit == ["Driftpanes Dock Test"] }
        #expect(!helper.isTerminated)
        dock.show([:])
        try await eventually { item() == nil }
    }

    /// Opt-in: clicks into the window whose title contains DRIFTPANES_TYPE_INTO, types a line and saves with Command-S.
    /// Point it at a scratch document only.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DRIFTPANES_TYPE_INTO"] != nil))
    func typesIntoARealWindow() async throws {
        _ = NSApplication.shared
        let environment = ProcessInfo.processInfo.environment
        let title = try #require(environment["DRIFTPANES_TYPE_INTO"])
        var connection = try #require(ConnectionStore().connections.first { $0.name == environment["DRIFTPANES_CONNECT"] })
        if case .ssh(let destination, let port, _) = connection.route {
            connection.route = .ssh(destination: destination, port: port, agentPort: environment["DRIFTPANES_AGENT_PORT"].flatMap { UInt16($0) })
        }
        let model = ClientModel(clipboard: Clipboard(pasteboard: .withUniqueName()))
        defer { model.disconnect() }
        model.pairs = false
        model.connect(to: connection)
        for _ in 0..<200 where !model.windows.contains(where: { $0.title.contains(title) }) { try await Task.sleep(for: .milliseconds(100)) }
        print("LIVE status=\(describe(model.status)) windows=\(model.windows.count) error=\(model.errorMessage ?? "none")")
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
        let model = ClientModel(store: ConnectionStore(file: temporaryFile()))
        model.connect(to: SavedConnection(name: "Nowhere", route: .ssh(destination: "127.0.0.1", port: 1), code: PairingCode.random().value))
        try await eventually { model.errorMessage != nil }
        #expect(model.errorMessage?.contains("Connection refused") == true)
        #expect(model.phase == .disconnected)
    }

    /// Whoever listens there instead could ask for the password of the other Mac.
    @Test func refusesAPortSomeoneElseTook() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { $0.cancel() }
        listener.start(queue: .main)
        defer { listener.cancel() }
        try await eventually { listener.port.map { $0.rawValue > 0 } ?? false }
        let port = try #require(listener.port?.rawValue)
        #expect(SSHTunnel.listens(getpid(), on: port))
        // One that no test can have.
        #expect(!SSHTunnel.listens(getpid(), on: 1))
        #expect(!SSHTunnel.listens(getppid(), on: port))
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

        let model = ClientModel(store: ConnectionStore(file: temporaryFile()), sshExecutable: script)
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
        for title in ["Driftpanes", "Edit"] { menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = NSMenu(title: title) }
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
        #expect(main.items.map(\.title) == ["Driftpanes", "Editor", "Edit"])
        let edit = try #require(main.items[2].submenu)
        #expect(edit.items[1].isSeparatorItem)
        #expect(!edit.items[2].isEnabled)

        mirror.show(entries(canCopy: true))
        #expect(main.items[2].submenu === edit, "Same structure must update in place")
        edit.performActionForItem(at: 2)
        #expect(picked?.0 == [2, 2])
        #expect(picked?.1 == "Copy")

        mirror.restoreLocalMenus()
        #expect(main.items.map(\.title) == ["Driftpanes", "Edit"])
        mirror.restoreLocalMenus()
        #expect(main.items.count == 2)
    }
}

@Suite struct DockPlaceTests {
    private let screen = CGRect(x: 0, y: 0, width: 1600, height: 1000)

    @Test func pointsAwayFromTheDockOnEverySide() {
        let bottom = DockPlace(pointer: CGPoint(x: 800, y: 30), screen: screen, usable: CGRect(x: 0, y: 80, width: 1600, height: 890))
        #expect(bottom.edge == .maxY && bottom.point == CGPoint(x: 800, y: 80 + DockPlace.label.height))
        let left = DockPlace(pointer: CGPoint(x: 30, y: 500), screen: screen, usable: CGRect(x: 80, y: 0, width: 1520, height: 970))
        #expect(left.edge == .maxX && left.point == CGPoint(x: 80 + DockPlace.label.width, y: 500))
        let right = DockPlace(pointer: CGPoint(x: 1570, y: 500), screen: screen, usable: CGRect(x: 0, y: 0, width: 1520, height: 970))
        #expect(right.edge == .minX && right.point == CGPoint(x: 1520 - DockPlace.label.width, y: 500))
    }

    @Test func guessesTheNearestSideWhenTheDockHides() {
        let place = DockPlace(pointer: CGPoint(x: 700, y: 25), screen: screen, usable: CGRect(x: 0, y: 0, width: 1600, height: 970))
        #expect(place.edge == .maxY && place.point == CGPoint(x: 700, y: 70 + DockPlace.label.height))
    }
}

/// Runs the real script on this Mac, in a folder of its own and with stand-ins for `open`, `pgrep` and `codesign`: it never
/// touches an installed agent.
struct AgentInstallerTests {
    private let home = URL.temporaryDirectory.appending(path: UUID().uuidString)

    private func write(_ text: String, to path: String) throws {
        let file = home.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }

    private func install(opens: Bool = true) async throws -> AgentInstaller.Installed {
        try write("#!/bin/sh\nexport HOME=\"\(home.path)\" PATH=\"\(home.path)/bin:$PATH\" DRIFTPANES_APPLICATIONS=\"\(home.path)/Shared\"\nfor last; do :; done\nexec /bin/zsh -c \"$last\"\n", to: "ssh")
        try write("#!/bin/sh\n\(opens ? "touch \"$HOME/opened\"" : "exit 1")\n", to: "bin/open")
        try write("#!/bin/sh\n[ -e \"$HOME/opened\" ] && echo 999999\n", to: "bin/pgrep")
        try write("#!/bin/sh\nfor last; do :; done\n[ -d \"$last\" ]\n", to: "bin/codesign")
        try write("\"\(PairingCode("ABCDEFGHJKLMNPQRSTUV")?.value ?? PairingCode.random().value)\"", to: "Library/Application Support/Driftpane/agent-code.json")
        try write("new", to: "zip/Driftpanes Agent.app/version")
        let zip = home.appending(path: "agent.zip")
        let ditto = try Process.run(URL(filePath: "/usr/bin/ditto"), arguments: ["-ck", home.appending(path: "zip").path, zip.path])
        ditto.waitUntilExit()
        return try await AgentInstaller.install(zip, on: "somewhere", port: nil, sshExecutable: home.appending(path: "ssh"))
    }

    @Test func aNewOneGoesWhereEveryoneCanOpenIt() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home.appending(path: "Shared"), withIntermediateDirectories: true)
        _ = try await install()
        #expect(installed == nil)
        #expect(try String(contentsOf: home.appending(path: "Shared/Driftpanes Agent.app/version"), encoding: .utf8) == "new")
    }

    /// Only they can replace it.
    @Test func leavesTheAppOfSomeoneElseAlone() async throws {
        let theirs = home.appending(path: "Shared/Driftpanes Agent.app")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: theirs.path)
            try? FileManager.default.removeItem(at: home)
        }
        try write("theirs", to: "Shared/Driftpanes Agent.app/version")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: theirs.path)
        _ = try await install()
        #expect(installed == "new")
        #expect(try String(contentsOf: theirs.appending(path: "version"), encoding: .utf8) == "theirs")
    }

    /// It would only run until the next login, which opens the shared one again.
    @Test func doesNotReplaceTheRunningAppOfSomeoneElse() async throws {
        let theirs = home.appending(path: "Shared/Driftpanes Agent.app")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: theirs.path)
            try? FileManager.default.removeItem(at: home)
        }
        try write("theirs", to: "Shared/Driftpanes Agent.app/version")
        try write("#!/bin/sh\necho \"$HOME/Shared/Driftpanes Agent.app/Contents/MacOS/DriftAgent\"\n", to: "bin/ps")
        try write("", to: "opened")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: theirs.path)
        await #expect { try await install() } throws: { $0.localizedDescription.contains("only they can update it") }
        #expect(installed == nil)
    }

    private var installed: String? { try? String(contentsOf: home.appending(path: "Applications/Driftpanes Agent.app/version"), encoding: .utf8) }

    @Test func installsAndReadsTheCode() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try write("old", to: "Applications/Driftpanes Agent.app/version")
        let agent = try await install()
        let saved = try JSONDecoder().decode(String.self, from: Data(contentsOf: home.appending(path: "Library/Application Support/Driftpane/agent-code.json")))
        #expect(agent.code.value == saved && agent.userID == getuid())
        #expect(installed == "new")
        // Nothing is left behind.
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.appending(path: "Applications").path) == ["Driftpanes Agent.app"])
    }

    @Test func saysWhenItCouldNotBeOpened() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        await #expect { try await install(opens: false) } throws: { $0.localizedDescription.contains("logged in on that Mac's screen") }
    }

    /// Opt-in: installs the zip in DRIFTPANES_AGENT on the saved SSH connection named in DRIFTPANES_INSTALL. Never shows the code.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DRIFTPANES_INSTALL"] != nil))
    func installsOnARealMac() async throws {
        let environment = ProcessInfo.processInfo.environment
        let connection = try #require(ConnectionStore().connections.first { $0.name == environment["DRIFTPANES_INSTALL"] })
        guard case .ssh(let destination, let port, _) = connection.route else {
            Issue.record("Not an SSH connection")
            return
        }
        let agent = try await AgentInstaller.install(URL(filePath: try #require(environment["DRIFTPANES_AGENT"])), on: destination, port: port)
        let isSaved = agent.code.value == PairingCode(connection.code)?.value
        #expect(isSaved, "The agent there has another pairing code than the saved connection")
    }

    @Test func refusesOptionsAsDestination() async {
        await #expect(throws: SSHTunnel.Failure.self) {
            try await AgentInstaller.install(URL(filePath: "/dev/null"), on: "-oProxyCommand=true", port: nil, sshExecutable: URL(filePath: "/usr/bin/false"))
        }
        #expect(!AgentInstaller.script.contains("'"))
    }
}
