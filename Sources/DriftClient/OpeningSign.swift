import AppKit
import DriftCore
import SwiftUI

/// Says that an app is being opened on another Mac. The launcher is gone by then, and a big app takes many seconds to show a window.
/// One for all Macs, or two signs would lie on top of each other.
final class OpeningSign {
    static let shared = OpeningSign()

    struct Row: Identifiable {
        struct ID: Hashable {
            var mac: ObjectIdentifier
            var app: String
        }

        let id: ID
        let app: String
        let mac: String
        let icon: NSImage?
    }

    private(set) var rows: [Row] = []
    private var panel: StripPanel?

    /// Those of one Mac.
    func show(_ new: [Row], of mac: ObjectIdentifier) {
        let old = rows
        rows = old.filter { $0.id.mac != mac } + new
        guard rows.map(\.id) != old.map(\.id) else { return }
        guard !rows.isEmpty else {
            panel?.close()
            return panel = nil
        }
        for row in new where !old.contains(where: { $0.id == row.id }) {
            NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested, userInfo: [
                .announcement: "Opening \(row.app) on \(row.mac)", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
        let content = NSHostingView(rootView: OpeningList(rows: rows)), size = content.fittingSize
        let back = NSVisualEffectView(frame: CGRect(origin: .zero, size: size))
        (back.material, back.state, back.wantsLayer) = (.popover, .active, true)
        back.layer?.cornerRadius = 14
        back.layer?.cornerCurve = .continuous
        back.layer?.masksToBounds = true
        content.frame = back.bounds
        back.addSubview(content)
        // It stays on the screen where it came up.
        let screen = panel?.screen ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? .main
        let area = screen?.visibleFrame ?? .zero, panel = panel ?? StripPanel(level: NSWindow.Level.floating.rawValue, takesKeys: false)
        panel.ignoresMouseEvents = true
        panel.contentView = back
        panel.setFrame(CGRect(x: (area.midX - size.width / 2).rounded(), y: (area.midY - size.height / 2).rounded(), width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        self.panel = panel
    }
}

struct OpeningList: View {
    let rows: [OpeningSign.Row]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(rows) { row in
                HStack(spacing: 12) {
                    Group {
                        if let icon = row.icon { Image(nsImage: icon).resizable().scaledToFit() } else { Image(systemName: "app.dashed").font(.title) }
                    }
                    .frame(width: 36, height: 36)
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Opening \(row.app)…").fontWeight(.medium)
                        Text("on \(row.mac)").font(.callout).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    .frame(maxWidth: 280, alignment: .leading)
                    Spacer(minLength: 12)
                    ProgressView().controlSize(.small)
                }
            }
        }
        .padding(16)
        .fixedSize()
    }
}
