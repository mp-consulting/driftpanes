import AppKit

/// Lies over a remote window's picture while that isn't what the window looks like right now.
final class WaitingOverlay {
    enum Reason: Equatable {
        /// There is no live picture yet, at most an old one.
        case loading
        /// Nothing arrives from the other Mac any more.
        case stalled

        var text: String { self == .loading ? "Loading…" : "Waiting for the network…" }
    }

    let layer = CALayer()
    private let badge = CALayer()
    private let spinner = CAShapeLayer()
    private let label = CATextLayer()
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
        layer.addSublayer(badge)
        badge.addSublayer(spinner)
        badge.addSublayer(label)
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
        // A stalled window can still be read.
        layer.backgroundColor = CGColor(gray: 0, alpha: reason == .loading ? 0.35 : 0.2)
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
        let size = CGSize(width: ceil(text.width) + 52, height: 32)
        // Out of the way of what is still worth reading.
        let y = reason == .loading ? bounds.midY - size.height / 2 : min(48, bounds.midY - size.height / 2)
        badge.frame = CGRect(x: (bounds.midX - size.width / 2).rounded(), y: y.rounded(), width: size.width, height: size.height)
        spinner.position = CGPoint(x: 20, y: 16)
        label.frame = CGRect(x: 36, y: ((32 - text.height) / 2).rounded(), width: ceil(text.width) + 4, height: ceil(text.height))
    }
}
