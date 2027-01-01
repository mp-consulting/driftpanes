import AppKit
import DriftCore
import Network
import os
import Testing
@testable import DriftClient

@Suite(.serialized, .timeLimit(.minutes(1)))
struct WakeTests {
    private let agent = FakeAgent()
    private let address = "3c:22:fb:01:02:03"
    private let model = ClientModel(store: ConnectionStore(file: temporaryFile()), clipboard: Clipboard(pasteboard: .withUniqueName()))
    /// Instead of the network.
    private let sent = OSAllocatedUnfairLock(initialState: [[Data]]())

    init() {
        model.sendWake = { [sent] packets in sent.withLock { $0.append(packets) } }
        model.pairs = false
    }

    private func finish() {
        model.disconnect()
        agent.stop()
    }

    /// A port where nothing listens yet.
    private func freePort() async throws -> NWEndpoint.Port {
        let other = FakeAgent()
        let port = try await other.start()
        other.stop()
        try await Task.sleep(for: .milliseconds(200))
        return port
    }

    private func connection(_ port: NWEndpoint.Port, wakeAddresses: [String]?) -> SavedConnection {
        var connection = SavedConnection(name: "Fake", route: .address(host: "127.0.0.1", port: port.rawValue), code: agent.code.value)
        connection.wakeAddresses = wakeAddresses
        return connection
    }

    @Test func keepsTryingUntilItIsAwake() async throws {
        defer { finish() }
        let port = try await freePort()
        model.connect(to: connection(port, wakeAddresses: [address]))
        #expect(!model.isWaking)
        try await eventually { model.isWaking }
        #expect(model.phase == .connecting("Fake") && !model.isUpdatingAgent && model.errorMessage == nil)
        _ = try await agent.start(on: port)
        try await eventually { model.isConnected }
        #expect(!model.isWaking)
        let packets = sent.withLock { $0 }
        #expect(!packets.isEmpty && packets.allSatisfy { $0 == [WakeOnLAN.packet(for: address)] })
        // Nothing more once it's there.
        try await Task.sleep(for: .milliseconds(1500))
        #expect(sent.withLock { $0.count } == packets.count)
    }

    @Test func givesUpWithTheUsualError() async throws {
        defer { finish() }
        model.wakeTime = .seconds(1.5)
        model.connect(to: connection(try await freePort(), wakeAddresses: [address]))
        try await eventually { model.isWaking }
        try await eventually { model.errorMessage != nil }
        #expect(model.phase == .disconnected && !model.isWaking)
        #expect(model.errorMessage?.hasPrefix("Couldn't connect to Fake. Check that it's on and that the agent is running") == true)
    }

    @Test func theUserCanCancel() async throws {
        defer { finish() }
        model.connect(to: connection(try await freePort(), wakeAddresses: [address]))
        try await eventually { model.isWaking }
        model.disconnect()
        let count = sent.withLock { $0.count }
        try await Task.sleep(for: .milliseconds(1500))
        #expect(model.phase == .disconnected && !model.isWaking && model.errorMessage == nil && sent.withLock { $0.count } == count)
    }

    @Test func failsAtOnceWithoutAddresses() async throws {
        defer { finish() }
        model.connect(to: connection(try await freePort(), wakeAddresses: nil))
        try await eventually { model.errorMessage != nil }
        #expect(!model.isWaking && sent.withLock { $0.isEmpty })
    }

    /// It's awake then, and would note every attempt.
    @Test func doesNotWaitWhenTheKeyIsRefused() async throws {
        defer { finish() }
        var connection = connection(try await agent.start(), wakeAddresses: [address])
        connection.code = PairingCode.random().value
        model.connect(to: connection)
        try await eventually { model.errorMessage != nil || model.isWaking }
        #expect(!model.isWaking && model.phase == .disconnected)
    }

    @Test func sshGetsTheSameTime() async throws {
        defer { finish() }
        #expect(SSHTunnel.failure("me@office: Permission denied (publickey).").isRefusal && !SSHTunnel.failure("ssh: connect to host office port 22: Host is down").isRefusal)
        let script = URL.temporaryDirectory.appending(path: "driftpanes-ssh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: script) }
        func answer(_ text: String) throws {
            try "#!/bin/sh\necho '\(text)' >&2\nexit 255\n".write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        }
        try answer("Host is down")
        let model = ClientModel(store: ConnectionStore(file: temporaryFile()), clipboard: Clipboard(pasteboard: .withUniqueName()), sshExecutable: script)
        model.sendWake = { [sent] packets in sent.withLock { $0.append(packets) } }
        var connection = SavedConnection(name: "Fake", route: .ssh(destination: "office", port: nil), code: agent.code.value)
        connection.wakeAddresses = [address]
        model.connect(to: connection)
        try await eventually { model.isWaking }
        // Awake now, so there is nothing more to wait for.
        try answer("Permission denied")
        try await eventually { model.errorMessage != nil }
        #expect(model.errorMessage?.contains("sign-in was refused") == true && !model.isWaking)
    }

    @Test func savesTheAddressesOnlyWhenTheyChange() async throws {
        defer { finish() }
        let connection = connection(try await agent.start(), wakeAddresses: nil)
        model.store.save(connection)
        model.connect(to: connection)
        try await eventually { agent.peer != nil && model.isConnected }
        var saves = 0
        model.store.onChange = { saves += 1 }
        var status = AgentStatus(name: "Fake", canCapture: true, canControl: true)
        status.wakeAddresses = [address.uppercased(), "ff:ff:ff:ff:ff:ff"]
        agent.peer?.send(.status(status))
        try await eventually { model.store.connections[0].wakeAddresses == [address] }
        status.isLocked = true
        agent.peer?.send(.status(status))
        try await eventually { model.lock != nil }
        // An older agent doesn't tell.
        status.wakeAddresses = nil
        status.isLocked = false
        agent.peer?.send(.status(status))
        try await eventually { model.lock == nil }
        #expect(saves == 1 && model.store.connections[0].wakeAddresses == [address])
        // An editor opened before that doesn't lose them.
        model.store.saveEdited(connection)
        #expect(model.store.connections[0].wakeAddresses == [address])
    }
}
