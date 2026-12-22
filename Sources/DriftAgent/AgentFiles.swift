import AppKit
import DriftCore

/// The agent's side of dragging files between the two Macs, for one session.
final class AgentFiles {
    private struct Drag {
        var id: UInt32
        var files: [URL]
    }

    private let peer: PeerConnection
    private let control: any InputControl
    private let system: AgentSystem
    private let note: (ActivityEvent.Kind, String) -> Void
    private let inbox = FileInbox()
    /// Recent drags. The client can fetch these files and no others.
    private var drags: [Drag] = []
    private var lastDragID: UInt32 = 0
    /// Files copied on this Mac lately, unless something else was copied after them. The client can fetch these too.
    private var copies: [Drag] = []
    /// Counts what was copied, here and there, to notice when files arrive too late for the clipboard.
    private var copyCount = 0
    /// Where the left button is held.
    private var pressedWindow: CGWindowID?
    private var seenChange = NSPasteboard(name: .drag).changeCount

    init(peer: PeerConnection, control: any InputControl, system: AgentSystem, note: @escaping (ActivityEvent.Kind, String) -> Void) {
        self.note = note
        self.peer = peer
        self.control = control
        self.system = system
        let folder = system.droppedFolder
        Task.detached(priority: .utility) { CopiedFiles.removeOld(in: folder) }
    }

    func end() {
        pressedWindow = nil
        inbox.discardAll()
    }

    // MARK: Files from the client

    func started(_ id: UInt32, entries: [FileEntry]) {
        inbox.start(id, entries: entries, folder: system.droppedFolder.appending(path: UUID().uuidString))
    }

    func receive(_ chunk: FileChunk) { inbox.receive(chunk, from: peer) }

    /// Only a transfer that failed is answered at once. Otherwise the client says next what to do with the files.
    func finished(_ id: UInt32, problem: String?) {
        guard let problem else { return }
        inbox.discard(id)
        peer.send(.filesDropped(transferID: id, problem: problem))
    }

    /// Hands over the files once all are written, and tells the client how it went.
    func arrive(_ id: UInt32, then take: @escaping ([URL]) async -> Bool) {
        Task { await arrive(id, problem: "The window didn't accept the files.", take) }
    }

    private func arrive(_ id: UInt32, problem: String, _ take: ([URL]) async -> Bool) async {
        do {
            let files = try await inbox.finish(id)
            let isTaken = await take(files)
            if isTaken { note(.files, "Received \(ActivityEvent.items(files.count))") } else { CopiedFiles.remove(files) }
            peer.send(.filesDropped(transferID: id, problem: isTaken ? nil : problem))
        } catch {
            peer.send(.filesDropped(transferID: id, problem: error.localizedDescription))
        }
    }

    func dropDragged(_ dragID: UInt32, on window: WindowTarget?, at position: CGPoint) async {
        guard let drag = drags.first(where: { $0.id == dragID }) else { return }
        let isAccepted = await drop(drag.files, on: window, at: position)
        peer.send(.filesDropped(transferID: 0, problem: isAccepted ? nil : "The window didn't accept the files."))
    }

    func drop(_ files: [URL], on window: WindowTarget?, at position: CGPoint) async -> Bool {
        guard let window, let point = await control.reach(window, at: position) else { return false }
        let isAccepted = await system.drop(files, point) { control.mouse($0, at: $1) }
        // Its own drag isn't one the user started.
        seenChange = NSPasteboard(name: .drag).changeCount
        return isAccepted
    }

    // MARK: Copy and paste

    /// Puts them on the clipboard, in line with everything else the client does.
    func copy(_ id: UInt32, to clipboard: Clipboard, in lane: InputLane) {
        // The files themselves are what was copied last.
        somethingElseCopied()
        let count = copyCount
        Task {
            await arrive(id, problem: "Something else was copied meanwhile.") { files in
                await lane.ask { [self] in
                    guard copyCount == count else { return false }
                    clipboard.write(files)
                    return true
                }
            }
        }
    }

    /// On this Mac or by the client.
    func somethingElseCopied() {
        copyCount += 1
        copies = []
    }

    /// Files were copied on this Mac.
    func offer(_ files: [URL]) {
        copyCount += 1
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
        Task { [peer, note] in
            if await FileSender.send(copied.files, transferID: transferID, over: peer) { note(.files, "Sent \(ActivityEvent.items(copied.files.count))") }
        }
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
