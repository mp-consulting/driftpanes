import CoreGraphics
import Foundation
import Vision

/// Finds its way around the lock screen by the names on it. There is no other way to tell its stages apart: a picture
/// only, a list of users, or one user with the password field.
public enum LockScreen {
    public struct Label: Sendable, Equatable {
        public var text: String
        /// From 0 to 1, from the top left.
        public var center: CGPoint

        public init(text: String, center: CGPoint) { (self.text, self.center) = (text, center) }
    }

    public enum Step: Sendable, Equatable {
        /// Click beside everything.
        case wake
        case choose(CGPoint)
        case type
        /// Another user's password field.
        case goBack
        case noSuchUser
    }

    /// `users` are the names of everyone with an account.
    public static func step(toUnlock user: String, among users: [String], seeing labels: [Label]) -> Step {
        // The time and the menu bar are at the top.
        let labels = labels.filter { $0.center.y > 0.35 }
        let names = Set(users + [user])
        let found = names.compactMap { name in
            let label = labels.first { plain($0.text) == plain(name) && !plain(name).isEmpty }
                // Never if it could be someone else: the password follows.
                ?? labels.first { label in resembles(label.text, name) && !names.contains { $0 != name && (plain($0) == plain(label.text) || resembles(label.text, $0)) } }
            return label.map { (name, $0.center) }
        }
        guard !found.isEmpty else { return .wake }
        guard let target = found.first(where: { $0.0 == user }) else { return found.count > 1 ? .noSuchUser : .goBack }
        return found.count > 1 ? .choose(target.1) : .type
    }

    private static func plain(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).filter(\.isLetter)
    }

    /// An emoji in a name is read as a letter or two, or not at all.
    private static func resembles(_ text: String, _ name: String) -> Bool {
        let parts = name.split(omittingEmptySubsequences: false) { character in
            character.unicodeScalars.contains { !$0.isASCII && $0.properties.isEmoji }
        }.map { plain(String($0)) }
        guard parts.count > 1, !plain(name).isEmpty else { return false }
        return plain(text).range(of: "^" + parts.joined(separator: "\\p{L}{0,2}") + "$", options: .regularExpression) != nil
    }

    /// Where the names are, from 0 to 1.
    private static let part = CGRect(x: 0.3, y: 0.35, width: 0.4, height: 0.65)

    public static func read(_ image: CGImage) -> [Label] {
        let size = CGSize(width: image.width, height: image.height)
        guard let cropped = image.cropping(to: CGRect(x: part.minX * size.width, y: part.minY * size.height, width: part.width * size.width, height: part.height * size.height)),
              // Enlarged, because the names are small and the wallpaper behind them moves.
              let context = CGContext(data: nil, width: cropped.width * 2, height: cropped.height * 2, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return [] }
        context.interpolationQuality = .high
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        guard let large = context.makeImage() else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        // Names aren't words.
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.005
        try? VNImageRequestHandler(cgImage: large).perform([request])
        return (request.results ?? []).compactMap { result in
            result.topCandidates(1).first.map {
                Label(text: $0.string, center: CGPoint(x: part.minX + result.boundingBox.midX * part.width, y: part.minY + (1 - result.boundingBox.midY) * part.height))
            }
        }
    }
}
