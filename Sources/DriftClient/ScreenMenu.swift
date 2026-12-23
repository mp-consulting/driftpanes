import DriftCore
import SwiftUI

/// What a window with a whole screen shows of it, laid out like the menu of macOS's green window button.
struct ScreenMenu: View {
    enum Choice: Equatable { case part(ScreenPart), fitted }

    let name: String
    /// Whether it has parts to zoom to.
    let isWide: Bool
    var isFullScreen = false
    @State var choice: Choice
    let choose: (Choice) -> Void
    let fillScreen: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Zoom To").font(.callout.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 10)
            HStack(spacing: 4) {
                tile(.all, "Entire", "rectangle.inset.filled")
                tile(.left, "Left", "rectangle.lefthalf.inset.filled")
                tile(.center, "Center", "rectangle.center.inset.filled")
                tile(.right, "Right", "rectangle.righthalf.inset.filled")
            }
            .padding(.top, 6)
            if !isWide {
                Text("This display isn't wider than yours.").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.top, 4)
            }
            Divider().padding(.horizontal, 10).padding(.vertical, 8)
            MenuRow(title: "Fit Display to This Mac", detail: "\(name)'s display takes the shape of yours until you close this window. Windows there may move.",
                    symbol: "aspectratio", isOn: choice == .fitted) { pick(choice == .fitted ? .part(.all) : .fitted) }
            Divider().padding(.horizontal, 10).padding(.vertical, 8)
            MenuRow(title: isFullScreen ? "Exit Full Screen" : "Full Screen", symbol: isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", action: fillScreen)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 12)
        .frame(width: 280)
    }

    private func pick(_ new: Choice) {
        choice = new
        choose(new)
    }

    private func tile(_ part: ScreenPart, _ title: String, _ symbol: String) -> some View {
        ScreenTile(title: title, symbol: symbol, isOn: choice == .part(part)) { pick(.part(part)) }.disabled(part != .all && !isWide)
    }
}

private struct ScreenTile: View {
    let title: String
    let symbol: String
    let isOn: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 22)).frame(height: 24)
                Text(title).font(.subheadline)
            }
            .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .opacity(isEnabled ? 1 : 0.35)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
        }
        .buttonStyle(HighlightStyle(fill: isOn ? Color(nsColor: .selectedContentBackgroundColor) : nil))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct MenuRow: View {
    let title: String
    var detail: String?
    let symbol: String
    var isOn = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: symbol).frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: 0)
                Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint).opacity(isOn ? 1 : 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .buttonStyle(HighlightStyle())
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Lights up under the pointer, and more when pressed, like the items of a menu.
struct HighlightStyle: ButtonStyle {
    /// Behind the one that is chosen.
    var fill: Color?

    func makeBody(configuration: Configuration) -> some View { Highlighted(configuration: configuration, fill: fill) }

    private struct Highlighted: View {
        let configuration: Configuration
        let fill: Color?
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .background(.primary.opacity(!isEnabled ? 0 : configuration.isPressed ? 0.16 : isHovered && fill == nil ? 0.08 : 0), in: .rect(cornerRadius: 7))
                .background(fill ?? .clear, in: .rect(cornerRadius: 7))
                .contentShape(.rect)
                .onHover { isHovered = $0 }
        }
    }
}
