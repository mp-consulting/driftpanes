import AppKit
import SwiftUI

/// Tells the Macs apart, above all on the badges in the Dock. White symbols must stay readable on all of them, gray
/// would look switched off, and pink can't be told from red at that size.
enum ConnectionColor: String, Codable, CaseIterable {
    case blue, orange, purple, green, red, teal, brown

    var nsColor: NSColor {
        switch self {
        case .blue: .systemBlue
        case .orange: .systemOrange
        case .purple: .systemPurple
        case .green: .systemGreen
        case .teal: .systemTeal
        case .red: .systemRed
        case .brown: .systemBrown
        }
    }

    var color: Color { Color(nsColor: nsColor) }
    var title: String { rawValue.capitalized }
}

/// Looks like the badge on the Dock icons.
struct ConnectionBadge: View {
    let color: ConnectionColor
    var symbol = "display"
    var size: CGFloat = 26

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.color, in: .circle)
            .accessibilityHidden(true)
    }
}

struct ConnectionColorPicker: View {
    @Binding var selection: ConnectionColor

    var body: some View {
        HStack(spacing: 6) {
            ForEach(ConnectionColor.allCases, id: \.self) { color in
                Button { selection = color } label: {
                    Circle().fill(color.color)
                        .frame(width: 18, height: 18)
                        .overlay { if color == selection { Circle().fill(.white).frame(width: 7, height: 7) } }
                        .padding(3)
                        .overlay { Circle().strokeBorder(color.color, lineWidth: color == selection ? 1.5 : 0) }
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .help(color.title)
                .accessibilityLabel(color.title)
                .accessibilityAddTraits(color == selection ? .isSelected : [])
            }
        }
    }
}
