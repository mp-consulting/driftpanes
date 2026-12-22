import AppKit
import Charts
import SwiftUI

/// The window with the activity log, the same in both apps: filters on the left, what they leave on the right.
public struct ActivityView: View {
    private let log: ActivityLog
    @State private var filter: ActivityFilter
    @State private var isClearing = false
    @FocusState private var isSearching: Bool

    public init(log: ActivityLog, filter: ActivityFilter = ActivityFilter()) {
        self.log = log
        _filter = State(initialValue: filter)
    }

    public var body: some View {
        // "Last hour" has to move on while nothing happens.
        TimelineView(.everyMinute) { _ in
            HStack(spacing: 0) {
                filters.frame(width: 210)
                Divider()
                results.frame(minWidth: 380, maxWidth: .infinity)
            }
        }
        .frame(minHeight: 400)
        .confirmationDialog("Clear the activity log?", isPresented: $isClearing) {
            Button("Clear", role: .destructive) {
                log.clear()
                filter = ActivityFilter()
            }
        } message: {
            Text("This removes everything, not only what is shown. It can't be undone.")
        }
    }

    // MARK: Filters

    private var filters: some View {
        let counts = filter.counts(in: log.events)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Search", text: $filter.search, prompt: Text("Search"))
                        .textFieldStyle(.plain)
                        .focused($isSearching)
                        .onExitCommand { filter.search = "" }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 7))
                Button("Reset Filters", systemImage: "arrow.counterclockwise") { filter = ActivityFilter() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Show everything")
                    .disabled(filter == ActivityFilter())
            }
            .padding([.horizontal, .top], 12)
            .background { Button("Find") { isSearching = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true) }

            List(selection: Binding { Choice(kind: filter.kind) } set: { filter.kind = $0?.kind }) {
                row("All", symbol: "tray.full", count: counts.values.reduce(0, +)).tag(Choice(kind: nil))
                ForEach(ActivityEvent.Kind.allCases, id: \.self) { kind in
                    row(kind.title, symbol: kind.symbol, count: counts[kind] ?? 0).tag(Choice(kind: kind))
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .frame(minHeight: 210)

            VStack(alignment: .leading, spacing: 10) {
                picker("Time", selection: $filter.time) { ForEach(ActivityFilter.Time.allCases, id: \.self) { Text($0.title) } }
                    // The span was picked within the old one.
                    .onChange(of: filter.time) { filter.span = nil }
                picker("Mac", selection: $filter.mac) {
                    Text("All Macs").tag(String?.none)
                    ForEach(macs, id: \.self) { Text($0).tag(String?.some($0)) }
                }
            }
            .padding(12)
        }
    }

    private struct Choice: Hashable { let kind: ActivityEvent.Kind? }

    /// The picked one stays, or the menu would be blank.
    private var macs: [String] { Set(log.events.compactMap(\.mac) + [filter.mac].compactMap(\.self)).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    private func row(_ title: String, symbol: String, count: Int) -> some View {
        HStack {
            Label { Text(title) } icon: { Image(systemName: symbol).foregroundStyle(symbol == ActivityEvent.Kind.problem.symbol ? .orange : .accentColor) }
            Spacer()
            Text(count, format: .number).monospacedDigit().foregroundStyle(.secondary)
        }
        .opacity(count == 0 ? 0.5 : 1)
        .listRowSeparator(.hidden)
        .accessibilityElement(children: .combine)
    }

    private func picker(_ title: String, selection: Binding<some Hashable>, @ViewBuilder options: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).foregroundStyle(.secondary).accessibilityHidden(true)
            Picker(title, selection: selection, content: options).labelsHidden().fixedSize()
        }
    }

    // MARK: Results

    private var results: some View {
        let shown = filter.apply(to: log.events)
        return VStack(spacing: 0) {
            HStack {
                Text("\(shown.count) of \(log.events.count) events").monospacedDigit().foregroundStyle(.secondary)
                if let span = filter.span {
                    Button { filter.span = nil } label: { Label(Self.title(of: span), systemImage: "xmark.circle.fill").labelStyle(.titleAndIcon) }
                        .controlSize(.small)
                        .help("Show the whole time range")
                }
                Spacer()
                Button("Copy", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(ActivityFilter.text(of: shown), forType: .string)
                }
                .labelStyle(.titleAndIcon)
                .help("Copy the events shown as text")
                .disabled(shown.isEmpty)
                Button("Clear…") { isClearing = true }.disabled(log.events.isEmpty)
            }
            .padding(12)
            ActivityChart(bars: filter.bars(for: log.events), span: $filter.span)
                .frame(height: 74)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            Divider()
            list(shown)
            Divider()
            Text("Kept on this Mac for 30 days, without the names of windows or files.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
        }
    }

    private func list(_ shown: [ActivityEvent]) -> some View {
        List {
            ForEach(ActivityFilter.byDay(shown), id: \.day) { day in
                Section(Self.title(of: day.day)) {
                    ForEach(day.events) { ActivityRow(event: $0) }
                }
            }
        }
        .overlay {
            if log.events.isEmpty {
                ContentUnavailableView("No Activity Yet", systemImage: "list.bullet.rectangle", description: Text("Connections, windows and copied files will show up here."))
            } else if shown.isEmpty {
                ContentUnavailableView {
                    Label("Nothing Found", systemImage: "magnifyingglass")
                } description: {
                    Text("No event matches these filters.")
                } actions: {
                    Button("Show Everything") { filter = ActivityFilter() }
                }
            }
        }
    }

    private static func title(of day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Today" }
        if Calendar.current.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(date: .complete, time: .omitted)
    }

    private static func title(of span: Range<Date>) -> String {
        // The end isn't part of it, and midnight would name the next day.
        (span.lowerBound..<span.upperBound.addingTimeInterval(-1)).formatted(.interval.day().month().hour().minute())
    }

    /// Opened again and again, so the app keeps it.
    @MainActor public static func window(for log: ActivityLog) -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: ActivityView(log: log)))
        window.title = "Activity"
        window.isReleasedWhenClosed = false
        window.setContentSize(CGSize(width: 760, height: 540))
        window.center()
        window.setFrameAutosaveName("Activity")
        return window
    }
}

/// How much happened when, problems at the foot. Drag across it, or click a bar, to see only that.
private struct ActivityChart: View {
    let bars: [ActivityFilter.Bar]
    @Binding var span: Range<Date>?
    /// Where the drag began and is now.
    @State private var drag: ClosedRange<Date>?

    var body: some View {
        Chart(bars) { bar in
            let isPicked = (drag.map(snapped) ?? span)?.overlaps(bar.span) ?? true
            mark(bar, bar.problems, from: 0, color: isPicked ? .orange : .gray.opacity(0.4))
            mark(bar, bar.count - bar.problems, from: bar.problems, color: isPicked ? .accentColor : .gray.opacity(0.4))
        }
        .chartYAxis(.hidden)
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 6)) }
        .chartXScale(domain: (bars.first?.span.lowerBound ?? .now)...(bars.last?.span.upperBound ?? .now.addingTimeInterval(1)))
        .chartOverlay { chart in
            GeometryReader { area in
                Rectangle().fill(.clear).contentShape(.rect).gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag = range($0, chart, area) }
                        .onEnded {
                            let picked = range($0, chart, area).map(snapped)
                            drag = nil
                            // The same bar again lets go of it.
                            span = picked == span ? nil : picked
                        })
            }
        }
        // Keeps its place, so nothing jumps while typing.
        .opacity(bars.isEmpty ? 0 : 1)
        .accessibilityLabel("Events over time")
        .help("Drag across the bars to see only that time")
    }

    private func mark(_ bar: ActivityFilter.Bar, _ count: Int, from: Int, color: Color) -> some ChartContent {
        let gap = bar.span.upperBound.timeIntervalSince(bar.span.lowerBound) * 0.12
        return RectangleMark(xStart: .value("From", bar.span.lowerBound.addingTimeInterval(gap)), xEnd: .value("To", bar.span.upperBound.addingTimeInterval(-gap)),
                             yStart: .value("Events", from), yEnd: .value("Events", from + count))
            .foregroundStyle(color)
            .accessibilityLabel(bar.span.lowerBound.formatted(date: .abbreviated, time: .shortened))
            .accessibilityValue("\(count) \(from == 0 ? "problems" : "other events")")
            .accessibilityHidden(count == 0)
    }

    private func range(_ value: DragGesture.Value, _ chart: ChartProxy, _ area: GeometryProxy) -> ClosedRange<Date>? {
        guard let frame = chart.plotFrame.map({ area[$0] }), let first = bars.first, let last = bars.last else { return nil }
        func date(_ x: CGFloat) -> Date? {
            chart.value(atX: x - frame.minX, as: Date.self).map { min(max($0, first.span.lowerBound), last.span.upperBound.addingTimeInterval(-1)) }
        }
        guard let start = date(value.startLocation.x), let end = date(value.location.x) else { return nil }
        return min(start, end)...max(start, end)
    }

    /// Whole bars.
    private func snapped(_ range: ClosedRange<Date>) -> Range<Date> {
        let from = bars.last { $0.span.lowerBound <= range.lowerBound }?.span.lowerBound ?? range.lowerBound
        let to = bars.first { $0.span.upperBound > range.upperBound }?.span.upperBound ?? range.upperBound
        return from..<max(from, to)
    }
}

private extension ActivityFilter.Time {
    var title: String {
        switch self {
        case .all: "All 30 Days"
        case .hour: "Last Hour"
        case .day: "Last 24 Hours"
        case .today: "Today"
        case .yesterday: "Yesterday"
        case .week: "Last 7 Days"
        }
    }
}

private struct ActivityRow: View {
    let event: ActivityEvent

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: event.kind.symbol)
                .foregroundStyle(event.kind == .problem ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                .frame(width: 20)
                .accessibilityLabel(event.kind == .problem ? "Problem" : "")
                .accessibilityHidden(event.kind != .problem)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.count > 1 ? "\(event.text) (\(event.count) times)" : event.text).textSelection(.enabled)
                if let mac = event.mac { Text(mac).font(.callout).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 12)
            Text(event.date, format: .dateTime.hour().minute()).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

private extension ActivityEvent.Kind {
    var title: String {
        switch self {
        case .connection: "Connections"
        case .pairing: "Pairing"
        case .window: "Windows"
        case .app: "Apps"
        case .files: "Files"
        case .screen: "Screen and Lock"
        case .problem: "Problems"
        }
    }

    var symbol: String {
        switch self {
        case .connection: "network"
        case .pairing: "key"
        case .window: "macwindow"
        case .app: "app"
        case .files: "doc.on.doc"
        case .screen: "lock.display"
        case .problem: "exclamationmark.triangle.fill"
        }
    }
}
