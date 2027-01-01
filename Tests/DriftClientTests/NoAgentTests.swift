import AppKit
import DriftCore
import Network
import Testing
@testable import DriftClient

@Suite(.serialized, .timeLimit(.minutes(1)))
struct NoAgentClientTests {
    /// Stands in for `ssh`: its tunnel leads to a port where nothing listens, and the console there belongs to `owner`.
    private func ssh(owner: String) throws -> URL {
        let script = URL.temporaryDirectory.appending(path: "driftpanes-ssh-\(UUID().uuidString)")
        try """
        #!/usr/bin/python3
        import socket, sys
        if "-L" not in sys.argv:
            print("\(owner)")
            sys.exit(0)
        server = socket.create_server(("127.0.0.1", int(sys.argv[sys.argv.index("-L") + 1].split(":")[1])))
        while True: server.accept()[0].close()
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    private func failure(owner: String) async throws -> ClientModel {
        let script = try ssh(owner: owner)
        defer { try? FileManager.default.removeItem(at: script) }
        let model = ClientModel(store: ConnectionStore(file: temporaryFile()), clipboard: Clipboard(pasteboard: .withUniqueName()), sshExecutable: script)
        model.pairs = false
        model.connect(to: SavedConnection(name: "Mini", route: .ssh(destination: "mini", port: nil), code: FakeAgent().code.value))
        try await eventually { model.errorMessage != nil }
        return model
    }

    @Test func saysThatNobodyIsLoggedInAndOffersScreenSharing() async throws {
        let model = try await failure(owner: "root")
        #expect(model.errorMessage?.contains("nobody is logged in there") == true && model.offersScreenSharing)
        #expect(model.phase == .disconnected)
        // The offer goes with its message.
        model.errorMessage = nil
        #expect(!model.offersScreenSharing)
        model.disconnect()
    }

    @Test func saysThatSomeoneIsThere() async throws {
        let model = try await failure(owner: "someone")
        #expect(model.errorMessage?.contains("Someone is logged in there") == true && model.offersScreenSharing)
        model.disconnect()
    }

    /// A name on the network can be anyone's, and the user types that Mac's password into Screen Sharing.
    @Test func screenSharingGoesOnlyWhereTheAgentAnswered() async throws {
        var opened: [URL] = []
        let sharing = ScreenSharing(sshExecutable: URL(filePath: "/usr/bin/false")) { opened.append($0) }
        let connection = SavedConnection(name: "Studio", route: .network(serviceName: "Studio"), code: "")
        await #expect(throws: SSHTunnel.Failure.self) { try await sharing.show(connection, found: nil) }
        try await sharing.show(connection, found: .hostPort(host: "192.168.1.21", port: 47800))
        #expect(opened.map(\.absoluteString) == ["vnc://192.168.1.21"])
    }

    @Test func keepsNoAddressForAMacThatHasAFixedOne() async throws {
        let agent = FakeAgent()
        let port = try await agent.start()
        let model = ClientModel(store: ConnectionStore(file: temporaryFile()), clipboard: Clipboard(pasteboard: .withUniqueName()))
        model.pairs = false
        // By address nothing is kept: the address is the route.
        let byAddress = SavedConnection(name: "Fake", route: .address(host: "127.0.0.1", port: port.rawValue), code: agent.code.value)
        model.store.save(byAddress)
        model.connect(to: byAddress)
        try await eventually { model.isConnected }
        #expect(model.store.connections[0].address == nil)
        model.disconnect()
        agent.stop()
    }

    @Test func offersScreenSharingOnlyWithTheErrorItAnswers() async throws {
        let model = ClientModel(store: ConnectionStore(file: temporaryFile()), clipboard: Clipboard(pasteboard: .withUniqueName()))
        model.pairs = false
        model.sendWake = { _ in }
        model.connect(to: SavedConnection(name: "Mini", route: .address(host: "127.0.0.1", port: 1), code: FakeAgent().code.value))
        try await eventually { model.errorMessage != nil }
        #expect(model.errorMessage?.contains("Check that it's on") == true && model.offersScreenSharing)
        // Its own error isn't one that Screen Sharing answers.
        model.errorMessage = "Couldn't open Screen Sharing for Mini."
        #expect(!model.offersScreenSharing)
        model.disconnect()
    }
}
