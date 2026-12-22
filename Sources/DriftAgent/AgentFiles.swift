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
    /// Where the left button is held.
    private var pressedWindow: CGWindowID?
    private var seenChange = NSPasteboard(name: .drag).changeCount

    /// Apps may keep using a dropped file where it is, so it stays for a while after the drop.
    private static let folder = URL.applicationSupportDirectory.appending(path: "Driftpane/Dropped", directoryHint: .isDirectory)
    private static let lifetime: TimeInterval = 7 * 24 * 3600

    init(peer: PeerConnection, control: RemoteControl) {
        self.peer = peer
        self.control = control
        Self.removeOldFiles()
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

    private static func removeOldFiles() {
        let files = FileManager.default
        let folders = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            // The newest change inside counts: someone may be working on a dropped document.
            var newest = Date.distantPast
            let contents = files.enumerator(at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .addedToDirectoryDateKey])
            for case let url as URL in contents ?? .init() {
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .addedToDirectoryDateKey])
                newest = max(newest, values?.contentModificationDate ?? .now, values?.addedToDirectoryDate ?? .distantPast)
            }
            if newest.timeIntervalSinceNow < -lifetime { try? files.removeItem(at: folder) }
        }
    }
}
