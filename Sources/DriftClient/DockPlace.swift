import AppKit

/// Where to point at the Dock from, given a click in it.
struct DockPlace: Equatable {
    var point: CGPoint
    var edge: NSRectEdge
    /// The Dock shows the app's name next to the icon while the pointer is there, and nothing can hide it. Its size, arrow included, with a little air.
    static let label = CGSize(width: 112, height: 38)

    /// The Dock takes its side of the screen out of the `usable` part. When it hides itself there's no telling, so the nearest side it can be on.
    init(pointer: CGPoint, screen: CGRect, usable: CGRect) {
        let sides: [(edge: NSRectEdge, taken: CGFloat, distance: CGFloat)] = [
            (.maxY, usable.minY - screen.minY, pointer.y - screen.minY),
            (.maxX, usable.minX - screen.minX, pointer.x - screen.minX),
            (.minX, screen.maxX - usable.maxX, screen.maxX - pointer.x),
        ]
        let side = sides.first { $0.taken > 10 } ?? sides.min { $0.distance < $1.distance }!
        // Clear of the icon and the name next to it, also when the Dock is hidden and covers part of the usable area.
        let depth = max(side.taken, 70) + (side.edge == .maxY ? Self.label.height : Self.label.width)
        edge = side.edge
        switch side.edge {
        case .maxX: point = CGPoint(x: screen.minX + depth, y: pointer.y)
        case .minX: point = CGPoint(x: screen.maxX - depth, y: pointer.y)
        default: point = CGPoint(x: pointer.x, y: screen.minY + depth)
        }
    }
}
