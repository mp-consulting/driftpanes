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
        /// Told by the picture, where the text fits several.
        public var user: String?
        /// Read twice, as two people's names.
        var isContradictory = false

        public init(text: String, center: CGPoint, user: String? = nil) { (self.text, self.center, self.user) = (text, center, user) }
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
        let (found, unclear, _) = people(on: labels, among: Set(users + [user]))
        guard let target = found[user] else {
            // Never if it could be someone else: the password follows.
            if found.isEmpty || unclear > 0 { return .wake }
            return found.count > 1 ? .noSuchUser : .goBack
        }
        if found.count + unclear > 1 { return .choose(target) }
        // The name at the password field is in the middle. Elsewhere it's something else, such as a notification from someone called that.
        return abs(target.x - 0.5) < 0.015 ? .type : .wake
    }

    /// Whether there is a name that could be this user's or someone else's.
    public static func isUnclear(_ user: String, among users: [String], seeing labels: [Label]) -> Bool {
        let names = Set(users + [user])
        return people(on: labels, among: names).doubled.contains(user)
            || labels.contains { $0.isContradictory || $0.user == nil && owner(of: $0.text, among: names) == nil && owners(of: $0.text, among: names).contains(user) }
    }

    /// Who is where, and how many names can't be told. Nobody is there twice: one of the two is someone else, misread.
    private static func people(on labels: [Label], among names: Set<String>) -> (found: [String: CGPoint], unclear: Int, doubled: Set<String>) {
        var places: [String: [CGPoint]] = [:], unclear = 0
        for label in labels {
            if !label.isContradictory, let owner = label.user ?? owner(of: label.text, among: names) {
                places[owner, default: []].append(label.center)
            } else if !owners(of: label.text, among: names).isEmpty {
                unclear += 1
            }
        }
        let doubled = places.filter { $0.value.count > 1 }
        return (places.filter { $0.value.count == 1 }.mapValues { $0[0] }, unclear + doubled.values.reduce(0) { $0 + $1.count }, Set(doubled.keys))
    }

    /// Whether it shows anyone's name.
    static func hasNames(_ labels: [Label], among users: [String]) -> Bool {
        labels.contains { $0.isContradictory || $0.user != nil || !owners(of: $0.text, among: Set(users)).isEmpty }
    }

    private static func owner(of text: String, among names: Set<String>) -> String? {
        let same = names.filter { plain($0) == plain(text) && !plain(text).isEmpty }
        let owners = same.isEmpty ? Set(owners(of: text, among: names)) : same
        return owners.count == 1 ? owners.first : nil
    }

    private static func owners(of text: String, among names: Set<String>) -> [String] {
        let owners = names.filter { plain($0) == plain(text) && !plain(text).isEmpty || resembles(text, $0) }
        return Array(owners.isEmpty ? names.filter { isMisread(text, $0) } : owners)
    }

    /// One letter wrong, missing or too many, in a name long enough to be told by the rest.
    private static func isMisread(_ text: String, _ name: String) -> Bool {
        let text = Array(plain(text)), name = Array(plain(name))
        guard name.count >= 8, abs(text.count - name.count) <= 1 else { return false }
        let start = zip(text, name).prefix { $0 == $1 }.count
        let end = zip(text.reversed(), name.reversed()).prefix { $0 == $1 }.count
        return start + end >= max(text.count, name.count) - 1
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

    /// Where the names are, from 0 to 1. On a wide screen they are tiny in all of that, and text recognition misses them. So it also
    /// gets the middle, in pieces that are as big on every screen.
    private static func parts(of size: CGSize) -> [CGRect] {
        let width = min(0.4, 0.45 * size.height / size.width)
        return [CGRect(x: 0.3, y: 0.35, width: 0.4, height: 0.65)]
            + [0.35, 0.55, 0.75].map { CGRect(x: 0.5 - width / 2, y: $0, width: width, height: 0.25) }
    }

    /// Text recognition blocks its thread, and waits for Swift's own threads meanwhile. Those are as few as the processor's cores: with all of
    /// them blocked here, it would never end.
    private static let queue = DispatchQueue(label: "com.mpconsulting.driftpanes.lock-screen", qos: .userInitiated)

    public static func read(_ image: CGImage, users: [String] = []) async -> [Label] {
        await withCheckedContinuation { done in queue.async { done.resume(returning: labels(in: image, users: users)) } }
    }

    private static func labels(in image: CGImage, users: [String]) -> [Label] {
        let size = CGSize(width: image.width, height: image.height), names = Set(users)
        var labels: [Label] = []
        for label in parts(of: size).flatMap({ read($0, of: image, among: names) }) {
            // The same name again, from another piece.
            guard let index = labels.firstIndex(where: { abs($0.center.x - label.center.x) * size.width < 0.03 * size.height && abs($0.center.y - label.center.y) < 0.008 }) else {
                labels.append(label)
                continue
            }
            let old = labels[index]
            if owners(of: old.text, among: names).isEmpty || old.user == nil && label.user != nil { labels[index] = label }
            if let first = old.user ?? owner(of: old.text, among: names), let second = label.user ?? owner(of: label.text, among: names), first != second { labels[index].isContradictory = true }
            labels[index].isContradictory = labels[index].isContradictory || old.isContradictory
        }
        // Nobody is there twice.
        let told = Dictionary(grouping: labels.compactMap(\.user)) { $0 }
        for index in labels.indices where labels[index].user.map({ told[$0]!.count > 1 }) == true { labels[index].user = nil }
        return labels
    }

    private static func read(_ part: CGRect, of image: CGImage, among names: Set<String>) -> [Label] {
        let area = CGRect(x: part.minX * CGFloat(image.width), y: part.minY * CGFloat(image.height), width: part.width * CGFloat(image.width), height: part.height * CGFloat(image.height))
        guard let cropped = image.cropping(to: area) else { return [] }
        // Enlarged, because the names are small and the wallpaper behind them moves.
        let factor = max(1, min(4, (2600 / CGFloat(cropped.width)).rounded()))
        guard let context = CGContext(data: nil, width: cropped.width * Int(factor), height: cropped.height * Int(factor), bitsPerComponent: 8, bytesPerRow: 0,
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
            guard let text = result.topCandidates(1).first?.string else { return nil }
            let box = result.boundingBox
            var label = Label(text: text, center: CGPoint(x: part.minX + box.midX * part.width, y: part.minY + (1 - box.midY) * part.height))
            let owners = owners(of: text, among: names)
            if owners.count > 1 {
                label.user = EmojiMatch.name(at: CGRect(x: box.minX * Double(large.width), y: (1 - box.maxY) * Double(large.height),
                                                        width: box.width * Double(large.width), height: box.height * Double(large.height)), in: large, among: owners)
            }
            return label
        }
    }
}
