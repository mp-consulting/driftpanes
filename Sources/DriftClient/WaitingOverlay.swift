import AppKit
import DriftCore

/// Lies over a remote window's picture while that is old, or while clicks don't get through.
final class WaitingOverlay {
    enum Reason: Equatable {
        /// There is no live picture yet, at most an old one.
        case loading
        /// Nothing arrives from the other Mac any more.
        case stalled

        /// The other Mac shows its lock screen, which would get every click.
        case locked
        /// A click hasn't been answered yet.
        case clicking
        case failed(ClickProblem)
        /// The other Mac was black, and someone there pressed Esc.
        case uncovered

        var text: String {
            switch self {
            case .loading: "Loading…"
            case .stalled: "Waiting for the network…"
            // `LockCard` says the rest.
            case .locked: ""
            case .failed(.locked): "Not clicked: that Mac is locked"
            case .uncovered: "Someone pressed Esc: that Mac's screen is visible"
            case .clicking: "Sending your click…"
            case .failed(.notAllowed): "Not clicked: the agent needs Accessibility access"
            case .failed(.covered): "Not clicked: another window is in front there"
            case .failed(.windowGone): "Not clicked: the window can't be found"
            }
        }

        /// Instead of the spinner, where waiting doesn't help.
        fileprivate var symbol: String? {
            switch self {
            case .loading, .stalled, .clicking, .locked: nil
            case .failed: "exclamationmark.triangle.fill"
            case .uncovered: "eye.fill"
            }
        }

        fileprivate var dimming: CGFloat {
            switch self {
            case .loading, .locked: 0.35
            // A stalled window can still be read.
            case .stalled: 0.2
            case .clicking, .failed, .uncovered: 0
            }
        }

        fileprivate var isCentered: Bool { self == .loading }
    }

    let layer = CALayer()
    private let badge = CALayer()
    private let spinner = CAShapeLayer()
    private let label = CATextLayer()
    private let icon = CALayer()
    private static let font = NSFont.systemFont(ofSize: 13, weight: .medium)

    private(set) var reason: Reason?

    init() {
        layer.opacity = 0
        badge.backgroundColor = CGColor(gray: 0.1, alpha: 0.85)
        badge.cornerRadius = 16
        spinner.fillColor = nil
        spinner.strokeColor = .white
        spinner.lineWidth = 2
        spinner.lineCap = .round
        spinner.path = CGPath(ellipseIn: CGRect(x: 1, y: 1, width: 14, height: 14), transform: nil)
        spinner.strokeEnd = 0.7
        spinner.bounds = CGRect(x: 0, y: 0, width: 16, height: 16)
        label.font = Self.font
        label.fontSize = Self.font.pointSize
        label.foregroundColor = .white
        label.truncationMode = .end
        layer.addSublayer(badge)
        badge.addSublayer(spinner)
        badge.addSublayer(label)
        icon.contentsGravity = .resizeAspect
        badge.addSublayer(icon)
    }

    func show(_ reason: Reason?) {
        guard reason != self.reason else { return }
        self.reason = reason
        CATransaction.begin()
        // The live picture must not look old for longer than it is.
        CATransaction.setAnimationDuration(reason == nil ? 0.15 : 0.25)
        layer.opacity = reason == nil ? 0 : 1
        CATransaction.commit()
        guard let reason else { return spinner.removeAllAnimations() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.backgroundColor = CGColor(gray: 0, alpha: reason.dimming)
        badge.isHidden = reason == .locked
        spinner.isHidden = reason.symbol != nil
        icon.isHidden = reason.symbol == nil
        icon.contents = reason.symbol.flatMap { symbol in
            NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 28, weight: .medium).applying(.init(paletteColors: [.white])))?
                .cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        label.string = reason.text
        place()
        CATransaction.commit()
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.byValue = 2 * Double.pi
        turn.duration = 0.9
        turn.repeatCount = .infinity
        // Or it stands still after the window was hidden.
        turn.isRemovedOnCompletion = false
        spinner.add(turn, forKey: "turn")
    }

    func place(in bounds: CGRect, contentsScale: CGFloat) {
        layer.frame = bounds
        label.contentsScale = contentsScale
        spinner.contentsScale = contentsScale
        place()
    }

    private func place() {
        guard let reason else { return }
        let bounds = layer.bounds
        let text = (reason.text as NSString).size(withAttributes: [.font: Self.font])
        let size = CGSize(width: min(ceil(text.width) + 52, max(bounds.width - 16, 60)), height: 32)
        // Out of the way of what is still worth reading.
        let y = reason.isCentered ? bounds.midY - size.height / 2 : min(48, bounds.midY - size.height / 2)
        badge.frame = CGRect(x: (bounds.midX - size.width / 2).rounded(), y: y.rounded(), width: size.width, height: size.height)
        spinner.position = CGPoint(x: 20, y: 16)
        icon.frame = CGRect(x: 12, y: 8, width: 16, height: 16)
        label.frame = CGRect(x: 36, y: ((32 - text.height) / 2).rounded(), width: size.width - 48, height: ceil(text.height))
    }
}
