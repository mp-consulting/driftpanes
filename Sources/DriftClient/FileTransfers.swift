import AppKit
import DriftCore
import UniformTypeIdentifiers

/// Copies files dropped on a remote window to the agent, and files dragged out of one to this Mac.
final class FileTransfers {
    private struct Download {
        let folder: URL
        /// Nobody asked for it, so it has to stay within limits.
        var isUnasked = false
        var progress: ((Double) -> Void)?
        var isStarted = false
        let done: CheckedContinuation<[URL], any Error>
    }

    private var peer: PeerConnection?
    private var lastID: UInt32 = 0
    private var downloads: [UInt32: Download] = [:]
    private let inbox = FileInbox()
    private var uploads: [UInt32: (Double?) -> Void] = [:]
    /// Uploads for the clipboard. They get the answer.
    private var copies: [UInt32: (_ problem: String?) -> Void] = [:]
    /// Where files copied on the other Mac wait to be pasted.
    var copiesFolder = FileTransfers.defaultCopiesFolder
    nonisolated static let defaultCopiesFolder = URL.cachesDirectory.appending(path: "Driftpane/Copied", directoryHint: .isDirectory)
    var onProblem: (String) -> Void = { _ in }
    /// Something arrived there (`isSent`) or here.
    var onDone: (_ count: Int, _ isSent: Bool) -> Void = { _, _ in }
    private var counts: [UInt32: Int] = [:]

    /// `nil` when disconnected.
    func use(_ peer: PeerConnection?) {
        self.peer = peer
        for id in downloads.keys { fail(id, FileTransferError.disconnected) }
        uploads.values.forEach { $0(nil) }
        uploads = [:]
        copies = [:]
        counts = [:]
    }

    // MARK: To the agent

    /// `progress` gets 0...1, and `nil` at the end.
    func upload(_ files: [URL], to windowID: UInt32, at position: CGPoint, progress: @escaping (Double?) -> Void) {
        guard let peer else { return progress(nil) }
        let id = newID()
        uploads[id] = progress
        counts[id] = files.count
        progress(0)
        Task {
            let isSent = await FileSender.send(files, transferID: id, over: peer) { part in
                Task { @MainActor in self.uploads[id]?(part) }
            }
            // On failure the agent already knows, and answers with the reason.
            if isSent { peer.send(.dropFiles(transferID: id, windowID: windowID, position: position)) }
        }
    }

    /// Puts files on the clipboard there. `isWanted` is asked before that: something else may have been copied meanwhile.
    func copy(_ files: [URL], isWanted: @escaping (UInt32) -> Bool, progress: @escaping (UInt32, Double) -> Void,
              done: @escaping (UInt32, _ problem: String?) -> Void) -> (id: UInt32, task: Task<Void, Never>)? {
        guard let peer else { return nil }
        let id = newID()
        uploads[id] = { if let part = $0 { progress(id, part) } }
        copies[id] = { done(id, $0) }
        counts[id] = files.count
        let task = Task {
            let isSent = await FileSender.send(files, transferID: id, over: peer) { part in
                Task { @MainActor in self.uploads[id]?(part) }
            }
            guard isSent else { return }
            if isWanted(id) { peer.send(.copyFiles(transferID: id)) } else { peer.send(.transferFinished(id: id, problem: "Not needed any more.")) }
        }
        return (id, task)
    }

    // MARK: From the agent

    /// Fetches what was copied there.
    func fetchCopy(_ copyID: UInt32, progress: @escaping (Double) -> Void) async throws -> [URL] {
        guard let peer else { throw FileTransferError.disconnected }
        let id = newID()
        return try await withCheckedThrowingContinuation { done in
            downloads[id] = Download(folder: copiesFolder.appending(path: UUID().uuidString), isUnasked: true, progress: progress, done: done)
            peer.send(.requestCopiedFiles(id: copyID, transferID: id))
        }
    }

    /// Fetches one item of a drag that started in a remote window.
    func download(dragID: UInt32, index: Int, to destination: URL) async throws {
        guard let peer else { throw FileTransferError.disconnected }
        let id = newID()
        // On the destination's volume, so the finished item can simply be moved.
        let folder = (try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true))
            ?? URL.temporaryDirectory.appending(path: "Driftpanes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let items = try await withCheckedThrowingContinuation { done in
            downloads[id] = Download(folder: folder.appending(path: "files"), done: done)
            peer.send(.requestFile(dragID: dragID, index: index, transferID: id))
        }
        guard let item = items.first else { throw FileTransferError.incomplete }
        try FileManager.default.moveItem(at: item, to: destination)
    }

    func receive(_ chunk: FileChunk) {
        if let peer { inbox.receive(chunk, from: peer) }
    }

    func started(_ id: UInt32, entries: [FileEntry]) {
        guard let download = downloads[id], !download.isStarted else { return }
        downloads[id]?.isStarted = true
        inbox.start(id, entries: entries, folder: download.folder, maximumSize: download.isUnasked ? CopiedFiles.maximumSize : .max,
                    maximumCount: download.isUnasked ? CopiedFiles.maximumCount : .max) { [weak self] part in
            Task { @MainActor in self?.downloads[id]?.progress?(part) }
        } onProblem: { [weak self] problem in
            Task { @MainActor in self?.fail(id, problem) }
        }
    }

    func finished(_ id: UInt32, problem: String?) {
        if let problem { return fail(id, FileTransferError.refused(problem)) }
        guard downloads[id] != nil else { return }
        Task {
            do {
                let items = try await inbox.finish(id)
                // Disconnected meanwhile: whoever waited has been told.
                guard let download = downloads.removeValue(forKey: id) else { return CopiedFiles.remove(items) }
                onDone(items.count, false)
                download.done.resume(returning: items)
            } catch { fail(id, error) }
        }
    }

    func dropped(_ id: UInt32, problem: String?) {
        uploads.removeValue(forKey: id)?(nil)
        if let count = counts.removeValue(forKey: id), problem == nil { onDone(count, true) }
        if let answer = copies.removeValue(forKey: id) { return answer(problem) }
        if let problem { onProblem(problem) }
    }

    private func fail(_ id: UInt32, _ error: any Error) {
        guard let download = downloads.removeValue(forKey: id) else { return }
        inbox.discard(id)
        download.done.resume(throwing: error)
    }

    private func newID() -> UInt32 {
        lastID &+= 1
        return lastID
    }
}

extension DraggedFile {
    /// The name comes from the other Mac and mustn't lead anywhere else.
    var safeName: String {
        let name = name.replacingOccurrences(of: "/", with: ":")
        return ["", ".", ".."].contains(name) ? "File" : name
    }
}

/// A file on the remote Mac, offered to whatever it's dropped on here. It is copied only then.
final class RemoteFilePromise: NSObject, NSFilePromiseProviderDelegate {
    private let dragID: UInt32
    private let index: Int
    private let file: DraggedFile
    private let transfers: FileTransfers

    init(dragID: UInt32, index: Int, file: DraggedFile, transfers: FileTransfers) {
        self.dragID = dragID
        self.index = index
        self.file = file
        self.transfers = transfers
    }

    private var type: UTType {
        if file.isFolder { return .folder }
        return UTType(filenameExtension: (file.name as NSString).pathExtension) ?? .data
    }

    var icon: NSImage { NSWorkspace.shared.icon(for: type) }

    func provider() -> NSFilePromiseProvider {
        let provider = NSFilePromiseProvider(fileType: type.identifier, delegate: self)
        // The provider doesn't keep its delegate alive.
        provider.userInfo = self
        return provider
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        file.safeName
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL) async throws {
        do { try await transfers.download(dragID: dragID, index: index, to: url) } catch {
            transfers.onProblem("\(file.name) couldn't be copied. \(error.localizedDescription)")
            throw error
        }
    }
}
