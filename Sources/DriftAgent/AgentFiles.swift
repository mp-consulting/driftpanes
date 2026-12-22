import AppKit
import DriftCore

/// The agent's side of dragging files between the two Macs, for one session.
final class AgentFiles {
    private struct Drag {
        var id: UInt32
        var files: [URL]
    }

    private let peer: PeerConnection
    private let control: RemoteControl
    private var receivers: [UInt32: FileReceiver] = [:]
    private var problems: [UInt32: String] = [:]
    /// Recent drags. The client can fetch these files and no others.
    private var drags: [Drag] = []
    private var lastDragID: UInt32 = 0
    /// Files copied on this Mac lately, unless something else was copied after them. The client can fetch these too.
    private var copies: [Drag] = []
    /// Where the left button is held.
    private var pressedWindow: CGWindowID?
    private var seenChange = NSPasteboard(name: .drag).changeCount

    /// Apps may keep using a dropped file where it is, so it stays for a while after the drop.
    private static let folder = URL.applicationSupportDirectory.appending(path: "Driftpane/Dropped", directoryHint: .isDirectory)

    init(peer: PeerConnection, control: RemoteControl) {
        self.peer = peer
        self.control = control
        CopiedFiles.removeOld(in: Self.folder)
    }

    func end() {
        pressedWindow = nil
        receivers.values.forEach { $0.discard() }
        receivers = [:]
    }

    // MARK: Files dropped on a remote window

    func started(_ id: UInt32, entries: [FileEntry]) {
        guard receivers[id] == nil else { return }
        do {
            receivers[id] = try FileReceiver(entries: entries, folder: Self.folder.appending(path: UUID().uuidString))
        } catch { fail(id, error.localizedDescription) }
    }

    func receive(_ chunk: FileChunk) {
        do { try receivers[chunk.transferID]?.write(chunk) } catch { fail(chunk.transferID, error.localizedDescription) }
    }

    func finished(_ id: UInt32, problem: String?) {
        guard let problem else { return }
        fail(id, problem)
        answer(id)
    }

    /// The answer waits for the client's request to drop, so that each drop gets exactly one.
    private func fail(_ id: UInt32, _ problem: String) {
        receivers.removeValue(forKey: id)?.discard()
        problems[id] = problem
    }

    func drop(_ id: UInt32, on window: WindowTarget?, at position: CGPoint) async {
        guard let receiver = receivers.removeValue(forKey: id) else { return answer(id) }
        do {
            let files = try receiver.finish()
            if await !drop(files, on: window, at: position) {
                problems[id] = "The window didn't accept the files."
                receiver.discard()
            }
        } catch {
            problems[id] = error.localizedDescription
            receiver.discard()
        }
        answer(id)
    }

    func dropDragged(_ dragID: UInt32, on window: WindowTarget?, at position: CGPoint) async {
        guard let drag = drags.first(where: { $0.id == dragID }) else { return }
        let isAccepted = await drop(drag.files, on: window, at: position)
        peer.send(.filesDropped(transferID: 0, problem: isAccepted ? nil : "The window didn't accept the files."))
    }

    private func drop(_ files: [URL], on window: WindowTarget?, at position: CGPoint) async -> Bool {
        guard let window, let point = await control.reach(window, at: position) else { return false }
        let isAccepted = await FileDrop.drop(files, at: point) { control.mouse($0, at: $1) }
        // Its own drag isn't one the user started.
        seenChange = NSPasteboard(name: .drag).changeCount
        return isAccepted
    }

    private func answer(_ id: UInt32) { peer.send(.filesDropped(transferID: id, problem: problems.removeValue(forKey: id))) }

    // MARK: Copy and paste

    /// Puts the client's files on the clipboard with `write`.
    func copy(_ id: UInt32, write: ([URL]) -> Void) {
        if let receiver = receivers.removeValue(forKey: id) {
            do { write(try receiver.finish()) } catch {
                problems[id] = error.localizedDescription
                receiver.discard()
            }
        }
        answer(id)
    }

    /// Something was copied on this Mac. `nil` if it wasn't files.
    func offer(_ files: [URL]?) {
        guard let files else { return copies = [] }
        lastDragID += 1
        let id = lastDragID
        // The client may still be asking for the one before.
        copies = copies.suffix(3) + [Drag(id: id, files: files)]
        Task {
            let size = try? await FileSender.size(ofCopied: files)
            guard copies.last?.id == id else { return }
            peer.send(.filesCopied(id: id, names: files.map(\.lastPathComponent), size: size))
        }
    }

    func sendCopied(_ id: UInt32, transferID: UInt32) {
        guard let copied = copies.first(where: { $0.id == id }) else {
            return peer.send(.transferFinished(id: transferID, problem: "Something else was copied meanwhile."))
        }
        Task { [peer] in _ = await FileSender.send(copied.files, transferID: transferID, over: peer) }
    }

    // MARK: Files dragged out of a remote window

    func mousePressed(in windowID: CGWindowID) {
        pressedWindow = windowID
        seenChange = NSPasteboard(name: .drag).changeCount
    }

    func mouseReleased() { pressedWindow = nil }

    /// Called regularly while the button is down, moving or not: apps can start a drag after the last movement.
    /// Only looks closer when one has just begun.
    func lookForDrag() {
        guard let windowID = pressedWindow else { return }
        let pasteboard = NSPasteboard(name: .drag)
        guard pasteboard.changeCount != seenChange else { return }
        // The pasteboard is filled in steps, so keep looking until files show up.
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !files.isEmpty else { return }
        seenChange = pasteboard.changeCount
        lastDragID += 1
        drags = drags.suffix(3) + [Drag(id: lastDragID, files: files)]
        peer.send(.fileDragStarted(id: lastDragID, windowID: windowID, files: files.map {
            DraggedFile(name: $0.lastPathComponent, isFolder: $0.hasDirectoryPath)
        }))
    }

    func take(_ dragID: UInt32) {
        guard drags.last?.id == dragID else { return }
        pressedWindow = nil
        control.cancelDrag(at: control.pressPoint)
    }

    func send(dragID: UInt32, index: Int, transferID: UInt32) {
        guard let drag = drags.first(where: { $0.id == dragID }), drag.files.indices.contains(index) else {
            return peer.send(.transferFinished(id: transferID, problem: "That file is no longer available."))
        }
        Task { [peer] in _ = await FileSender.send([drag.files[index]], transferID: transferID, over: peer) }
    }
}
