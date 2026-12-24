import Foundation
import Testing
@testable import DriftCore

struct WireTests {
    private func roundTrip(_ packet: Packet) throws -> Packet {
        let data = try Wire.encode(packet)
        let header = try Wire.decodeHeader(data.prefix(Wire.headerSize))
        #expect(header.length == data.count - Wire.headerSize)
        return try Wire.decodeBody(data.dropFirst(Wire.headerSize), kind: #require(header.kind))
    }

    @Test(arguments: [
        Message.agent(.windows([RemoteWindow(id: 7, app: "Café", title: "日本", frame: CGRect(x: -10, y: 5, width: 800, height: 600))])),
        .agent(.videoFormat(windowID: 1, parameterSets: [Data([1, 2]), Data()], pixelsPerPoint: 2)),
        .client(.mouse(MouseInput(windowID: 3, phase: .down, button: 1, position: CGPoint(x: 0.5, y: 1), clickCount: 2, modifiers: 1 << 20))),
        .client(.releaseAllInput),
        .client(.newWindow(appID: "chess")),
        .client(.quitRunningApp(appID: "chess")),
        .client(.answerPrompt(id: 9, values: ["ana", "made up"], button: 0)),
        .agent(.systemPrompt(SystemPrompt(id: 9, elements: [.text("Hello"), .field(.init(name: "Password", isSecret: true)), .button("OK", isDefault: true)]))),
        .agent(.systemPrompt(nil)),
        .link(.ping),
        .shared(.clipboard(ClipboardContent(text: "hello"))),
        .agent(.menu(windowID: 1, entries: [MenuEntry(title: "File", children: [MenuEntry(title: "Open", shortcut: "o", shortcutModifiers: 1 << 20)])])),
        .agent(.popups([Popup(id: 2, parentID: 1, frame: CGRect(x: 1, y: 2, width: 3, height: 4), offset: CGPoint(x: -5, y: 6))])),
    ])
    func messagesRoundTrip(message: Message) throws {
        #expect(try roundTrip(.message(message)) == .message(message))
    }

    @Test func videoRoundTrips() throws {
        let packet = Packet.video(VideoFrame(windowID: 0xDEAD_BEEF, isKeyframe: true, data: Data([0, 255, 3])))
        #expect(try roundTrip(packet) == packet)
        let roomy = Packet.video(VideoFrame(windowID: 1, isKeyframe: false, content: .init(width: 1433, height: 805), data: Data([7])))
        #expect(try roundTrip(roomy) == roomy)
    }

    /// Or windows would stand still while files are copied, and sound would stop while they move.
    @Test func soundComesBeforeVideoBeforeFiles() {
        for quality in StreamQuality.allCases {
            #expect(Backlog.background + FileSender.chunkSize < quality.backlogLimit)
            #expect(quality.backlogLimit < Backlog.sound)
        }
    }

    @Test func rejectsHostileHeaders() {
        #expect(throws: Wire.WireError.bodyTooLarge(0xFFFF_FFFF)) { try Wire.decodeHeader(Data([255, 255, 255, 255, 0])) }
        #expect(throws: Wire.WireError.malformedVideo) { try Wire.decodeBody(Data([1, 2]), kind: .video) }
    }
}

struct InputTests {
    private func mouse(_ phase: MouseInput.Phase, _ x: Double, _ y: Double) -> MouseInput {
        MouseInput(windowID: 1, phase: phase, button: 0, position: CGPoint(x: x, y: y), clickCount: 1, modifiers: 0)
    }

    @Test func dragUsesTheFrameFromMouseDown() {
        var mapper = PointerMapper()
        let start = CGRect(x: 100, y: 100, width: 200, height: 100)
        let moved = start.offsetBy(dx: 50, dy: 0)
        #expect(mapper.location(for: mouse(.down, 0.5, 0.5), frame: start) == CGPoint(x: 200, y: 150))
        #expect(mapper.location(for: mouse(.drag, 0.75, 0.5), frame: moved) == CGPoint(x: 250, y: 150))
        #expect(mapper.location(for: mouse(.up, 0.75, 0.5), frame: moved) == CGPoint(x: 250, y: 150))
        #expect(mapper.location(for: mouse(.move, 0, 0), frame: moved) == CGPoint(x: 150, y: 100))
    }

    @Test func modifiersReportDownThenUp() {
        var tracker = ModifierTracker()
        #expect(tracker.isDown(keyCode: 56, flags: .maskShift) == true)
        #expect(tracker.isDown(keyCode: 60, flags: .maskShift) == true)
        // Right shift released while left is still held: the flag stays set.
        #expect(tracker.isDown(keyCode: 60, flags: .maskShift) == false)
        #expect(tracker.isDown(keyCode: 56, flags: []) == false)
        #expect(tracker.isDown(keyCode: 57, flags: .maskAlphaShift) == nil)
    }
}

struct AgentPortTests {
    @Test func everyoneOnAMacGetsAPortOfTheirOwn() {
        #expect(AgentPorts.free(besides: []) == Service.defaultPort)
        #expect(AgentPorts.free(besides: [Service.defaultPort + 1]) == Service.defaultPort)
        #expect(AgentPorts.free(besides: [Service.defaultPort, Service.defaultPort + 1]) == Service.defaultPort + 2)
    }

    @Test func onlyANewOneGoesElsewhereWhenItsPortIsInUse() {
        let first = Service.defaultPort
        // Whoever has it, also an agent that doesn't say so or another app.
        #expect(AgentPorts.next(after: [first], isSettled: false, taken: []) == first + 1)
        #expect(AgentPorts.next(after: [first, first + 1], isSettled: false, taken: [first + 2]) == first + 3)
        // The clients of the other look for it there, so it waits, unless that port is someone else's now.
        #expect(AgentPorts.next(after: [first], isSettled: true, taken: [first + 1]) == nil)
        #expect(AgentPorts.next(after: [first], isSettled: true, taken: [first]) == first + 1)
        #expect(AgentPorts.next(after: Array(first..<first + 100), isSettled: false, taken: []) == nil)
        #expect([first, first + 1, 5000].map(AgentPorts.number) == [1, 2, 1])
    }
}
