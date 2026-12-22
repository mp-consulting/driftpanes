import Foundation

/// Framing: 4-byte big-endian body length, 1-byte kind, body.
/// Control messages are JSON. Video is binary, to avoid base64 on every frame.
public enum Wire {
    public static let headerSize = 5
    public static let maximumBodySize = 32 * 1024 * 1024

    public enum Kind: UInt8, Sendable { case message = 0, video = 1 }

    public enum WireError: Error, Equatable {
        case malformedHeader
        case unknownKind(UInt8)
        case bodyTooLarge(Int)
        case malformedVideo
    }

    public static func encode(_ packet: Packet) throws -> Data {
        let kind: Kind
        let body: Data
        switch packet {
        case .message(let message):
            kind = .message
            body = try JSONEncoder().encode(message)
        case .video(let frame):
            kind = .video
            var data = Data(capacity: 5 + frame.data.count)
            data.append(bigEndian: frame.windowID)
            data.append(frame.isKeyframe ? 1 : 0)
            data.append(frame.data)
            body = data
        }
        guard body.count <= maximumBodySize else { throw WireError.bodyTooLarge(body.count) }
        var out = Data(capacity: headerSize + body.count)
        out.append(bigEndian: UInt32(body.count))
        out.append(kind.rawValue)
        out.append(body)
        return out
    }

    public static func decodeHeader(_ data: Data) throws -> (kind: Kind, length: Int) {
        guard data.count == headerSize else { throw WireError.malformedHeader }
        let length = Int(data.readUInt32())
        guard length > 0 else { throw WireError.malformedHeader }
        guard length <= maximumBodySize else { throw WireError.bodyTooLarge(length) }
        let raw = data[data.startIndex + 4]
        guard let kind = Kind(rawValue: raw) else { throw WireError.unknownKind(raw) }
        return (kind, length)
    }

    public static func decodeBody(_ body: Data, kind: Kind) throws -> Packet {
        switch kind {
        case .message:
            return .message(try JSONDecoder().decode(Message.self, from: body))
        case .video:
            guard body.count > 5 else { throw WireError.malformedVideo }
            return .video(VideoFrame(
                windowID: body.readUInt32(),
                isKeyframe: body[body.startIndex + 4] == 1,
                data: Data(body.dropFirst(5))
            ))
        }
    }
}

extension Data {
    fileprivate mutating func append(bigEndian value: UInt32) {
        for shift in [24, 16, 8, 0] { append(UInt8(truncatingIfNeeded: value >> UInt32(shift))) }
    }

    fileprivate func readUInt32() -> UInt32 {
        prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
    }
}
