import Dispatch
import Foundation

/// Writes arriving files on a queue of its own, in the order they came, so neither the disk nor a large folder holds up input or
/// the screen. Each piece is confirmed once it's written: until then the sender sees it as under way, and doesn't send much more.
public actor FileInbox {
    private struct Transfer {
        var receiver: FileReceiver?
        var problem: (any Error)?
        var percent = -1
        let onProgress: @Sendable (Double) -> Void
        let onProblem: @Sendable (any Error) -> Void
    }

    private let queue = DispatchSerialQueue(label: "driftpane.files", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private var transfers: [UInt32: Transfer] = [:]

    public init() {}

    /// Everything goes through here, or the end of a transfer could overtake its last piece.
    private nonisolated func perform(_ work: @escaping @Sendable (isolated FileInbox) -> Void) {
        queue.async { self.assumeIsolated { work($0) } }
    }

    /// `onProblem` is called at most once, and `finish` throws the same problem.
    public nonisolated func start(_ id: UInt32, entries: [FileEntry], folder: URL, maximumSize: Int64 = .max, maximumCount: Int = .max,
                                  onProgress: @escaping @Sendable (Double) -> Void = { _ in }, onProblem: @escaping @Sendable (any Error) -> Void = { _ in }) {
        perform { inbox in
            guard inbox.transfers[id] == nil else { return }
            inbox.transfers[id] = Transfer(onProgress: onProgress, onProblem: onProblem)
            do {
                inbox.transfers[id]?.receiver = try FileReceiver(entries: entries, folder: folder, maximumSize: maximumSize, maximumCount: maximumCount)
            } catch { inbox.fail(id, error) }
        }
    }

    public nonisolated func receive(_ chunk: FileChunk, from peer: PeerConnection) {
        perform { inbox in
            // Also when nobody wants it any more, or the connection would seem busy forever.
            defer { peer.handled(chunk) }
            guard let transfer = inbox.transfers[chunk.transferID], let receiver = transfer.receiver else { return }
            do {
                try receiver.write(chunk)
                let percent = Int(receiver.progress * 100)
                guard percent != transfer.percent else { return }
                inbox.transfers[chunk.transferID]?.percent = percent
                transfer.onProgress(receiver.progress)
            } catch { inbox.fail(chunk.transferID, error) }
        }
    }

    /// The items, once everything that arrived before is written.
    public nonisolated func finish(_ id: UInt32) async throws -> [URL] {
        try await withCheckedThrowingContinuation { done in
            perform { inbox in
                let transfer = inbox.transfers.removeValue(forKey: id)
                done.resume(with: Result {
                    if let problem = transfer?.problem { throw problem }
                    guard let receiver = transfer?.receiver else { throw FileTransferError.incomplete }
                    do { return try receiver.finish() } catch {
                        receiver.discard()
                        throw error
                    }
                })
            }
        }
    }

    /// Ends a transfer without its files. What was written is deleted.
    public nonisolated func discard(_ id: UInt32) {
        perform { $0.transfers.removeValue(forKey: id)?.receiver?.discard() }
    }

    public nonisolated func discardAll() {
        perform { inbox in
            inbox.transfers.values.forEach { $0.receiver?.discard() }
            inbox.transfers = [:]
        }
    }

    private func fail(_ id: UInt32, _ problem: any Error) {
        guard let transfer = transfers[id], transfer.problem == nil else { return }
        transfer.receiver?.discard()
        transfers[id]?.receiver = nil
        transfers[id]?.problem = problem
        transfer.onProblem(problem)
    }
}
