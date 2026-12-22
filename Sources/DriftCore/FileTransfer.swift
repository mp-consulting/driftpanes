import Foundation

/// One file, folder or link of a transfer. `path` is relative and starts with the number of the dragged item it belongs to,
/// so two items with the same name don't collide.
public struct FileEntry: Codable, Sendable, Equatable {
    public enum Kind: Codable, Sendable, Equatable { case file(size: Int64), folder, link(target: String) }

    public var path: String
    public var kind: Kind
    public var permissions: UInt16

    public init(path: String, kind: Kind, permissions: UInt16 = 0o644) {
        self.path = path
        self.kind = kind
        self.permissions = permissions
    }

    /// What is dragged or copied itself. A link there would be sent as what it points to, so none ever arrives.
    var isTopLink: Bool { if case .link = kind { path.split(separator: "/").count == 2 } else { false } }
    var size: Int64 { if case .file(let size) = kind { size } else { 0 } }
}

/// What the client shows while a remote file is being dragged.
public struct DraggedFile: Codable, Sendable, Equatable {
    public var name: String
    public var isFolder: Bool

    public init(name: String, isFolder: Bool) {
        self.name = name
        self.isFolder = isFolder
    }
}

public struct FileChunk: Sendable, Equatable {
    public var transferID: UInt32
    public var entry: UInt32
    public var data: Data

    public init(transferID: UInt32, entry: UInt32, data: Data) {
        self.transferID = transferID
        self.entry = entry
        self.data = data
    }
}

public enum FileTransferError: LocalizedError, Equatable {
    case tooManyFiles, tooLarge, unsafePath, unexpectedData, incomplete, notEnoughSpace, disconnected, refused(String)

    public var errorDescription: String? {
        switch self {
        case .tooManyFiles: "The folder has too many files."
        case .tooLarge: "They are too large."
        case .unsafePath: "A file has a name that can't be used."
        case .unexpectedData, .incomplete: "The files arrived incomplete."
        case .notEnoughSpace: "There isn't enough free space."
        case .disconnected: "The connection closed."
        case .refused(let reason): reason
        }
    }
}

public enum FileSender {
    static let chunkSize = 32 * 1024
    private static let maximumEntries = 50_000

    /// Lists the items with everything inside them. Links are kept as links.
    static func entries(of items: [URL], maximum: Int = maximumEntries) throws -> [(entry: FileEntry, source: URL)] {
        var result: [(FileEntry, URL)] = []
        func add(_ url: URL, path: String) throws {
            guard result.count < maximum else { throw FileTransferError.tooManyFiles }
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let permissions = (attributes[.posixPermissions] as? NSNumber)?.uint16Value ?? 0o644
            switch attributes[.type] as? FileAttributeType {
            case .typeDirectory:
                result.append((FileEntry(path: path, kind: .folder, permissions: permissions), url))
                for name in try FileManager.default.contentsOfDirectory(atPath: url.path).sorted() {
                    try add(url.appending(path: name), path: "\(path)/\(name)")
                }
            case .typeSymbolicLink:
                let target = try FileManager.default.destinationOfSymbolicLink(atPath: url.path)
                result.append((FileEntry(path: path, kind: .link(target: target), permissions: permissions), url))
            case .typeRegular:
                let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
                result.append((FileEntry(path: path, kind: .file(size: size), permissions: permissions), url))
            default: break // Sockets and devices can't be copied.
            }
        }
        for (index, item) in items.enumerated() {
            // A dragged link stands for what it points to.
            let item = item.resolvingSymlinksInPath()
            try add(item, path: "\(index)/\(item.lastPathComponent)")
        }
        return result
    }

    /// Everything inside folders included. Fails for more files than go along without being asked for.
    @concurrent
    public static func size(ofCopied items: [URL]) async throws -> Int64 { try entries(of: items, maximum: CopiedFiles.maximumCount).reduce(0) { $0 + $1.entry.size } }

    /// Always ends with `transferFinished`, with a reason if something went wrong.
    @concurrent
    public static func send(_ items: [URL], transferID: UInt32, over peer: PeerConnection,
                            progress: @escaping @Sendable (Double) -> Void = { _ in }) async -> Bool {
        do {
            let files = try entries(of: items)
            peer.send(.transferStarted(id: transferID, entries: files.map(\.entry)))
            let total = max(1, files.reduce(0) { $0 + $1.entry.size })
            var sent: Int64 = 0, percent = -1
            for (index, file) in files.enumerated() where file.entry.size > 0 {
                let handle = try FileHandle(forReadingFrom: file.source)
                defer { try? handle.close() }
                var rest = file.entry.size
                while rest > 0 {
                    while peer.unsentBytes > Backlog.background {
                        try Task.checkCancellation()
                        try await Task.sleep(for: .milliseconds(2))
                    }
                    if peer.isClosed { return false }
                    // A file that shrank meanwhile would never complete.
                    guard let data = try handle.read(upToCount: min(chunkSize, Int(min(rest, Int64(chunkSize))))), !data.isEmpty else {
                        throw FileTransferError.incomplete
                    }
                    peer.send(.file(FileChunk(transferID: transferID, entry: UInt32(index), data: data)))
                    rest -= Int64(data.count)
                    sent += Int64(data.count)
                    let part = Double(sent) / Double(total)
                    if Int(part * 100) != percent {
                        percent = Int(part * 100)
                        progress(part)
                    }
                }
            }
            peer.send(.transferFinished(id: transferID, problem: nil))
            return true
        } catch {
            peer.send(.transferFinished(id: transferID, problem: error.localizedDescription))
            return false
        }
    }
}

/// Writes one transfer into a folder of its own. Nothing the other side sends can reach outside that folder.
public final class FileReceiver {
    private let folder: URL
    private let entries: [FileEntry]
    private var written: [Int64]
    private var open: (index: Int, handle: FileHandle)?
    private let totalSize: Int64
    private var totalWritten: Int64 = 0

    /// Creates `folder`, and in it all subfolders and empty files.
    public init(entries: [FileEntry], folder: URL, maximumSize: Int64 = .max, maximumCount: Int = .max) throws {
        self.folder = folder
        self.entries = entries
        written = Array(repeating: 0, count: entries.count)
        // Too much for a number is too much for the disk.
        totalSize = entries.reduce(0) { sum, entry in
            let (value, overflow) = sum.addingReportingOverflow(entry.size)
            return overflow ? .max : value
        }
        let files = FileManager.default
        guard entries.allSatisfy({ Self.isSafe($0.path) && $0.size >= 0 && !$0.isTopLink }) else { throw FileTransferError.unsafePath }
        guard entries.count <= maximumCount else { throw FileTransferError.tooManyFiles }
        guard totalSize <= maximumSize else { throw FileTransferError.tooLarge }
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let space = try folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        guard totalSize < space ?? .max else { throw FileTransferError.notEnoughSpace }
        for entry in entries {
            let url = folder.appending(path: entry.path)
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            switch entry.kind {
            case .folder: try files.createDirectory(at: url, withIntermediateDirectories: true)
            case .file: guard files.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            case .link: break // Last, so that nothing is ever written through one.
            }
        }
    }

    public var progress: Double { totalSize == 0 ? 1 : Double(totalWritten) / Double(totalSize) }

    public func write(_ chunk: FileChunk) throws {
        let index = Int(chunk.entry)
        guard entries.indices.contains(index), written[index] + Int64(chunk.data.count) <= entries[index].size else {
            throw FileTransferError.unexpectedData
        }
        if open?.index != index {
            try open?.handle.close()
            open = nil
            let handle = try FileHandle(forWritingTo: folder.appending(path: entries[index].path))
            try handle.seekToEnd()
            open = (index, handle)
        }
        try open?.handle.write(contentsOf: chunk.data)
        written[index] += Int64(chunk.data.count)
        totalWritten += Int64(chunk.data.count)
    }

    /// The dragged items, in order.
    public func finish() throws -> [URL] {
        try open?.handle.close()
        open = nil
        guard zip(entries, written).allSatisfy({ $0.size == $1 }) else { throw FileTransferError.incomplete }
        let files = FileManager.default
        for entry in entries {
            guard case .link(let target) = entry.kind, Self.staysInside(target: target, of: entry.path) else { continue }
            try files.createSymbolicLink(atPath: folder.appending(path: entry.path).path, withDestinationPath: target)
        }
        // Only now can be told where they really lead: one may go through another.
        let links = entries.filter { if case .link = $0.kind { true } else { false } }
        for entry in links.filter({ !leadsInside($0.path) }) { try? files.removeItem(at: folder.appending(path: entry.path)) }
        // Deepest first: a read-only folder must be complete before it is locked. Only ordinary permission bits.
        for entry in entries.reversed() {
            if case .link = entry.kind { continue }
            let permissions = NSNumber(value: (entry.permissions & 0o777) | 0o600 | (entry.kind == .folder ? 0o100 : 0))
            try files.setAttributes([.posixPermissions: permissions], ofItemAtPath: folder.appending(path: entry.path).path)
        }
        return entries.filter { $0.path.split(separator: "/").count == 2 }.map { folder.appending(path: $0.path) }
    }

    public func discard() {
        try? open?.handle.close()
        open = nil
        try? FileManager.default.removeItem(at: folder)
    }

    static func isSafe(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count >= 2 && !path.contains("\0") && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 }
    }

    /// Follows a link the way the system does, which goes up from where the last link led, not from how the path reads.
    /// It may leave the item nowhere on the way.
    private func leadsInside(_ link: String) -> Bool {
        var place = link.split(separator: "/").map(String.init), rest: [String] = [], links = 0
        while true {
            // Not a link: fine so far, also if nothing is there.
            if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: folder.appending(path: place.joined(separator: "/")).path) {
                links += 1
                guard links <= 32, !target.hasPrefix("/") else { return false }
                rest = target.split(separator: "/").map(String.init) + rest
                place.removeLast()
            }
            while rest.first == "." { rest.removeFirst() }
            guard !rest.isEmpty else { return place.count >= 2 }
            let next = rest.removeFirst()
            if next == ".." { place.removeLast() } else { place.append(next) }
            // Two levels are the item's number and the item itself.
            if place.count < 2 { return false }
        }
    }

    /// The first check, before a link is even created: it may only point to something inside the same item.
    static func staysInside(target: String, of path: String) -> Bool {
        guard !target.hasPrefix("/"), !target.isEmpty else { return false }
        var depth = path.split(separator: "/").count - 1
        for part in target.split(separator: "/") {
            depth += part == ".." ? -1 : part == "." ? 0 : 1
            // Two levels are the item's number and the item itself.
            if depth < 2 { return false }
        }
        return true
    }
}
