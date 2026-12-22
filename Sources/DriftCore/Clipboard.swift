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
    /// Password managers mark items that must not be copied around. File references mean nothing on another Mac.
    private static let blockedTypes = [NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
                                       NSPasteboard.PasteboardType("org.nspasteboard.TransientType"), .fileURL]

    private let pasteboard: NSPasteboard
    private var lastChange: Int

    public init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        lastChange = pasteboard.changeCount
    }

    public func newContent() -> ClipboardContent? {
        guard pasteboard.changeCount != lastChange else { return nil }
        lastChange = pasteboard.changeCount
        guard pasteboard.availableType(from: Self.blockedTypes) == nil else { return nil }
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
        return items.isEmpty || content.byteCount > Self.maximumSize ? nil : content
    }

    public func write(_ content: ClipboardContent) {
        let allowed = Set(Self.sharedTypes.map(\.rawValue))
        let items = content.items.map { data in
            let item = NSPasteboardItem()
            for (type, value) in data where allowed.contains(type) { item.setData(value, forType: .init(type)) }
            return item
        }
        pasteboard.clearContents()
        pasteboard.writeObjects(items)
        lastChange = pasteboard.changeCount
    }
}
