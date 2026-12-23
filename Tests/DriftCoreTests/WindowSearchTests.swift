import DriftCore
import Testing

struct WindowSearchTests {
    private func found(_ query: String, _ names: [(title: String, app: String)], mac: String = "Studio") -> [String] {
        WindowSearch.matches(names.map { WindowSearch.Entry(title: $0.title, app: $0.app, mac: mac) }, query).map { names[$0].title }
    }

    @Test func startOfANameBeatsStartOfAWordBeatsInside() {
        let names = [("unnoted", "A"), ("My notes", "B"), ("Notes", "C"), ("Trip", "Notes"), ("Other", "D")]
        #expect(found("not", names) == ["Notes", "Trip", "My notes", "unnoted"])
        #expect(found("", names) == names.map(\.0) && found("  ", names).count == 5)
        // As typed, the whole title begins with it.
        #expect(found("trip to", [("To a trip", "A"), ("Trip to Lisbon", "B")]) == ["Trip to Lisbon", "To a trip"])
    }

    @Test func ignoresCaseAccentsAndInvisibleMarks() {
        #expect(found("resume", [("Mon Résumé", "Pages")]) == ["Mon Résumé"])
        #expect(found("ÉTÉ", [("ete", "Photos")]) == ["ete"])
        #expect(found("whats", [("A whatsapp", "A"), ("Chat", "\u{200E}WhatsApp")]) == ["Chat", "A whatsapp"])
    }

    @Test func everyWordMustMatchSomewhere() {
        let names = [("Start Page", "Safari"), ("Start Page", "Firefox"), ("build (zsh)", "Terminal")]
        #expect(found("safari start", names).count == 1)
        #expect(found("studio zsh", names) == ["build (zsh)"])
        #expect(found("studio", names).count == 3)
        #expect(found("safari zsh", names).isEmpty && found("lab", names).isEmpty)
    }

    @Test func appsAreNotFoundByTheirMacAlone() {
        let entries = [WindowSearch.Entry(title: "", app: "Mail", mac: "Studio", needsName: true), WindowSearch.Entry(title: "Inbox", app: "Mail", mac: "Studio")]
        #expect(WindowSearch.matches(entries, "studio") == [1])
        #expect(WindowSearch.matches(entries, "studio mail") == [0, 1])
    }

    @Test func lastUsedComesFirst() {
        var recency = Recency<Int>(limit: 3)
        #expect(recency.sorted([3, 1, 2]) { $0 } == [3, 1, 2])
        [1, 2, 1].forEach { recency.used($0) }
        #expect(recency.sorted([3, 2, 4, 1]) { $0 } == [1, 2, 3, 4])
        [5, 6].forEach { recency.used($0) }
        #expect(recency.sorted([2, 1, 5, 6]) { $0 } == [6, 5, 1, 2])
    }
}
