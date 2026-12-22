import Foundation
import Observation

/// Something that happened, for the user to read later. Never put in codes, typed text, clipboard content, or the names of windows
/// and files: the list is kept for a month, and names of apps say enough.
public struct ActivityEvent: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case connection, pairing, window, app, files, screen, problem }

    public var id = UUID()
    /// Of the last time, if it happened more than once in a row.
    public var date: Date
    public var kind: Kind
    /// The other Mac, if one is meant.
    public var mac: String?
    public var text: String
    public var count = 1

    public static func items(_ count: Int) -> String { count == 1 ? "1 item" : "\(count) items" }
}

/// What the app or the agent did lately, newest last.
@MainActor @Observable
public final class ActivityLog {
    public static let maximumCount = 1000
    static let maximumAge: TimeInterval = 30 * 24 * 60 * 60
    /// The same thing again within this time only counts up, or someone knocking at the port would push out everything else.
    static let repeatInterval: TimeInterval = 60 * 60

    public private(set) var events: [ActivityEvent]
    @ObservationIgnored private let file: SecretFile<[ActivityEvent]>?
    @ObservationIgnored private var saving: Task<Void, Never>?

    /// Without a file it's gone at the end, as in tests.
    public init(file: SecretFile<[ActivityEvent]>? = nil) {
        self.file = file
        events = file?.load() ?? []
        removeOld(at: .now)
    }

    /// Some of the text comes from the other Mac. Returns the event for `rename`.
    @discardableResult
    public func add(_ kind: ActivityEvent.Kind, _ text: String, mac: String? = nil, at date: Date = .now) -> UUID {
        let text = String(text.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(300))
        defer { save() }
        if let index = events.lastIndex(where: { $0.kind == kind && $0.mac == mac && $0.text == text }), index >= events.count - 3,
           date.timeIntervalSince(events[index].date) < Self.repeatInterval {
            var event = events.remove(at: index)
            event.date = date
            event.count += 1
            events.append(event)
            return event.id
        }
        let event = ActivityEvent(date: date, kind: kind, mac: mac, text: text)
        events.append(event)
        removeOld(at: date)
        return event.id
    }

    /// Who it was turned out later.
    public func rename(_ id: UUID, mac: String) {
        guard let index = events.lastIndex(where: { $0.id == id }) else { return }
        events[index].mac = mac
        save()
    }

    public func clear() {
        events = []
        flush()
    }

    private func removeOld(at date: Date) {
        events.removeAll { date.timeIntervalSince($0.date) > Self.maximumAge }
        events.removeFirst(max(events.count - Self.maximumCount, 0))
    }

    /// Several often come at once.
    private func save() {
        guard file != nil, saving == nil else { return }
        saving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.flush() }
        }
    }

    /// Before the app quits.
    public func flush() {
        saving?.cancel()
        saving = nil
        try? file?.save(events)
    }
}

/// What the activity window shows.
public struct ActivityFilter: Equatable, Sendable {
    public enum Time: CaseIterable, Sendable { case all, hour, day, today, yesterday, week }

    public var search = ""
    public var kind: ActivityEvent.Kind?
    public var time = Time.all
    public var mac: String?
    /// Picked in the chart, within `time`.
    public var span: Range<Date>?

    public init() {}

    /// Newest first.
    public func apply(to events: [ActivityEvent], now: Date = .now, calendar: Calendar = .current) -> [ActivityEvent] {
        matching(events, now: now, calendar: calendar).filter { (kind == nil || $0.kind == kind) && (span?.contains($0.date) ?? true) }
    }

    /// How many each kind would show.
    public func counts(in events: [ActivityEvent], now: Date = .now, calendar: Calendar = .current) -> [ActivityEvent.Kind: Int] {
        matching(events, now: now, calendar: calendar).filter { span?.contains($0.date) ?? true }.reduce(into: [:]) { $0[$1.kind, default: 0] += 1 }
    }

    /// All but the kind and the span.
    private func matching(_ events: [ActivityEvent], now: Date, calendar: Calendar) -> [ActivityEvent] {
        let words = search.split(whereSeparator: \.isWhitespace), range = range(now: now, calendar: calendar)
        return events.reversed().filter { event in
            (range?.contains(event.date) ?? true) && (mac == nil || event.mac == mac)
                && words.allSatisfy { event.text.localizedStandardContains($0) || event.mac?.localizedStandardContains($0) == true }
        }
    }

    /// `nil` for everything.
    func range(now: Date, calendar: Calendar) -> Range<Date>? {
        let today = calendar.startOfDay(for: now)
        func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: today) ?? today }
        return switch time {
        case .all: nil
        case .hour: now.addingTimeInterval(-3600)..<Date.distantFuture
        case .day: now.addingTimeInterval(-86_400)..<Date.distantFuture
        case .today: today..<Date.distantFuture
        case .yesterday: day(-1)..<today
        case .week: day(-6)..<Date.distantFuture
        }
    }

    public struct Bar: Equatable, Sendable, Identifiable {
        public var span: Range<Date>
        public var count = 0
        /// Part of `count`.
        public var problems = 0
        public var id: Date { span.lowerBound }
    }

    /// The whole time range at a glance, whatever `span` is, empty hours or days included.
    public func bars(for events: [ActivityEvent], now: Date = .now, calendar: Calendar = .current) -> [Bar] {
        var whole = self
        whole.span = nil
        let shown = whole.apply(to: events, now: now, calendar: calendar)
        guard let oldest = shown.last?.date, let newest = shown.first?.date else { return [] }
        let range = range(now: now, calendar: calendar)
        let start = range?.lowerBound ?? oldest, end = max(newest, min(range?.upperBound.addingTimeInterval(-1) ?? now, now))
        let length = end.timeIntervalSince(start)
        let (unit, step): (Calendar.Component, Int) = length <= 2 * 3600 ? (.minute, 5) : length <= 2.5 * 86_400 ? (.hour, 1) : (.day, 1)
        var bars: [Bar] = [], from = calendar.dateInterval(of: unit == .minute ? .hour : unit, for: start)?.start ?? start
        while from <= end, bars.count < 100, let to = calendar.date(byAdding: unit, value: step, to: from) {
            if to > start { bars.append(Bar(span: from..<to)) }
            from = to
        }
        for event in shown {
            guard let index = bars.lastIndex(where: { $0.span.lowerBound <= event.date }) else { continue }
            bars[index].count += 1
            if event.kind == .problem { bars[index].problems += 1 }
        }
        return bars
    }

    public static func byDay(_ events: [ActivityEvent], calendar: Calendar = .current) -> [(day: Date, events: [ActivityEvent])] {
        Dictionary(grouping: events) { calendar.startOfDay(for: $0.date) }.sorted { $0.key > $1.key }.map { ($0.key, $0.value) }
    }

    /// For the clipboard, oldest first, a line each.
    public static func text(of events: [ActivityEvent]) -> String {
        events.reversed().map { event in
            [event.date.formatted(.iso8601.year().month().day().dateSeparator(.dash).time(includingFractionalSeconds: false).timeSeparator(.colon).dateTimeSeparator(.space)),
             event.mac, event.count > 1 ? "\(event.text) (\(event.count) times)" : event.text].compactMap(\.self).joined(separator: "  ")
        }.joined(separator: "\n")
    }
}
