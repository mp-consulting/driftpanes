import SwiftUI

/// Tabs for the connected Macs, or a menu if their names don't fit next to each other. ⌘1, ⌘2 and so on work with both.
struct MacSwitcher: View {
    struct Mac: Identifiable {
        let id: ObjectIdentifier
        let name: String
        let color: ConnectionColor
    }

    let macs: [Mac]
    @Binding var selection: ObjectIdentifier

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                ForEach(Array(macs.enumerated()), id: \.element.id) { index, mac in
                    MacTab(mac: mac, isSelected: mac.id == selection, shortcut: index < 9 ? "⌘\(index + 1)" : nil) { selection = mac.id }
                }
            }
            menu
        }
        .frame(maxWidth: .infinity)
        .background {
            ForEach(Array(macs.prefix(9).enumerated()), id: \.element.id) { index, mac in
                Button("") { selection = mac.id }.keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
            }
            .opacity(0)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Connected Macs")
    }

    private var menu: some View {
        Menu {
            Picker("Mac", selection: $selection) {
                ForEach(macs) { Text($0.name).tag($0.id) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            if let mac = macs.first(where: { $0.id == selection }) {
                HStack(spacing: 6) {
                    ConnectionBadge(color: mac.color, size: 18)
                    Text(mac.name).fontWeight(.medium).lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(macs.count) Macs").foregroundStyle(.secondary).fixedSize()
                    Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(mac.color.color.opacity(0.18), in: .rect(cornerRadius: 7))
                .contentShape(.rect)
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help("Show another connected Mac")
    }
}

private struct MacTab: View {
    let mac: MacSwitcher.Mac
    let isSelected: Bool
    let shortcut: String?
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 6) {
                ConnectionBadge(color: mac.color, size: 18)
                // The same weight for all, or they would move when another one is picked.
                Text(mac.name).fontWeight(.medium).foregroundStyle(.primary.opacity(isSelected ? 1 : 0.65)).fixedSize()
            }
            .padding(.leading, 6)
            .padding(.trailing, 10)
            .frame(height: 28)
        }
        .buttonStyle(HighlightStyle(fill: isSelected ? mac.color.color.opacity(0.18) : nil))
        .help(shortcut.map { "Show \(mac.name) (\($0))" } ?? "Show \(mac.name)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
