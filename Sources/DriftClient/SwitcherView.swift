import AppKit
import DriftCore
import SwiftUI

/// A search field above the windows. The panel handles the keys, `WindowSwitcher`.
struct SwitcherView: View {
    static let width: CGFloat = 600
    private static let fieldHeight: CGFloat = 54
    private static let rowHeight: CGFloat = 46
    private static let margin: CGFloat = 8
    /// Stays the same during a search, so nothing jumps.
    static func height(rows: Int) -> CGFloat { fieldHeight + 1 + CGFloat(min(max(rows, 5), 9)) * rowHeight + margin * 2 }

    @Bindable var list: SwitcherList
    let pick: (SwitcherRow) -> Void
    @FocusState private var isSearching: Bool

    var body: some View {
        let rows = list.rows, selected = list.selectedRow(in: rows)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 17, weight: .medium)).foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search windows, apps and window sets", text: $list.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 18))
                    .focused($isSearching)
            }
            .padding(.horizontal, 18)
            .frame(height: Self.fieldHeight)
            Divider()
            if rows.isEmpty { nothingFound } else { results(rows, selected: selected?.id) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
        .clipShape(.rect(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5) }
        .onAppear { isSearching = true }
        // The keyboard stays in the search field, so VoiceOver wouldn't notice.
        .onChange(of: selected?.id, initial: true) {
            if let selected { AccessibilityNotification.Announcement(SwitcherRowView.label(selected, showsMac: list.hasSeveralMacs)).post() }
        }
    }

    private func results(_ rows: [SwitcherRow], selected: SwitcherRow.ID?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        Button { pick(row) } label: { SwitcherRowView(row: row, isSelected: row.id == selected, showsMac: list.hasSeveralMacs) }
                            .buttonStyle(.plain)
                            .frame(height: Self.rowHeight)
                            .accessibilityLabel(SwitcherRowView.label(row, showsMac: list.hasSeveralMacs))
                            .accessibilityAddTraits(row.id == selected ? .isSelected : [])
                    }
                }
                .padding(Self.margin)
            }
            .onChange(of: selected) { if let selected { proxy.scrollTo(selected) } }
        }
    }

    @ViewBuilder private var nothingFound: some View {
        Group {
            if list.query.isEmpty { ContentUnavailableView("No Open Windows", systemImage: "macwindow") } else { ContentUnavailableView.search(text: list.query) }
        }
        .frame(maxHeight: .infinity)
    }
}

private struct SwitcherRowView: View {
    let row: SwitcherRow
    let isSelected: Bool
    let showsMac: Bool

    /// What the row says, whatever it stands for.
    private struct Content {
        var title: String
        /// Below the title.
        var detail: String?
        var icon: NSImage?
        var symbol = "macwindow"
        var isOpen = false
        var isLocked = false
        var mac: ClientModel?
        /// Already in `detail`.
        var namesMac = false
    }

    private static func content(_ row: SwitcherRow) -> Content {
        switch row {
        case .window(let model, let window, _):
            Content(title: window.title.isEmpty ? window.app : window.title, detail: window.title.isEmpty || window.title == window.app ? nil : window.app,
                    icon: window.isScreen ? nil : model.icons[window.app], symbol: window.isScreen ? "display" : "macwindow",
                    isOpen: model.floating.contains(window.id), isLocked: model.lock != nil && !window.isScreen, mac: model)
        case .app(let model, let app, _):
            Content(title: app.name, detail: "Open on \(model.name)", icon: model.appIcons[app.id], symbol: "app", mac: model, namesMac: true)
        case .set(let set, _):
            Content(title: set.name, detail: "Window set", symbol: "macwindow.on.rectangle")
        }
    }

    static func label(_ row: SwitcherRow, showsMac: Bool) -> String {
        let content = content(row)
        return [content.title, content.detail, showsMac && !content.namesMac ? content.mac?.name : nil,
                content.isOpen ? "Shown on this Mac" : nil, content.isLocked ? "Locked" : nil].compactMap(\.self).joined(separator: ", ")
    }

    private var second: AnyShapeStyle { isSelected ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.secondary) }

    var body: some View {
        let content = Self.content(row)
        HStack(spacing: 12) {
            Group {
                if let icon = content.icon {
                    Image(nsImage: icon).resizable().scaledToFit()
                } else {
                    Image(systemName: content.symbol).font(.system(size: 20)).foregroundStyle(second)
                }
            }
            .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(content.title).font(.system(size: 14)).lineLimit(1)
                if content.detail != nil || showsMac && content.mac != nil {
                    HStack(spacing: 5) {
                        if let detail = content.detail, !content.namesMac {
                            Text(detail)
                            if showsMac, content.mac != nil { Text("·") }
                        }
                        if showsMac, let mac = content.mac {
                            Circle().fill(mac.color.color)
                                .frame(width: 8, height: 8)
                                // It may have the color of the selection.
                                .overlay { if isSelected { Circle().inset(by: -1).stroke(.white, lineWidth: 1) } }
                        }
                        if content.namesMac { Text(content.detail ?? "") } else if showsMac, let mac = content.mac { Text(mac.name) }
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(second)
                    .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if content.isLocked { Label("Locked", systemImage: "lock.fill").font(.system(size: 12)).foregroundStyle(second) }
            if content.isOpen { Image(systemName: "checkmark").foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.tint)).help("Shown on this Mac") }
        }
        .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(isSelected ? Color(nsColor: .selectedContentBackgroundColor) : .clear, in: .rect(cornerRadius: 9, style: .continuous))
        .contentShape(.rect)
    }
}
