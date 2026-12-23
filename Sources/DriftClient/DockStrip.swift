import AppKit
import DriftCore

/// One app in the strip.
private final class DockTile: NSView {
    var app: InstalledApp { didSet { showState() } }
    var press: () -> Void = {}
    /// False if there is nothing to show.
    var showMenu: () -> Bool = { false }
    var image: NSImage? { didSet { picture.image = image } }
    private let picture = NSImageView()
    private let shade = NSView()
    private let dot = NSView()

    init(_ app: InstalledApp) {
        self.app = app
        super.init(frame: .zero)
        wantsLayer = true
        shade.wantsLayer = true
        shade.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.2).cgColor
        shade.layer?.cornerCurve = .continuous
        shade.isHidden = true
        picture.imageScaling = .scaleProportionallyUpOrDown
        dot.wantsLayer = true
        dot.layer?.backgroundColor = NSColor.white.cgColor
        dot.layer?.cornerRadius = 2
        [shade, picture, dot].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        showState()
    }

    private func showState() {
        dot.isHidden = !app.isRunning
        setAccessibilityLabel(app.name)
        setAccessibilityValue(app.isRunning ? "Open" : nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used from a nib") }

    var isHovered = false { didSet { shade.isHidden = !isHovered } }

    /// The dot is on the side of this Mac's Dock, as in the Dock itself.
    func layOut(_ frame: CGRect, side: NSRectEdge) {
        self.frame = frame
        let inset = (frame.width * 0.07).rounded()
        picture.frame = bounds.insetBy(dx: inset, dy: inset)
        shade.frame = bounds.insetBy(dx: 1, dy: 1)
        shade.layer?.cornerRadius = frame.width * 0.24
        let middle = CGPoint(x: bounds.midX - 2, y: bounds.midY - 2)
        let origin = switch side {
        case .minX: CGPoint(x: -5, y: middle.y)
        case .maxX: CGPoint(x: bounds.maxX + 1, y: middle.y)
        default: CGPoint(x: middle.x, y: -5)
        }
        dot.frame = CGRect(origin: origin, size: CGSize(width: 4, height: 4))
    }

    /// Big apps take their time, and there's no window to look at until then.
    var isOpening = false {
        didSet {
            guard isOpening != oldValue else { return }
            guard isOpening else { return picture.layer?.removeAnimation(forKey: "opening") ?? () }
            picture.wantsLayer = true
            let pulse = CABasicAnimation(keyPath: "opacity")
            (pulse.fromValue, pulse.toValue, pulse.duration, pulse.autoreverses, pulse.repeatCount) = (1, 0.35, 0.6, true, .infinity)
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            picture.layer?.add(pulse, forKey: "opening")
        }
    }

    /// The icon in it takes no clicks of its own.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private var isPressed = false { didSet { picture.alphaValue = isPressed ? 0.55 : 1 } }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { _ = showMenu() } else { isPressed = true }
    }
    override func rightMouseDown(with event: NSEvent) { _ = showMenu() }
    override func mouseUp(with event: NSEvent) {
        guard isPressed else { return }
        isPressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { press() }
    }
    override func accessibilityPerformPress() -> Bool {
        press()
        return true
    }
    override func accessibilityPerformShowMenu() -> Bool { showMenu() }
}

/// What a line of an app's menu does. The line keeps it.
private final class MenuAction: NSObject {
    private let run: () -> Void
    private init(_ run: @escaping () -> Void) { self.run = run }
    @objc private func pick() { run() }

    static func line(for item: DockMenu.Item, run: @escaping () -> Void) -> NSMenuItem {
        let action = MenuAction(run), line = NSMenuItem(title: item.title, action: #selector(pick), keyEquivalent: "")
        (line.target, line.representedObject) = (action, action)
        line.state = item.isChecked ? .on : .off
        return line
    }
}

/// The other Mac's Dock, in a strip that slides out next to this Mac's own. Drawn here from the list of its apps, so it's sharp and
/// there at once. A click shows the app's windows here, or opens it there.
final class DockStrip: EdgeStrip {
    private let panel = StripPanel(level: Int(CGWindowLevelForKey(.dockWindow)) - 1, takesKeys: false)
    /// The name of the app under the pointer.
    private let label = StripPanel(level: Int(CGWindowLevelForKey(.dockWindow)), takesKeys: false)
    private let labelText = NSTextField(labelWithString: "")
    private let back = NSView()
    private let title = NSTextField(wrappingLabelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let reveal: () -> Void
    private let open: (InstalledApp) -> Void
    private var tiles: [DockTile] = []
    private var icons: [String: NSImage] = [:]
    private var place: EdgePlace?
    private var opening: Set<String> = []

    private(set) var isOut = false
    /// Right-clicked, until its menu is gone.
    private var openMenu: NSMenu?
    var isInUse: Bool { openMenu != nil }
    /// What the menu of an app has, and what was picked there.
    var sections: (InstalledApp) -> [[DockMenu.Item]] = { _ in [] }
    var choose: (DockMenu.Choice, InstalledApp) -> Void = { _, _ in }
    var problem: StripProblem? {
        didSet {
            guard problem != oldValue else { return }
            if problem != nil { openMenu?.cancelTracking() }
            layOut()
        }
    }

    private static let padding: CGFloat = 8

    /// `reveal` is called when it comes out, to ask for what is in the Dock now.
    init(reveal: @escaping () -> Void, open: @escaping (InstalledApp) -> Void) {
        (self.reveal, self.open) = (reveal, open)
        back.wantsLayer = true
        back.layer?.cornerRadius = 18
        back.layer?.cornerCurve = .continuous
        title.font = .systemFont(ofSize: 11, weight: .semibold)
        title.maximumNumberOfLines = 2
        title.alignment = .center
        title.isSelectable = false
        status.font = .systemFont(ofSize: 12)
        for field in [title, status] { field.textColor = .white }
        [title, status].forEach(back.addSubview)
        panel.contentView = back

        let bubble = NSVisualEffectView()
        (bubble.material, bubble.state, bubble.wantsLayer) = (.toolTip, .active, true)
        bubble.layer?.cornerRadius = 7
        bubble.layer?.cornerCurve = .continuous
        bubble.layer?.masksToBounds = true
        labelText.font = .systemFont(ofSize: 13)
        bubble.addSubview(labelText)
        label.contentView = bubble
        label.ignoresMouseEvents = true
    }

    private var look: (name: String, color: ConnectionColor)?

    func use(name: String, color: ConnectionColor) {
        guard look?.name != name || look?.color != color else { return }
        look = (name, color)
        title.stringValue = name
        back.layer?.backgroundColor = color.stripColor.cgColor
        panel.setAccessibilityLabel("Dock of \(name)")
        layOut()
    }

    // MARK: What arrives

    func show(_ apps: [InstalledApp]) {
        let shown = DockApps.tiles(apps)
        guard shown != tiles.map(\.app) else { return }
        // Often only how much they were used is new. Fresh tiles would blink, and lose a click that is under way.
        if shown.map(\.id) == tiles.map(\.app.id) {
            for (tile, app) in zip(tiles, shown) { tile.app = app }
            return
        }
        tiles.forEach { $0.removeFromSuperview() }
        tiles = shown.map { app in
            let tile = DockTile(app)
            tile.image = icons[app.id]
            tile.isOpening = opening.contains(app.id)
            tile.press = { [weak self, weak tile] in if let tile { self?.pressed(tile.app) } }
            tile.showMenu = { [weak self, weak tile] in tile.flatMap { self?.showMenu(at: $0) } ?? false }
            back.addSubview(tile)
            return tile
        }
        hovered = nil
        layOut()
    }

    func setIcon(_ image: NSImage?, for id: String) {
        icons[id] = image
        tiles.first { $0.app.id == id }?.image = image
    }

    private func pressed(_ app: InstalledApp) {
        guard problem == nil else { return }
        open(app)
    }

    // MARK: Menu

    private func menu(of app: InstalledApp) -> NSMenu? {
        let sections = problem == nil ? sections(app) : []
        guard !sections.isEmpty else { return nil }
        let menu = NSMenu(title: app.name)
        menu.autoenablesItems = false
        for section in sections {
            if menu.numberOfItems > 0 { menu.addItem(.separator()) }
            for item in section { menu.addItem(MenuAction.line(for: item) { [weak self] in self?.choose(item.choice, app) }) }
        }
        return menu
    }

    /// A menu keeps the run loop to itself, in another mode, until it closes. So it opens from the run loop and never from a task:
    /// everything else on the main actor, such as `StripEdge` looking for the pointer, would wait for it. VoiceOver would, too.
    private func showMenu(at tile: DockTile) -> Bool {
        guard isOut, openMenu == nil, let menu = menu(of: tile.app) else { return false }
        openMenu = menu
        // Its name would be in the way.
        hovered = nil
        RunLoop.main.perform { [weak self, weak tile] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let tile, let menu = self.openMenu, self.isOut, self.problem == nil { menu.popUp(positioning: nil, at: self.corner(of: menu, at: tile), in: tile) }
                self.openMenu = nil
            }
        }
        return true
    }

    /// Where its top left goes, on the side away from this Mac's Dock.
    private func corner(of menu: NSMenu, at tile: NSView) -> CGPoint {
        switch place?.side {
        case .minX: CGPoint(x: tile.bounds.maxX + 10, y: tile.bounds.maxY)
        case .maxX: CGPoint(x: -10 - menu.size.width, y: tile.bounds.maxY)
        default: CGPoint(x: 0, y: tile.bounds.maxY + 10 + menu.size.height)
        }
    }

    func startsOpening(_ id: String) { opening.insert(id); updateOpening() }
    /// Its window is here, or won't come.
    func finishedOpening() { opening = []; updateOpening() }
    private func updateOpening() { tiles.forEach { $0.isOpening = opening.contains($0.app.id) } }

    // MARK: Sliding

    var frames: [CGRect] {
        guard isOut, let place else { return [] }
        return [DockStripRules.reach(of: target, side: place.side, screen: place.screen.frame)]
    }
    /// While its menu is open, a click is for that or closes it.
    func owns(_ window: NSWindow?) -> Bool { window === panel || isInUse }
    var thickness: CGFloat { (place?.side == .minY ? target.height : target.width) + 8 }

    func slideOut(at place: EdgePlace) {
        self.place = place
        isOut = true
        reveal()
        layOut()
        let end = target
        panel.setFrame(tucked, display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        animate(.easeOut) { panel in
            panel.setFrame(end, display: true)
            panel.alphaValue = 1
        } completion: { [weak self] in
            // The list may have come meanwhile, and the animation went on to the old size.
            if let self, isOut { layOut() }
        }
    }

    func slideIn() {
        guard isOut else { return }
        isOut = false
        openMenu?.cancelTracking()
        hovered = nil
        let end = tucked
        animate(.easeIn) { panel in
            panel.setFrame(end, display: true)
            panel.alphaValue = 0
        } completion: { [weak self] in
            if let self, !isOut { panel.orderOut(nil) }
        }
    }

    func close() {
        isOut = false
        openMenu?.cancelTracking()
        label.close()
        panel.close()
    }

    /// A little closer to the side it comes from. It fades, too: it would show through this Mac's Dock.
    private var tucked: CGRect {
        guard let place, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return target }
        return switch place.side {
        case .minX: target.offsetBy(dx: -28, dy: 0)
        case .maxX: target.offsetBy(dx: 28, dy: 0)
        default: target.offsetBy(dx: 0, dy: -28)
        }
    }

    private func animate(_ timing: CAMediaTimingFunctionName, _ change: (NSPanel) -> Void, completion: @escaping @MainActor @Sendable () -> Void) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(name: timing)
            change(panel.animator())
        } completionHandler: {
            MainActor.assumeIsolated { completion() }
        }
    }

    // MARK: Layout

    private var message: String? {
        switch problem {
        case .locked: "Locked"
        case .stalled: "Not answering"
        case nil: tiles.isEmpty ? "Loading…" : nil
        }
    }

    private var target = CGRect.zero

    private func layOut() {
        let screen = place?.screen.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900), side = place?.side ?? .minY
        let isUpright = side != .minY, message = message, padding = Self.padding
        title.maximumNumberOfLines = isUpright ? 3 : 2
        let nameWidth = isUpright ? 64 : min(ceil(title.width(of: title.stringValue)), 96)
        let nameHeight = ceil(title.sizeThatFits(NSSize(width: nameWidth, height: 100)).height)
        // The name, and air at both ends.
        let start = padding + 4 + (isUpright ? nameHeight : nameWidth) + padding
        let tile = DockStripRules.tile(for: tiles.count, in: (isUpright ? screen.height - 80 : screen.width) - 16 - start - padding)
        status.stringValue = message ?? ""
        status.isHidden = message == nil
        let text = CGSize(width: ceil(status.width(of: status.stringValue)), height: ceil(status.intrinsicContentSize.height))
        let length = message == nil ? tile * CGFloat(tiles.count) : isUpright ? text.height + 4 : text.width
        // Room for the dots at the bottom.
        let across = max(tile, isUpright ? nameWidth : nameHeight, isUpright && message != nil ? text.width : 0) + 2 * padding
        let size = isUpright ? CGSize(width: across, height: start + length + padding) : CGSize(width: start + length + padding, height: across)
        title.frame = isUpright ? CGRect(x: (size.width - nameWidth) / 2, y: size.height - padding - 4 - nameHeight, width: nameWidth, height: nameHeight)
            : CGRect(x: padding + 4, y: ((size.height - nameHeight) / 2).rounded(), width: nameWidth, height: nameHeight)
        status.frame = CGRect(origin: isUpright ? CGPoint(x: (size.width - text.width) / 2, y: padding) : CGPoint(x: start, y: (size.height - text.height) / 2), size: text)
        for (index, view) in tiles.enumerated() {
            view.isHidden = message != nil
            let along = start + tile * CGFloat(index)
            view.layOut(isUpright ? CGRect(x: ((size.width - tile) / 2).rounded(), y: size.height - along - tile, width: tile, height: tile)
                : CGRect(x: along, y: ((size.height - tile) / 2).rounded(), width: tile, height: tile), side: side)
        }
        guard let place else {
            target = CGRect(origin: .zero, size: size)
            return panel.setContentSize(size)
        }
        target = DockStripRules.frame(of: size, side: side, depth: place.depth, pointer: place.pointer, screen: screen)
        if isOut { panel.setFrame(target, display: true) }
    }

    // MARK: Pointer

    private weak var hovered: DockTile? {
        didSet {
            guard hovered !== oldValue else { return }
            oldValue?.isHovered = false
            hovered?.isHovered = true
            showLabel()
        }
    }

    /// Told by `StripEdge`: the panel never has the keyboard, and macOS tells only few of those about the pointer.
    func pointerMoved(to point: CGPoint) {
        guard !isInUse else { return }
        let inside = CGPoint(x: point.x - panel.frame.minX, y: point.y - panel.frame.minY)
        hovered = tiles.first { !$0.isHidden && $0.frame.contains(inside) }
    }

    private func showLabel() {
        guard isOut, let hovered, let place else { return label.orderOut(nil) }
        labelText.stringValue = hovered.app.name
        let text = CGSize(width: ceil(labelText.width(of: hovered.app.name)), height: ceil(labelText.intrinsicContentSize.height))
        let size = CGSize(width: text.width + 16, height: text.height + 8)
        labelText.frame = CGRect(origin: CGPoint(x: 8, y: 4), size: text)
        let tile = hovered.frame.offsetBy(dx: target.minX, dy: target.minY), screen = place.screen.frame
        var origin = switch place.side {
        case .minX: CGPoint(x: target.maxX + 6, y: tile.midY - size.height / 2)
        case .maxX: CGPoint(x: target.minX - 6 - size.width, y: tile.midY - size.height / 2)
        default: CGPoint(x: tile.midX - size.width / 2, y: target.maxY + 6)
        }
        origin.x = max(min(origin.x, screen.maxX - size.width - 4), screen.minX + 4)
        label.setFrame(CGRect(origin: origin, size: size), display: true)
        label.orderFrontRegardless()
    }

    /// For tests.
    var shownMessage: String? { message }
    var shownApps: [String] { tiles.map(\.app.id) }
    var openingApps: Set<String> { opening }
    var shownLabel: String? { label.isVisible ? labelText.stringValue : nil }
    var frame: CGRect { target }
    var content: NSView { back }
    func tileFrame(_ id: String) -> CGRect? { tiles.first { $0.app.id == id }?.frame }
    func menu(of id: String) -> NSMenu? { tiles.first { $0.app.id == id }.flatMap { menu(of: $0.app) } }
    func press(_ id: String) { tiles.first { $0.app.id == id }?.press() }
}
