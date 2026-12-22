import CryptoKit
import Foundation
import Network
import Security

/// A shared secret shown by the agent and typed once into the client.
/// It keys TLS, so a peer without it never gets past the handshake.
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

    public func networkParameters() -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let key = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: Data(value.utf8)),
            salt: Data("driftpane".utf8),
            info: Data("tls-psk-v1".utf8),
            outputByteCount: 32
        )
        let keyData = key.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data("driftpane-v1".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        let options = tls.securityProtocolOptions
        sec_protocol_options_add_pre_shared_key(options, keyData as __DispatchData, identity as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(
            options, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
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
