import AppKit

/// The ticks of the slider in a connection's settings.
enum HaloSize: Int, Codable, CaseIterable {
    case off, border, small, medium, large

    /// How far it reaches around the window.
    var reach: CGFloat {
        switch self {
        case .off: 0
        case .border: 2
        case .small: 30
        case .medium: 60
        case .large: 108
        }
    }

    var title: String {
        switch self {
        case .off: "Off"
        case .border: "Thin border"
        case .small: "Small glow"
        case .medium: "Medium glow"
        case .large: "Large glow"
        }
    }
}

/// The sides of a window where nothing can be seen around it: the menu bar covers the top, and the others end with the screen.
struct CoveredSides: OptionSet {
    let rawValue: Int
    static let top = CoveredSides(rawValue: 1), bottom = CoveredSides(rawValue: 2), left = CoveredSides(rawValue: 4), right = CoveredSides(rawValue: 8)

    init(rawValue: Int) { self.rawValue = rawValue }

    /// The Dock covers only part of its side, so it doesn't count.
    init(of window: CGRect, on screen: CGRect, usable: CGRect) {
        let least: CGFloat = 2
        self = []
        if usable.maxY - window.maxY < least { insert(.top) }
        if window.minY - screen.minY < least { insert(.bottom) }
        if window.minX - screen.minX < least { insert(.left) }
        if screen.maxX - window.maxX < least { insert(.right) }
    }

    /// A line just inside these sides of a window. In a corner with a side that isn't covered it gets thinner until it's gone, because from
    /// there on the border runs outside: both next to each other would be twice as thick.
    func line(in window: CGRect, radius: CGFloat, width: CGFloat) -> CGPath {
        let radius = min(radius, window.width / 2, window.height / 2)
        let outline = CGPath(roundedRect: window, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let left = contains(.left) ? width : 0, right = contains(.right) ? width : 0, top = contains(.top) ? width : 0, bottom = contains(.bottom) ? width : 0
        let inner = CGRect(x: window.minX + left, y: window.minY + bottom, width: window.width - left - right, height: window.height - top - bottom)
        guard inner.width > 0, inner.height > 0 else { return outline }
        func corner(_ one: CGFloat, _ other: CGFloat) -> CGFloat {
            let smaller = one > 0 && other > 0 ? width : one + other > 0 ? width * 1.5 : 0
            return max(min(radius - smaller, inner.width / 2, inner.height / 2), 0)
        }
        let path = CGMutablePath()
        path.move(to: CGPoint(x: inner.midX, y: inner.minY))
        for (point, next, radius) in [
            (CGPoint(x: inner.maxX, y: inner.minY), CGPoint(x: inner.maxX, y: inner.midY), corner(right, bottom)),
            (CGPoint(x: inner.maxX, y: inner.maxY), CGPoint(x: inner.midX, y: inner.maxY), corner(right, top)),
            (CGPoint(x: inner.minX, y: inner.maxY), CGPoint(x: inner.minX, y: inner.midY), corner(left, top)),
            (CGPoint(x: inner.minX, y: inner.minY), CGPoint(x: inner.midX, y: inner.minY), corner(left, bottom)),
        ] {
            path.addArc(tangent1End: point, tangent2End: next, radius: radius)
        }
        path.closeSubpath()
        return outline.subtracting(path)
    }
}

struct HaloStyle: Equatable {
    var color: ConnectionColor
    var size = HaloSize.medium
}

/// A soft glow or a thin border around a floating window, in the color of its connection. A window of its own, because nothing can be drawn
/// outside the edges of another. Clicks go through it.
final class WindowHalo: NSWindow {
    /// How far the glow reaches.
    private var reach: CGFloat { glow.reach }
    private let glow: GlowView

    init(isBehind: Bool) {
        glow = GlowView(isHollow: !isBehind)
        super.init(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        collectionBehavior = .ignoresCycle
        contentView = glow
        // Window managers and VoiceOver look for windows this way.
        setAccessibilityElement(false)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    // AppKit would keep it off the menu bar, and so out of line with its window.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    /// Takes a new size with the next `surround`.
    var style: HaloStyle {
        get { glow.style }
        set { glow.style = newValue }
    }
    var radius: CGFloat {
        get { glow.radius }
        set { glow.radius = newValue }
    }
    /// Weaker around windows that don't have the keyboard, like their shadow.
    var isFocused: Bool {
        get { glow.isFocused }
        set { glow.isFocused = newValue }
    }

    func surround(_ frame: CGRect, on screen: NSScreen?) {
        setFrame(frame.insetBy(dx: -reach, dy: -reach), display: true)
        look(at: frame, on: screen)
    }

    /// After a move, which takes this window along.
    func look(at frame: CGRect, on screen: NSScreen?) {
        glow.covered = screen.map { CoveredSides(of: frame, on: $0.frame, usable: $0.visibleFrame) } ?? []
    }

    var covered: CoveredSides { glow.covered }
}

/// Draws the glow once, as a small picture whose corners stay while its middle stretches. So resizing a window costs nothing.
private final class GlowView: NSView {
    private let isHollow: Bool
    /// Just inside the window, on the sides where the glow can't be seen.
    private let line = CAShapeLayer()
    var covered: CoveredSides = [] { didSet { if covered != oldValue { redrawLine() } } }
    var style = HaloStyle(color: .blue) { didSet { if style != oldValue { redraw() } } }
    var reach: CGFloat { style.size.reach }
    private var pictureSize = CGSize.zero
    var radius: CGFloat = 0 { didSet { if radius != oldValue { redraw() } } }
    var isFocused = false { didSet { if isFocused != oldValue { redraw() } } }

    init(isHollow: Bool) {
        self.isHollow = isHollow
        super.init(frame: .zero)
        layer = CALayer()
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.addSublayer(line)
        redraw()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(redraw), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used from a nib") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        redraw()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if neededSize != pictureSize { redraw() }
        redrawLine()
    }

    /// The glow of a corner reaches as far along the edges as it does outwards. Around a small window there's nothing left to stretch.
    private var neededSize: CGSize {
        let side = (reach * 2 + radius) * 2 + 2
        return CGSize(width: min(side, bounds.width).rounded(), height: min(side, bounds.height).rounded())
    }

    private static let border: CGFloat = 1.5
    private var hasBorder: Bool { style.size == .border || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }

    private func redrawLine() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let window = bounds.insetBy(dx: reach, dy: reach), width: CGFloat = hasBorder ? Self.border : 2
        // Behind a real title bar it couldn't be seen.
        line.isHidden = !isHollow || covered.isEmpty || window.width <= width * 2 || window.height <= width * 2
        guard !line.isHidden else { return }
        line.path = covered.line(in: window, radius: radius, width: width)
        effectiveAppearance.performAsCurrentDrawingAppearance { line.fillColor = style.color.nsColor.cgColor }
        line.opacity = isFocused || style.size == .border ? 1 : 0.6
    }

    @objc private func redraw() {
        redrawLine()
        let scale: CGFloat = 2, size = neededSize
        pictureSize = size
        guard size.width > reach * 2, size.height > reach * 2 else { return }
        guard let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.scaleBy(x: scale, y: scale)
        let bounds = CGRect(origin: .zero, size: size), window = bounds.insetBy(dx: reach, dy: reach)
        func outline(_ distance: CGFloat) -> CGPath {
            let place = window.insetBy(dx: -distance, dy: -distance), radius = min(radius + distance, place.width / 2, place.height / 2)
            return CGPath(roundedRect: place, cornerWidth: radius, cornerHeight: radius, transform: nil)
        }
        if isHollow {
            context.addRect(bounds)
            context.addPath(outline(0))
            context.clip(using: .evenOdd)
        }
        var tint = CGColor.clear
        effectiveAppearance.performAsCurrentDrawingAppearance { tint = style.color.nsColor.cgColor }
        // Like smoke: a wide faint cloud and a closer one, without a line. Brown is so close to a shadow that it needs more.
        let spread = reach / HaloSize.medium.reach, density = (isFocused ? 1 : 0.7) * (style.color == .brown ? 1.6 : 1)
        if style.size != .border { for (distance, blur, strength) in [(6, 52, 0.35), (3, 24, 0.25)] as [(CGFloat, CGFloat, CGFloat)] {
            // Only the shadow lands in the picture, not what casts it. Shadows are measured in pixels.
            context.saveGState()
            context.setShadow(offset: CGSize(width: size.width * scale * 2, height: 0), blur: blur * spread * scale, color: tint.copy(alpha: strength * density))
            context.translateBy(x: -size.width * 2, y: 0)
            context.addPath(outline(distance * spread))
            context.setFillColor(.black)
            context.fillPath()
            context.restoreGState()
        } }
        // Also around the smoke if the user asked macOS for clear edges.
        if hasBorder {
            context.addPath(outline(Self.border))
            context.setFillColor(tint)
            context.fillPath()
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contents = context.makeImage()
        layer?.contentsScale = scale
        layer?.contentsCenter = CGRect(x: 0.5 - 1 / size.width, y: 0.5 - 1 / size.height, width: 2 / size.width, height: 2 / size.height)
        CATransaction.commit()
    }
}
