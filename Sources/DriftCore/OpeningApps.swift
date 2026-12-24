/// The apps that are being opened on another Mac, until their window is here.
public struct OpeningApps: Equatable, Sendable {
    public struct App: Equatable, Sendable, Identifiable {
        public let id: String
        public let name: String
    }

    public private(set) var apps: [App] = []

    public init() {}

    /// Asked for again, it counts as the newest.
    public mutating func start(_ id: String, name: String) {
        stop(id)
        apps.append(App(id: id, name: name))
    }

    public mutating func stop(_ id: String) { apps.removeAll { $0.id == id } }

    /// `hadWindows` is whether that app had windows here before.
    public mutating func opened(windowOf name: String, hadWindows: Bool) {
        if let index = apps.firstIndex(where: { $0.name == name }) {
            apps.remove(at: index)
        } else if !hadWindows, !apps.isEmpty {
            // Some apps call their windows something else. One more window of an app in use is none of those.
            apps.removeFirst()
        }
    }

    public mutating func failed(_ name: String) { apps.removeAll { $0.name == name } }
}
