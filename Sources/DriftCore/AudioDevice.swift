/// A sound device, as far as it matters for finding one that plays into its own input.
public struct AudioDevice: Sendable, Equatable {
    /// Core Audio's, which is a different one after a restart.
    public var id: UInt32
    public var name: String
    public var isVirtual: Bool
    public var hasInput: Bool
    public var hasOutput: Bool

    public init(id: UInt32, name: String, isVirtual: Bool, hasInput: Bool, hasOutput: Bool) {
        self.id = id
        self.name = name
        self.isVirtual = isVirtual
        self.hasInput = hasInput
        self.hasOutput = hasOutput
    }

    /// The best ones first. Virtual devices with other names are left alone: Zoom and Teams have some of their own, for sharing sound.
    private static let loopbacks = ["BlackHole 2ch", "BlackHole", "Loopback Audio", "Soundflower", "VB-Cable"]

    /// The one to play a microphone into, so that apps can record it.
    public static func loopback(in devices: [AudioDevice]) -> AudioDevice? {
        let usable = devices.filter { $0.isVirtual && $0.hasInput && $0.hasOutput }
        return loopbacks.lazy.compactMap { name in usable.first { $0.name.lowercased().hasPrefix(name.lowercased()) } }.first
    }
}

/// Which microphone to record from while it's on.
public enum MicrophoneChoice: Equatable, Sendable {
    case stay, change, stop

    /// `standard` is the system's input now, `before` as of the last look. An unplugged microphone ends it, although macOS goes on to another:
    /// nobody expects the one in the lid to listen then. The two news may not come at once, so a change has to be seen twice.
    public static func next(used: String, isConnected: Bool, standard: String?, before: String?) -> Self {
        guard isConnected, let standard else { return .stop }
        return standard != used && standard == before ? .change : .stay
    }
}
