import CoreGraphics
import CoreText
import Foundation

/// Tells apart names that only differ in their emoji, which text recognition doesn't read: it looks for each one in the picture.
enum EmojiMatch {
    static func emoji(in name: String) -> [Character] {
        name.filter { character in character.unicodeScalars.contains { !$0.isASCII && $0.properties.isEmoji } }.map(\.self)
    }

    private static let lineHeight: CGFloat = 28

    /// Whose name is written in `box`, in pixels from the top left. `nil` unless it's clear.
    static func name(at box: CGRect, in image: CGImage, among names: [String]) -> String? {
        // The box may leave out the emoji.
        let area = box.insetBy(dx: -2.6 * box.height, dy: -0.5 * box.height).integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        // Always about the same size, so that it takes the same time.
        let factor = lineHeight / max(box.height, 1)
        guard let part = image.cropping(to: area).flatMap({ Pixels($0, factor: factor) }) else { return nil }
        var scores: [Character: Float] = [:]
        for emoji in Set(names.flatMap(emoji)) { scores[emoji] = score(of: emoji, height: lineHeight, in: part) }
        let ranked = names.compactMap { name in emoji(in: name).compactMap { scores[$0] }.min().map { (name: name, score: $0) } }.sorted { $0.score > $1.score }
        guard let best = ranked.first else { return nil }
        if best.score >= 0.7, best.score - (ranked.dropFirst().first?.score ?? 0) >= 0.15 { return best.name }
        let plain = names.filter { emoji(in: $0).isEmpty }
        // Some, like a heart, may be drawn as plain characters, which look nothing like the picture searched for.
        let isColored = names.flatMap(emoji).allSatisfy { $0.unicodeScalars.contains { $0.properties.isEmojiPresentation || $0.value == 0xFE0F } }
        return best.score < 0.4 && plain.count == 1 && isColored ? plain[0] : nil
    }

    /// The best likeness anywhere in the picture, up to 1. The size is only roughly known.
    private static func score(of emoji: Character, height: CGFloat, in picture: Pixels) -> Float {
        var best = (score: Float(0), size: CGFloat(0), x: 0, y: 0)
        func look(size: CGFloat, xs: some Sequence<Int>, ys: some Sequence<Int>, step: Int) {
            guard let template = Template(emoji, size: size, step: step) else { return }
            for y in ys where y >= 0 && y + template.height <= picture.height {
                for x in xs where x >= 0 && x + template.width <= picture.width {
                    let score = template.likeness(to: picture, x: x, y: y)
                    if score > best.score { best = (score, size, x, y) }
                }
            }
        }
        for factor in stride(from: 0.6, through: 1.35, by: 0.15) {
            look(size: height * factor, xs: stride(from: 0, to: picture.width, by: 2), ys: stride(from: 0, to: picture.height, by: 2), step: 4)
        }
        guard best.size > 0 else { return 0 }
        let rough = best
        best.score = 0
        for factor in stride(from: 0.9, through: 1.1, by: 0.04) { look(size: rough.size * factor, xs: rough.x - 2...rough.x + 2, ys: rough.y - 2...rough.y + 2, step: 2) }
        return best.score
    }

    private struct Pixels {
        let width, height: Int
        let bytes: [UInt8]

        init?(_ image: CGImage, factor: CGFloat) {
            let width = Int((CGFloat(image.width) * factor).rounded()), height = Int((CGFloat(image.height) * factor).rounded())
            guard (1...4000).contains(width), (1...400).contains(height) else { return nil }
            (self.width, self.height) = (width, height)
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            guard Self.draw(into: &bytes, width: width, height: height, {
                $0.interpolationQuality = .high
                $0.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }) else { return nil }
            self.bytes = bytes
        }

        static func draw(into bytes: inout [UInt8], width: Int, height: Int, _ body: (CGContext) -> Void) -> Bool {
            bytes.withUnsafeMutableBytes { buffer in
                guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                body(context)
                return true
            }
        }
    }

    /// An emoji's solid pixels, without the mean and at length 1, so that light and contrast don't matter.
    private struct Template {
        let width, height: Int
        private var points: [(x: Int, y: Int)] = []
        private var values: [Float] = []

        init?(_ emoji: Character, size: CGFloat, step: Int) {
            let font = CTFontCreateWithName("AppleColorEmoji" as CFString, size, nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(emoji), attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
            var ascent: CGFloat = 0, descent: CGFloat = 0
            let length = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            (width, height) = (Int(length.rounded(.up)), Int((ascent + descent).rounded(.up)))
            guard width > 3, height > 3, width < 1000, height < 1000 else { return nil }
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            guard Pixels.draw(into: &bytes, width: width, height: height, { context in
                context.textPosition = CGPoint(x: 0, y: descent)
                CTLineDraw(line, context)
            }) else { return nil }
            for y in stride(from: 0, to: height, by: step) {
                for x in stride(from: 0, to: width, by: step) where bytes[(y * width + x) * 4 + 3] > 240 {
                    points.append((x, y))
                    for channel in 0..<3 { values.append(Float(bytes[(y * width + x) * 4 + channel])) }
                }
            }
            guard points.count >= 8 else { return nil }
            let mean = values.reduce(0, +) / Float(values.count)
            let norm = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }.squareRoot()
            guard norm > 0 else { return nil }
            values = values.map { ($0 - mean) / norm }
        }

        func likeness(to picture: Pixels, x: Int, y: Int) -> Float {
            var sum: Float = 0, squares: Float = 0, product: Float = 0
            let start = (y * picture.width + x) * 4, line = picture.width * 4
            picture.bytes.withUnsafeBufferPointer { bytes in
                values.withUnsafeBufferPointer { values in
                    points.withUnsafeBufferPointer { points in
                        var index = 0
                        while index < points.count {
                            let place = start + points[index].y * line + points[index].x * 4
                            let red = Float(bytes[place]), green = Float(bytes[place + 1]), blue = Float(bytes[place + 2])
                            sum += red + green + blue
                            squares += red * red + green * green + blue * blue
                            product += red * values[index * 3] + green * values[index * 3 + 1] + blue * values[index * 3 + 2]
                            index += 1
                        }
                    }
                }
            }
            let spread = squares - sum * sum / Float(values.count)
            return spread > 1 ? product / spread.squareRoot() : 0
        }
    }
}
