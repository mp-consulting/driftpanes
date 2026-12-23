import CoreGraphics

/// Pictures of one width but their own heights, in columns. Each column is filled before the next, so windows that belong together, which
/// follow each other in the list, stay close.
public enum Masonry {
    public static func places(heights: [CGFloat], width: CGFloat, in available: CGFloat, spacing: CGFloat) -> (origins: [CGPoint], size: CGSize) {
        guard !heights.isEmpty else { return ([], .zero) }
        // An endless width, as SwiftUI may offer, is for one row.
        let fitting = available.isFinite ? Int(max(1, min((available + spacing) / (width + spacing), CGFloat(heights.count)))) : heights.count
        // As low as possible: a little higher each time, until there are enough columns. Lower than their average is never possible.
        let total = heights.reduce(0, +) + CGFloat(heights.count - fitting) * spacing
        // A hair less, so that rounding doesn't put it above the answer.
        var limit = max(heights.max() ?? 0, total / CGFloat(fitting) - 0.01)
        while true {
            var origins: [CGPoint] = [], column = 0, bottom: CGFloat = 0, tallest: CGFloat = 0, next = CGFloat.infinity
            for (index, height) in heights.enumerated() {
                if index > 0 {
                    let isTooHigh = bottom + spacing + height > limit
                    if isTooHigh { next = min(next, bottom + spacing + height) }
                    // No column stays empty while there are windows for it.
                    if isTooHigh || heights.count - index < fitting - column {
                        column += 1
                        bottom = 0
                    } else {
                        bottom += spacing
                    }
                }
                origins.append(CGPoint(x: CGFloat(column) * (width + spacing), y: bottom))
                bottom += height
                tallest = max(tallest, bottom)
            }
            if column < fitting || !next.isFinite { return (origins, CGSize(width: CGFloat(column + 1) * (width + spacing) - spacing, height: tallest)) }
            limit = next
        }
    }

    /// Height for every point of width. Limited, so that a very narrow window doesn't take up the whole list.
    public static func ratio(of size: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return ThumbnailSize.ratio }
        return min(max(size.height / size.width, 0.25), 1.6)
    }
}
