/// How much of the network the windows may use. Named after the choice in macOS's own Screen Sharing.
public enum StreamQuality: String, Codable, Sendable, CaseIterable {
    case standard, highPerformance

    public var framesPerSecond: Int { self == .standard ? 30 : 60 }

    /// On average, in bits per second. The encoder uses far less when little moves.
    public func bitrate(width: Int, height: Int) -> Int {
        let pixels = width * height
        return self == .standard ? min(max(1_500_000, pixels * 2), 8_000_000) : max(6_000_000, pixels * 10)
    }

    /// With more bytes than this under way the link is behind, so new frames wait. Everything else, sound and clicks' results
    /// included, arrives after what is already under way.
    public var backlogLimit: Int { self == .standard ? 128 * 1024 : 512 * 1024 }
}

/// The other limits on what may be under way. Pictures of windows come before files, and sound before pictures.
public enum Backlog {
    /// Files, icons and thumbnails.
    public static let background = 64 * 1024
    /// Video alone stays well below this. With more under way the connection hangs, and sound would only arrive much too late.
    public static let sound = 1024 * 1024
    /// The client sends no video, only files, and what is said shouldn't arrive long after.
    public static let microphone = 128 * 1024
}
