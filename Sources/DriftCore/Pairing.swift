import CryptoKit
import Foundation
import Network
import Security

/// What both Macs know. It keys TLS, so a peer without it never gets past the handshake.
///
public struct PeerKey: Sendable, Equatable {
    /// Travels in the open: tells the agent which of its keys is meant.
    let identity: String
    let secret: Data

    /// Of one client. `id` is the one it paired with.
    public init(client id: UUID, secret: Data) {
        identity = "driftpane-client-\(id.uuidString)"
        self.secret = secret
    }

    fileprivate init(identity: String, secret: Data) {
        self.identity = identity
        self.secret = secret
    }

    public static func randomSecret() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    /// For the agent. Any of the keys will do.
    public static func accepting(_ keys: [PeerKey]) -> NWParameters { parameters(keys) }

    /// For the client.
    public func connecting() -> NWParameters { Self.parameters([self]) }

    /// TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256, which has no name in Security.framework. Each connection gets keys of its own,
    /// so whoever records it can't read it later either, even with the `PeerKey`.
    static let fresh: UInt16 = 0xCCAC
    /// Up to version 11, there was only this one. It still works, so that the other side can be updated. Macs that both know `fresh`
    /// use that, and nobody in between can change it, since the handshake is signed with the key.
    static let old = UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256)

    static func parameters(_ keys: [PeerKey], suites: [UInt16] = [fresh, old]) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        for key in keys {
            let secret = key.secret.withUnsafeBytes { DispatchData(bytes: $0) }
            let identity = Data(key.identity.utf8).withUnsafeBytes { DispatchData(bytes: $0) }
            sec_protocol_options_add_pre_shared_key(options, secret as __DispatchData, identity as __DispatchData)
        }
        for suite in suites { sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: suite)!) }
        // Network.framework supports external pre-shared keys with TLS 1.2 only.
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 3
        return NWParameters(tls: tls, tcp: tcp)
    }
}

/// Shown by the agent and typed once into the client, which gets a key of its own in exchange. Then the code changes.
/// 100 random bits: a short PIN could be brute-forced from recorded traffic.
public struct PairingCode: Sendable, Equatable {
    private static let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
    private static let length = 20

    public let value: String

    public static func random() -> PairingCode {
        var generator = SystemRandomNumberGenerator()
        return PairingCode(value: String((0..<length).map { _ in alphabet.randomElement(using: &generator)! }))
    }

    private init(value: String) { self.value = value }

    /// Accepts any case, spaces and dashes.
    public init?(_ text: String) {
        let cleaned = text.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        guard cleaned.count == Self.length, cleaned.allSatisfy(Self.alphabet.contains) else { return nil }
        value = cleaned
    }

    public var formatted: String {
        stride(from: 0, to: value.count, by: 5)
            .map { String(value.dropFirst($0).prefix(5)) }
            .joined(separator: "-")
    }

    public var key: PeerKey {
        let secret = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: Data(value.utf8)),
            salt: Data("driftpane".utf8),
            info: Data("tls-psk-v1".utf8),
            outputByteCount: 32
        )
        return PeerKey(identity: "driftpane-v1", secret: secret.withUnsafeBytes { Data($0) })
    }
}

/// A client the agent knows, with the key that lets it in.
public struct PairedClient: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var secret: Data
    /// It has said that it saved its key.
    public var isConfirmed = false

    public var key: PeerKey { PeerKey(client: id, secret: secret) }

    /// The name comes from the other side and ends up in a menu.
    public init(id: UUID, name: String) {
        self.id = id
        let name = String(name.unicodeScalars.filter { !$0.properties.isDefaultIgnorableCodePoint && $0.properties.generalCategory != .control }.map(Character.init).prefix(60))
        self.name = name.isEmpty ? "Mac" : name
        secret = PeerKey.randomSecret()
    }
}

public enum Service {
    public static let bonjourType = "_driftpane._tcp"
    public static let defaultPort: UInt16 = 47800

    /// A port the agent may listen on. Lower ones are reserved for the system. Empty text means the default.
    public static func listeningPort(from text: String) -> UInt16? {
        let text = text.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return defaultPort }
        return UInt16(text).flatMap { $0 >= 1024 ? $0 : nil }
    }
}

/// Several people can be logged in on one Mac, and each of their agents needs a port.
public enum AgentPorts {
    /// The first one that nobody has, from the default port on.
    public static func free(besides taken: Set<UInt16>) -> UInt16 {
        range.first { !taken.contains($0) } ?? Service.defaultPort
    }

    private static let range = Service.defaultPort..<Service.defaultPort + 100

    /// Where to go when the last of the `tried` ports is in use. `nil` to wait for it, because that's where the clients look. An agent that hasn't had a
    /// port yet (`isSettled`) has no such clients. Another one only leaves if that port belongs to someone else's agent now.
    public static func next(after tried: [UInt16], isSettled: Bool, taken: Set<UInt16>) -> UInt16? {
        guard let port = tried.last, !isSettled || taken.contains(port) else { return nil }
        let next = free(besides: taken.union(tried))
        return tried.contains(next) ? nil : next
    }

    /// The number of an agent that got this port as the next free one: 1 for the first.
    public static func number(for port: UInt16) -> Int { range.contains(port) ? Int(port - range.lowerBound) + 1 : 1 }
}

/// Small owner-only JSON file in Application Support.
public struct SecretFile<Value: Codable> {
    private let url: URL

    public init(name: String, directory: URL = .applicationSupportDirectory) {
        url = directory.appending(path: "Driftpane/\(name).json")
    }

    public func load() -> Value? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }

    public func save(_ value: Value) throws {
        let files = FileManager.default
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
