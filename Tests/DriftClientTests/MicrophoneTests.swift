import AppKit
import DriftCore
import Foundation
import Testing
@testable import DriftClient

/// Stands in for the microphone, and for the question whether the app may use it.
final class FakeRecorder {
    var isAllowed = true
    var hasMicrophone = true
    private(set) var starts = 0
    private(set) var isRecording = false
    private(set) var take: MicrophoneSystem.Take?
    private(set) var unplug: () -> Void = {}

    var system: MicrophoneSystem {
        MicrophoneSystem { self.isAllowed } record: { take, onEnd in
            guard self.hasMicrophone else { return nil }
            self.starts += 1
            (self.isRecording, self.take, self.unplug) = (true, take, onEnd)
            return { self.isRecording = false }
        }
    }

    /// A tone, long enough for some packets.
    func hear() {
        let samples = (0..<9600).map { sin(Float($0) * 0.05) / 2 }
        samples.withUnsafeBufferPointer { take?($0) }
    }
}

@Suite(.serialized, .timeLimit(.minutes(1)))
struct MicrophoneTests {
    private let one = FakeAgent(), other = FakeAgent()
    private let macs: Macs

    init() { macs = Macs(store: ConnectionStore(file: temporaryFile())) { Clipboard(pasteboard: .withUniqueName()) } }

    private func finish() {
        macs.disconnectAll()
        one.stop()
        other.stop()
    }

    private func status(isLocked: Bool = false, version: Int = AgentStatus.currentVersion) -> AgentMessage {
        .status(AgentStatus(name: "Fake", canCapture: true, canControl: true, isLocked: isLocked, version: version))
    }

    private func connect(_ agent: FakeAgent, _ name: String, version: Int = AgentStatus.currentVersion) async throws -> (ClientModel, FakeRecorder) {
        _ = NSApplication.shared
        let port = try await agent.start()
        let connection = SavedConnection(name: name, route: .address(host: "127.0.0.1", port: port.rawValue), code: agent.code.formatted)
        macs.store.save(connection)
        macs.connect(to: connection)
        let model = try #require(macs.session(for: connection)), recorder = FakeRecorder()
        model.microphone.system = recorder.system
        try await eventually { agent.peer != nil && model.isConnected }
        agent.peer?.send(status(version: version))
        try await eventually { model.status != nil }
        return (model, recorder)
    }

    private func turnOn(_ model: ClientModel, _ agent: FakeAgent) async throws {
        let asked = agent.received.count { $0 == .microphone(true) }
        model.usesMicrophone = true
        try await eventually { agent.received.count { $0 == .microphone(true) } > asked }
        agent.peer?.send(.microphoneState(.playing(device: "BlackHole 2ch")))
        try await eventually { model.microphone.isOn }
    }

    @Test func isOffUntilTurnedOnAndTheOtherMacIsReady() async throws {
        defer { finish() }
        let (model, recorder) = try await connect(one, "One")
        #expect(!model.usesMicrophone && !one.received.contains(.microphone(true)))
        // An answer nobody asked for doesn't open it.
        one.peer?.send(.microphoneState(.playing(device: "BlackHole 2ch")))
        try await Task.sleep(for: .milliseconds(100))
        #expect(recorder.starts == 0)
        model.usesMicrophone = true
        try await eventually { one.received.contains(.microphone(true)) }
        #expect(recorder.starts == 0 && !model.microphone.isOn)
        one.peer?.send(.microphoneState(.playing(device: "BlackHole 2ch")))
        try await eventually { model.microphone.isOn }
        #expect(recorder.isRecording && model.microphone.device == "BlackHole 2ch")
        recorder.hear()
        try await eventually { one.sounds.count >= 5 }
        #expect(one.sounds[0].isStart && one.sounds[0].sampleRate == 48_000)
        model.usesMicrophone = false
        #expect(!recorder.isRecording)
        try await eventually { one.received.contains(.microphone(false)) }
        // Still on its way from the microphone when it was turned off.
        let count = one.sounds.count
        recorder.hear()
        try await Task.sleep(for: .milliseconds(100))
        #expect(one.sounds.count == count)
        #expect(macs.activity.events.map(\.text).filter { $0.hasPrefix("Microphone") } == ["Microphone on", "Microphone off"])
    }

    @Test func onlyOneMacGetsIt() async throws {
        defer { finish() }
        let (first, firstRecorder) = try await connect(one, "One"), (second, secondRecorder) = try await connect(other, "Other")
        try await turnOn(first, one)
        try await turnOn(second, other)
        #expect(!first.usesMicrophone && !firstRecorder.isRecording && secondRecorder.isRecording)
        try await eventually { one.received.contains(.microphone(false)) }
    }

    @Test func endsWhenLockedOrSilentOrDisconnected() async throws {
        defer { finish() }
        let (model, recorder) = try await connect(one, "One")
        try await turnOn(model, one)
        one.peer?.send(status(isLocked: true))
        try await eventually { !model.usesMicrophone }
        #expect(!recorder.isRecording && model.errorMessage?.contains("was locked, so the microphone is off") == true)
        model.usesMicrophone = true
        #expect(!model.usesMicrophone && model.errorMessage?.contains("locked") == true)
        one.peer?.send(status())
        try await eventually { model.lock == nil }
        #expect(!model.usesMicrophone)

        try await turnOn(model, one)
        model.stallTime = .seconds(-1)
        try await eventually { model.isStalled && !model.usesMicrophone }
        #expect(!recorder.isRecording && model.errorMessage?.contains("stopped answering, so the microphone is off") == true)
        model.stallTime = .seconds(60)
        try await eventually { !model.isStalled }

        try await turnOn(model, one)
        model.errorMessage = nil
        model.disconnect()
        #expect(!model.usesMicrophone && !recorder.isRecording && model.errorMessage == nil)
    }

    @Test func explainsWhyItIsOff() async throws {
        defer { finish() }
        let (model, recorder) = try await connect(one, "One")
        recorder.isAllowed = false
        model.usesMicrophone = true
        try await eventually { !model.usesMicrophone }
        #expect(model.errorMessage?.contains("System Settings") == true && !one.received.contains(.microphone(true)))
        recorder.isAllowed = true
        model.usesMicrophone = true
        try await eventually { one.received.contains(.microphone(true)) }
        one.peer?.send(.microphoneState(.noDevice))
        try await eventually { !model.usesMicrophone }
        #expect(model.errorMessage?.contains("brew install blackhole-2ch") == true && recorder.starts == 0)
        try await turnOn(model, one)
        recorder.unplug()
        #expect(!model.usesMicrophone && !recorder.isRecording && model.errorMessage?.contains("disconnected") == true)
        try await turnOn(model, one)
        one.peer?.send(.microphoneState(.deviceGone))
        try await eventually { !model.usesMicrophone }
        #expect(!recorder.isRecording)
        recorder.hasMicrophone = false
        model.usesMicrophone = true
        try await eventually { model.microphone.state == .waiting }
        one.peer?.send(.microphoneState(.playing(device: "BlackHole 2ch")))
        try await eventually { !model.usesMicrophone }
        #expect(model.errorMessage == "This Mac has no microphone.")
    }

    @Test func anOlderAgentIsNotAsked() async throws {
        defer { finish() }
        let (model, _) = try await connect(one, "One", version: 17)
        model.usesMicrophone = true
        #expect(!model.usesMicrophone && model.errorMessage?.contains("too old") == true)
    }
}
