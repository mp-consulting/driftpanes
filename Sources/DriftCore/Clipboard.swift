import AppKit

/// Pasteboard items as raw data by type.
public struct ClipboardContent: Codable, Sendable, Equatable {
    public var items: [[String: Data]]

    public init(items: [[String: Data]]) { self.items = items }
    public init(text: String) { items = [[NSPasteboard.PasteboardType.string.rawValue: Data(text.utf8)]] }

    var byteCount: Int { items.reduce(0) { $0 + $1.values.reduce(0) { $0 + $1.count } } }
}

/// Reads what the user copied since the last check, and never reports what it wrote itself.
@MainActor
public final class Clipboard {
    /// Leaves room for base64 within `Wire.maximumBodySize`.
    private static let maximumSize = 20 * 1024 * 1024
    private static let sharedTypes: [NSPasteboard.PasteboardType] = [.string, .rtf, .html, .URL, .png, .tiff, .pdf]
    /// Password managers mark items that must not be copied around.
    private static let blockedTypes = [NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
                                       NSPasteboard.PasteboardType("org.nspasteboard.TransientType")]

    public enum Change: Equatable {
        case content(ClipboardContent)
        /// References to them mean nothing on another Mac: they have to be sent.
        case files([URL])
        /// Something that stays on this Mac.
        case notShared
    }

    private let pasteboard: NSPasteboard
    private var lastChange: Int

    public init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        lastChange = pasteboard.changeCount
    }

    public func change() -> Change? {
        guard pasteboard.changeCount != lastChange else { return nil }
        lastChange = pasteboard.changeCount
        guard pasteboard.availableType(from: Self.blockedTypes) == nil else { return .notShared }
        if pasteboard.availableType(from: [.fileURL]) != nil {
            let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [NSURL] ?? []
            // The Finder may give a file's number instead of its path.
            let paths = files.compactMap(\.filePathURL)
            return paths.isEmpty ? .notShared : .files(paths)
        }
        let items = (pasteboard.pasteboardItems ?? []).map { item in
            var data: [String: Data] = [:]
            for type in Self.sharedTypes where item.types.contains(type) {
                // The same picture as PNG is far smaller.
                if type == .tiff, data[NSPasteboard.PasteboardType.png.rawValue] != nil { continue }
                data[type.rawValue] = item.data(forType: type)
            }
            return data
        }.filter { !$0.isEmpty }
        let content = ClipboardContent(items: items)
        return items.isEmpty || content.byteCount > Self.maximumSize ? .notShared : .content(content)
    }

    /// Returns what `isUnchanged` needs.
    @discardableResult
    public func write(_ content: ClipboardContent) -> Int {
        let allowed = Set(Self.sharedTypes.map(\.rawValue))
        let items = content.items.map { data in
            let item = NSPasteboardItem()
            for (type, value) in data where allowed.contains(type) { item.setData(value, forType: .init(type)) }
            return item
        }
        return write(items)
    }

    @discardableResult
    public func write(_ files: [URL]) -> Int { write(files as [NSURL]) }

    private func write(_ objects: [any NSPasteboardWriting]) -> Int {
        pasteboard.clearContents()
        pasteboard.writeObjects(objects)
        lastChange = pasteboard.changeCount
        return lastChange
    }

    public func isUnchanged(since change: Int) -> Bool { pasteboard.changeCount == change }
}
