import Foundation
import Network
import os
import Testing
@testable import DriftCore

struct FileTransferTests {
    private let root = URL.temporaryDirectory.appending(path: "driftpanes-test-\(UUID().uuidString)")

    private func make(_ path: String, _ text: String) throws -> URL {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    /// Sends every byte straight from the sender's list to a receiver.
    private func copy(_ items: [URL]) throws -> [URL] {
        let files = try FileSender.entries(of: items)
        let receiver = try FileReceiver(entries: files.map(\.entry), folder: root.appending(path: "received"))
        for (index, file) in files.enumerated() where file.entry.size > 0 {
            let data = try Data(contentsOf: file.source)
            let middle = data.count / 2
            for part in [data.prefix(middle), data.dropFirst(middle)] where !part.isEmpty {
                try receiver.write(FileChunk(transferID: 1, entry: UInt32(index), data: Data(part)))
            }
        }
        return try receiver.finish()
    }

    @Test func copiesFilesAndFoldersWithTheSameName() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try make("a/note.txt", "one"), second = try make("b/note.txt", "two")
        _ = try make("App/bin/tool", "run")
        _ = try make("App/empty", "")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appending(path: "App/bin/tool").path)
        try FileManager.default.createSymbolicLink(atPath: root.appending(path: "App/current").path, withDestinationPath: "bin/tool")

        let copied = try copy([first, second, root.appending(path: "App")])
        #expect(copied.map(\.lastPathComponent) == ["note.txt", "note.txt", "App"])
        #expect(try String(contentsOf: copied[0], encoding: .utf8) == "one")
        #expect(try String(contentsOf: copied[1], encoding: .utf8) == "two")
        #expect(FileManager.default.isExecutableFile(atPath: copied[2].appending(path: "bin/tool").path))
        #expect(try String(contentsOf: copied[2].appending(path: "current"), encoding: .utf8) == "run")
        #expect(FileManager.default.fileExists(atPath: copied[2].appending(path: "empty").path))
    }

    @Test(arguments: ["../x", "0/../../x", "/etc/x", "0//x", "0/./x", "x", "", "0/a\0b"])
    func refusesPathsThatLeaveTheFolder(path: String) {
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(throws: FileTransferError.unsafePath) {
            try FileReceiver(entries: [FileEntry(path: path, kind: .file(size: 1))], folder: root)
        }
    }

    @Test(arguments: [("bin/tool", true), ("../App/x", false), ("../../x", false), ("/etc/passwd", false), ("a/../../../x", false), ("", false)])
    func linksStayInside(target: String, isAllowed: Bool) {
        #expect(FileReceiver.staysInside(target: target, of: "0/App/link") == isAllowed)
    }

    /// Each target stays inside as text. Followed through the first link, the second leads out.
    @Test func chainedLinksStayInside() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let secret = try make("secret/code.txt", "secret")
        func receive(_ links: [(path: String, target: String)]) throws -> [URL] {
            let receiver = try FileReceiver(entries: [FileEntry(path: "0/App", kind: .folder), FileEntry(path: "0/App/a/b/c", kind: .folder)] + links.map { FileEntry(path: $0.path, kind: .link(target: $0.target)) },
                                            folder: root.appending(path: UUID().uuidString))
            return try receiver.finish()
        }
        let out = "a/b/c/up/../../../secret/code.txt"
        let app = try receive([("0/App/a/b/c/up", "../../.."), ("0/App/out", out), ("0/App/again", "out"), ("0/App/loop", "loop"),
                               ("0/App/current", "a/b"), ("0/App/c", "current/c")])[0]
        #expect(app.appending(path: "a/b/c/up").resolvingSymlinksInPath().path == app.resolvingSymlinksInPath().path)
        for name in ["out", "again"] {
            #expect((try? String(contentsOf: app.appending(path: name), encoding: .utf8)) == nil, "\(name) leads to \(secret.path)")
            #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: app.appending(path: name).path)) == nil)
        }
        #expect(FileManager.default.fileExists(atPath: app.appending(path: "c").path))
        // Senders send what a dragged or copied link stands for, never the link.
        #expect(throws: FileTransferError.unsafePath) { try receive([("1/photo.jpg", "x/y")]) }
    }

    @Test func refusesMoreOrLessThanAnnounced() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let receiver = try FileReceiver(entries: [FileEntry(path: "0/a", kind: .file(size: 3))], folder: root)
        #expect(throws: FileTransferError.unexpectedData) { try receiver.write(FileChunk(transferID: 1, entry: 0, data: Data(count: 4))) }
        #expect(throws: FileTransferError.unexpectedData) { try receiver.write(FileChunk(transferID: 1, entry: 9, data: Data(count: 1))) }
        try receiver.write(FileChunk(transferID: 1, entry: 0, data: Data(count: 2)))
        #expect(throws: FileTransferError.incomplete) { try receiver.finish() }
    }

    @Test func theInboxWritesInOrderAndReportsAProblemOnce() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let peer = PeerConnection(NWConnection(host: "127.0.0.1", port: 9, using: .tcp)), inbox = FileInbox()
        let folder = root.appending(path: "in")
        inbox.start(1, entries: [FileEntry(path: "0/a", kind: .file(size: 1000))], folder: folder.appending(path: "1"))
        for number in 0..<100 { inbox.receive(FileChunk(transferID: 1, entry: 0, data: Data(repeating: UInt8(number), count: 10)), from: peer) }
        let files = try await inbox.finish(1)
        #expect(try Data(contentsOf: files[0]) == Data((0..<1000).map { UInt8($0 / 10) }))

        let problems = OSAllocatedUnfairLock(initialState: 0)
        inbox.start(2, entries: [FileEntry(path: "0/a", kind: .file(size: 1))], folder: folder.appending(path: "2"), onProblem: { _ in problems.withLock { $0 += 1 } })
        for _ in 0..<3 { inbox.receive(FileChunk(transferID: 2, entry: 0, data: Data([1, 2])), from: peer) }
        await #expect(throws: (any Error).self) { try await inbox.finish(2) }
        #expect(problems.withLock { $0 } == 1)

        inbox.start(3, entries: [FileEntry(path: "0/a", kind: .file(size: 2))], folder: folder.appending(path: "3"))
        inbox.receive(FileChunk(transferID: 3, entry: 0, data: Data([1])), from: peer)
        inbox.discard(3)
        await #expect(throws: FileTransferError.incomplete) { try await inbox.finish(3) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["1"])
    }

    @Test func chunksSurviveTheWire() throws {
        let packet = Packet.file(FileChunk(transferID: 7, entry: 300, data: Data([1, 2, 3])))
        let data = try Wire.encode(packet)
        let header = try Wire.decodeHeader(data.prefix(Wire.headerSize))
        #expect(try Wire.decodeBody(Data(data.dropFirst(Wire.headerSize)), kind: #require(header.kind)) == packet)
    }
}
