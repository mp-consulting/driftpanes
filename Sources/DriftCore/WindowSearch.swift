import Foundation

/// Finds windows and apps by what was typed, the best match first.
public enum WindowSearch {
    public struct Entry: Sendable {
        public var title: String
        public var app: String
        public var mac: String
        /// The Mac's name alone isn't enough. It would bring up every app there.
        public var needsName: Bool

        public init(title: String, app: String, mac: String, needsName: Bool = false) {
            (self.title, self.app, self.mac, self.needsName) = (title, app, mac, needsName)
        }
    }

    /// Indices of the entries that have every word, whatever the case and accents. Equally good ones keep their order.
    public static func matches(_ entries: [Entry], _ query: String) -> [Int] {
        let words = plain(query).split(whereSeparator: \.isWhitespace).map(String.init)
        return entries.enumerated()
            .compactMap { index, entry in rank(entry, words).map { (index: index, rank: $0) } }
            .sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }
            .map(\.index)
    }

    /// 0 for the start of a name, 1 for the start of a word, 2 for inside one, added up over all words.
    private static func rank(_ entry: Entry, _ words: [String]) -> Int? {
        let names = [plain(entry.title), plain(entry.app)], mac = plain(entry.mac)
        let phrase = words.joined(separator: " ")
        if names.contains(where: { $0.hasPrefix(phrase) }) { return 0 }
        var total = 0, isNamed = false
        for word in words {
            let name = names.compactMap { place(of: word, in: $0) }.min()
            // Not as good as the start of the title or app.
            guard let best = [name, place(of: word, in: mac).map { max($0, 1) }].compactMap(\.self).min() else { return nil }
            isNamed = isNamed || name != nil
            total += best
        }
        return isNamed || !entry.needsName ? total : nil
    }

    private static func place(of word: String, in text: String) -> Int? {
        text.ranges(of: word).map { range in
            if range.lowerBound == text.startIndex { return 0 }
            let before = text[text.index(before: range.lowerBound)]
            return before.isLetter || before.isNumber ? 2 : 1
        }.min()
    }

    /// Also without invisible marks: some apps' names begin with one.
    private static func plain(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return String(String.UnicodeScalarView(folded.unicodeScalars.filter { $0.properties.generalCategory != .format }))
    }
}

/// What was used last comes first.
public struct Recency<ID: Hashable> {
    private var ids: [ID] = []
    private let limit: Int

    public init(limit: Int = 200) { self.limit = limit }

    public mutating func used(_ id: ID) {
        ids.removeAll { $0 == id }
        ids.insert(id, at: 0)
        ids = Array(ids.prefix(limit))
    }

    /// Those never used follow in the order they came.
    public func sorted<Item>(_ items: [Item], by id: (Item) -> ID) -> [Item] {
        let ranks = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        return items.enumerated().map { (rank: ranks[id($1)] ?? .max, offset: $0, item: $1) }
            .sorted { ($0.rank, $0.offset) < ($1.rank, $1.offset) }
            .map(\.item)
    }
}

extension Recency: Sendable where ID: Sendable {}
