import Foundation

/// The apps that are being opened on another Mac, until their window is here.
public struct OpeningApps: Equatable, Sendable {
    public struct App: Equatable, Sendable, Identifiable {
        public let id: String
        public let name: String
    }

    public private(set) var apps: [App] = []

    /// How long the client waits, a little longer than the agent does.
    public static let patience = Duration.seconds(150)

    /// How long the agent waits for a window. On a busy Mac a big app takes more than a minute to start. One that ran already, or that has
    /// no Dock icon, may never open any.
    public static func patience(wasRunning: Bool, isOrdinary: Bool) -> Duration { .seconds(wasRunning || !isOrdinary ? 30 : 120) }

    public init() {}

    /// Asked for again, it counts as the newest.
    public mutating func start(_ id: String, name: String) {
        stop(id)
        apps.append(App(id: id, name: name))
    }

    public mutating func stop(_ id: String) { apps.removeAll { $0.id == id } }

    /// `hadWindows` is whether that app had windows here before. Returns whether someone was waiting for it.
    @discardableResult
    public mutating func opened(windowOf name: String, hadWindows: Bool) -> Bool {
        let count = apps.count
        if let index = apps.firstIndex(where: { $0.name == name }) {
            apps.remove(at: index)
        } else if !hadWindows, !apps.isEmpty {
            // Some apps call their windows something else. One more window of an app in use is none of those.
            apps.removeFirst()
        }
        return apps.count < count
    }

    /// A window of that app is here, however it came: from a saved place, by a click that led to it, or from the list.
    public mutating func shown(windowOf name: String) { apps.removeAll { $0.name == name } }

    public mutating func failed(_ name: String) { apps.removeAll { $0.name == name } }
}

extension String {
    /// The name of an app without the invisible marks some put around it, such as WhatsApp. The same app has them in one place and not in another.
    public var appName: String {
        let marks = CharacterSet(charactersIn: "\u{200B}\u{200E}\u{200F}\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}\u{FEFF}")
        return trimmingCharacters(in: marks.union(.whitespacesAndNewlines))
    }
}
