import CoreGraphics
import DriftCore
import Testing
@testable import DriftAgent

/// macOS's password prompts, on their way to the client and back.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct PromptTests {
    private let mac = FakeMac()
    private var prompts: [SystemPrompt?] { mac.received.compactMap { if case .systemPrompt(let prompt) = $0 { .some(prompt) } else { nil } } }
    private let window = WindowInfo(id: 70, pid: 960, layer: 1000, alpha: 1, frame: CGRect(x: 100, y: 100, width: 260, height: 380), title: "", isOnScreen: true)

    private func ask(_ text: String = "App wants to update.") {
        mac.prompt = [.text(text), .field(.init(name: "Password", isSecret: true)), .button("OK", isDefault: true), .button("Cancel", isDefault: false)]
    }

    @Test func passesOnAPromptAndItsAnswer() async throws {
        defer { mac.stop() }
        try await mac.connect()
        ask()
        mac.windows.append(window)
        // Nobody uses this Mac from there yet.
        try await Task.sleep(for: .milliseconds(700))
        #expect(prompts.isEmpty)
        mac.peer?.send(.startStream(windowID: 1))
        try await eventually { prompts.count == 1 }
        #expect(prompts[0]?.id == 70 && prompts[0]?.buttons == ["OK", "Cancel"])
        // It's no window of the app, and never a pop-up that takes keys.
        #expect(!mac.received.contains { if case .popups(let all) = $0 { all.contains { $0.id == 70 } } else { false } })

        mac.peer?.send(.answerPrompt(id: 71, values: ["made up"], button: 0))
        mac.peer?.send(.answerPrompt(id: 70, values: [], button: 0))
        mac.peer?.send(.answerPrompt(id: 70, values: ["made up"], button: 0))
        try await eventually { mac.promptAnswers == ["0 [\"made up\"]"] }
        // Still there: it wasn't the right one.
        try await eventually { prompts.last??.refusals == 1 }
        mac.windows.removeAll { $0.id == 70 }
        try await eventually { prompts.last == .some(nil) }
        #expect(!mac.server.activity.events.contains { $0.text.contains("made up") || $0.text.contains("update") })
    }

    @Test func staysAwayFromALockedMac() async throws {
        defer { mac.stop() }
        try await mac.connect()
        mac.peer?.send(.startStream(windowID: 1))
        ask()
        mac.windows.append(window)
        try await eventually { prompts.count == 1 }
        mac.state.isLocked = true
        try await eventually { prompts.last == .some(nil) }
        mac.peer?.send(.answerPrompt(id: 70, values: ["made up"], button: 0))
        try await Task.sleep(for: .milliseconds(300))
        #expect(mac.promptAnswers.isEmpty)
    }

    @Test func saysSoWhenItCantBeRead() async throws {
        defer { mac.stop() }
        try await mac.connect()
        mac.peer?.send(.startStream(windowID: 1))
        mac.windows.append(window)
        try await eventually { prompts.count == 1 }
        #expect(prompts[0]?.isReadable == false)
    }
}
