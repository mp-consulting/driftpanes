import Foundation
import Testing
@testable import DriftCore

@MainActor struct ActivityTests {
    private let start = Date(timeIntervalSinceNow: -86_400)

    @Test func repeatsCountUpInsteadOfPushingOutTheRest() {
        let log = ActivityLog()
        log.add(.connection, "Connected", mac: "Studio", at: start)
        for second in 0..<5000 { log.add(.problem, "Refused", at: start.addingTimeInterval(Double(second) / 10)) }
        #expect(log.events.map(\.count) == [1, 5000])
        log.add(.problem, "Refused", at: start.addingTimeInterval(20_000))
        log.add(.problem, "Refused", mac: "Studio", at: start.addingTimeInterval(20_000))
        #expect(log.events.count == 4)
    }

    @Test func staysSmall() {
        let log = ActivityLog()
        log.add(.app, "Old", at: start.addingTimeInterval(-31 * 86_400))
        for number in 0..<1200 { log.add(.app, "Opened \(number)", at: start) }
        #expect(log.events.count == ActivityLog.maximumCount && log.events.last?.text == "Opened 1199")
        log.add(.problem, "a\n" + String(repeating: "b", count: 1000))
        #expect(log.events.last?.text.count == 300 && log.events.last?.text.hasPrefix("a bb") == true)
    }

    @Test func isKeptAndCleared() {
        let folder = URL.temporaryDirectory.appending(path: "driftpanes-\(UUID().uuidString)"), file = SecretFile<[ActivityEvent]>(name: "log", directory: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = ActivityLog(file: file)
        log.rename(log.add(.connection, "Connected"), mac: "Studio")
        log.flush()
        #expect(ActivityLog(file: file).events == log.events && log.events.first?.mac == "Studio")
        log.clear()
        #expect(ActivityLog(file: file).events.isEmpty)
    }

    /// Noon, two days of events: 1 connection yesterday, then a window and two problems today.
    private func sample() throws -> (events: [ActivityEvent], now: Date, calendar: Calendar) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Paris"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 10, hour: 12)))
        let hour = 3600.0
        return ([ActivityEvent(date: now.addingTimeInterval(-20 * hour), kind: .connection, mac: "Studio", text: "Connected"),
                 ActivityEvent(date: now.addingTimeInterval(-5 * hour), kind: .window, mac: "Laptop", text: "Showed a window of Notes"),
                 ActivityEvent(date: now.addingTimeInterval(-600), kind: .problem, mac: "Studio", text: "Stopped answering"),
                 ActivityEvent(date: now.addingTimeInterval(-300), kind: .problem, text: "Refused", count: 3)], now, calendar)
    }

    @Test func filtersWorkTogether() throws {
        let (events, now, calendar) = try sample()
        func found(_ change: (inout ActivityFilter) -> Void) -> [String] {
            var filter = ActivityFilter()
            change(&filter)
            return filter.apply(to: events, now: now, calendar: calendar).map(\.text)
        }
        #expect(found { _ in } == ["Refused", "Stopped answering", "Showed a window of Notes", "Connected"])
        // Every word, in the text or the Mac's name.
        #expect(found { $0.search = " studio  STOPPED" } == ["Stopped answering"])
        #expect(found { $0.mac = "Studio"; $0.time = .today } == ["Stopped answering"])
        #expect(found { $0.time = .yesterday } == ["Connected"])
        #expect(found { $0.time = .hour }.count == 2 && found { $0.time = .day }.count == 4 && found { $0.time = .week }.count == 4)
        #expect(found { $0.kind = .problem; $0.span = now.addingTimeInterval(-400)..<now } == ["Refused"])
        var filter = ActivityFilter()
        filter.kind = .window
        filter.mac = "Studio"
        // The counts say what another kind would show.
        #expect(filter.counts(in: events, now: now, calendar: calendar) == [.connection: 1, .problem: 1])
    }

    @Test func barsCoverTheWholeRange() throws {
        let (events, now, calendar) = try sample()
        var filter = ActivityFilter()
        let hours = filter.bars(for: events, now: now, calendar: calendar)
        #expect(hours.count == 21 && hours.map(\.count).reduce(0, +) == 4 && hours[19].problems == 2)
        filter.span = hours[0].span
        #expect(filter.bars(for: events, now: now, calendar: calendar) == hours)
        #expect(filter.apply(to: events, now: now, calendar: calendar).map(\.text) == ["Connected"])
        filter = ActivityFilter()
        filter.time = .week
        #expect(filter.bars(for: events, now: now, calendar: calendar).map(\.count) == [0, 0, 0, 0, 0, 1, 3])
        filter.time = .yesterday
        #expect(filter.bars(for: events, now: now, calendar: calendar).count == 24)
        filter.time = .hour
        #expect(filter.bars(for: events, now: now, calendar: calendar).map(\.count).reduce(0, +) == 2)
        #expect(filter.bars(for: [], now: now, calendar: calendar).isEmpty)
    }

    @Test func copiesALineEach() throws {
        let events = try sample().events
        let lines = ActivityFilter.text(of: ActivityFilter().apply(to: events, now: try sample().now)).split(separator: "\n")
        #expect(lines.count == 4 && lines[0].hasSuffix("  Studio  Connected") && lines[3].hasSuffix("  Refused (3 times)"))
    }
}
