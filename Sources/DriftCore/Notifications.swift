import Foundation

/// What popped up on the agent's Mac. It's content: never log or save it.
public struct RemoteNotification: Codable, Sendable, Equatable {
    /// The app's name as the banner has it. Empty if it couldn't be told.
    public var app: String
    public var bundleID: String?
    public var title: String
    public var subtitle: String
    public var body: String

    public init(app: String, bundleID: String? = nil, title: String, subtitle: String = "", body: String = "") {
        self.app = Self.plain(app, limit: 100)
        self.bundleID = bundleID.map { Self.plain($0, limit: 200) }
        self.title = Self.plain(title, limit: 200)
        self.subtitle = Self.plain(subtitle, limit: 200)
        self.body = Self.plain(body, limit: 1000, keepsLines: true)
    }

    /// Decoding skips `init`, and the other side can send anything.
    public var limited: Self { Self(app: app, bundleID: bundleID, title: title, subtitle: subtitle, body: body) }

    /// Two Macs that show each other's would never stop.
    public var isOwn: Bool { ["Driftpanes", "Driftpanes Agent"].contains(app) || bundleID?.hasPrefix("com.mpconsulting.Driftpane") == true }

    /// Which app and Mac it's from comes first, because a long line is cut off at the end.
    public func origin(mac: String) -> String {
        let source = app.isEmpty ? mac : "\(app) on \(mac)"
        return subtitle.isEmpty ? source : "\(source) · \(subtitle)"
    }

    /// Without control characters, nor those that turn the direction of the text around. Counts scalars: one character can have any number of them.
    private static func plain(_ text: String, limit: Int, keepsLines: Bool = false) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars.prefix(limit) {
            switch scalar.value {
            case 0x0A where keepsLines: result.append(scalar)
            case 0x09, 0x0A, 0x0D, 0x2028, 0x2029: result.append(" ")
            case 0x202A...0x202E, 0x2066...0x2069: break
            default: if scalar.properties.generalCategory != .control { result.append(scalar) }
            }
        }
        return String(result).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// A banner as Accessibility describes it. On macOS 27 the description is "App, Title, Subtitle, Body", and the texts are called `title`, `subtitle` and `body`.
public struct BannerElement: Sendable, Equatable {
    public struct Text: Sendable, Equatable {
        public var name: String?
        public var value: String

        public init(_ name: String?, _ value: String) {
            self.name = name
            self.value = value
        }
    }

    public var id: String?
    public var description: String
    public var texts: [Text]

    public init(id: String? = nil, description: String, texts: [Text]) {
        self.id = id
        self.description = description
        self.texts = texts
    }

    /// `nil` if it says nothing. Any part may be missing.
    public var notification: RemoteNotification? {
        func named(_ name: String) -> String { texts.first { $0.name == name }?.value ?? "" }
        var parts = (title: named("title"), subtitle: named("subtitle"), body: named("body"))
        if parts == ("", "", "") {
            // Without names, only the order tells.
            let values = texts.map(\.value).filter { !$0.isEmpty }
            switch values.count {
            case 0:
                let pieces = description.components(separatedBy: ", ")
                guard pieces.count > 1 else { return nil }
                return RemoteNotification(app: pieces[0], title: pieces[1], body: pieces.dropFirst(2).joined(separator: ", "))
            case 1: parts.title = values[0]
            case 2: (parts.title, parts.body) = (values[0], values[1])
            default: parts = (values[0], values[1], values[2])
            }
        }
        return RemoteNotification(app: app(before: [parts.title, parts.subtitle, parts.body].filter { !$0.isEmpty }),
                                  title: parts.title, subtitle: parts.subtitle, body: parts.body)
    }

    /// Names and texts can have commas of their own, so what is known is taken off the end.
    private func app(before parts: [String]) -> String {
        let end = ", " + parts.joined(separator: ", ")
        if description.hasSuffix(end) { return String(description.dropLast(end.count)) }
        if let first = parts.first, let range = description.range(of: ", " + first) { return String(description[..<range.lowerBound]) }
        return description.components(separatedBy: ", ")[0]
    }
}

/// Tells which banners are new. The same one is seen many times, and may move, change or come back in Notification Center.
public struct BannerTracker {
    /// More at once means that someone opened Notification Center, where the old ones are.
    private static let mostAtOnce = 3
    private var shown: [RemoteNotification] = []
    private var seen: [String] = []

    public init() {}

    /// `banners` are all there are now.
    public mutating func new(in banners: [BannerElement]) -> [RemoteNotification] {
        var before = shown, new: [RemoteNotification] = []
        shown = []
        let isSeen = { [seen] (banner: BannerElement) in banner.id.map(seen.contains) ?? false }
        // Those with a known ID first, or another one with the same text would be taken for them.
        for banner in banners.filter(isSeen) + banners.filter({ !isSeen($0) }) {
            guard let notification = banner.notification else { continue }
            shown.append(notification)
            // In case the IDs don't last.
            let index = before.firstIndex(of: notification)
            if let index { before.remove(at: index) }
            guard !isSeen(banner) else { continue }
            if let id = banner.id { seen.append(id) }
            if index == nil { new.append(notification) }
        }
        seen = seen.suffix(200)
        return new.count > Self.mostAtOnce ? [] : new
    }
}
