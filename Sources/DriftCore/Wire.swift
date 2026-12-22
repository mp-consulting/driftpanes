import Foundation

/// Framing: 4-byte big-endian body length, 1-byte kind, body.
/// Control messages are JSON. Video, sound and file contents are binary, to avoid base64.
public enum Wire {
    public static let headerSize = 5
    /// Window ID, keyframe flag, the width and height of the content (0 for all of the picture), and the frame's number.
    private static let videoHeaderSize = 17
    private static let fileHeaderSize = 8
    public static let maximumBodySize = 32 * 1024 * 1024

    /// 1 was video without numbers, up to version 8. 3 was sound without compression, up to version 5.
    public enum Kind: UInt8, Sendable { case message = 0, video = 5, file = 2, sound = 4 }

    public enum WireError: Error, Equatable {
        case malformedHeader
        case bodyTooLarge(Int)
        case malformedVideo
        case malformedFile
        case malformedSound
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
            var data = Data(capacity: videoHeaderSize + frame.data.count)
            data.append(bigEndian: frame.windowID)
            data.append(frame.isKeyframe ? 1 : 0)
            data.append(bigEndian: frame.content?.width ?? 0)
            data.append(bigEndian: frame.content?.height ?? 0)
            data.append(bigEndian: frame.number)
            data.append(frame.data)
            body = data
        case .file(let chunk):
            kind = .file
            var data = Data(capacity: fileHeaderSize + chunk.data.count)
            data.append(bigEndian: chunk.transferID)
            data.append(bigEndian: chunk.entry)
            data.append(chunk.data)
            body = data
        case .sound(let sound):
            kind = .sound
            var data = Data(capacity: 5 + sound.packet.count)
            data.append(bigEndian: sound.sampleRate)
            data.append(sound.isStart ? 1 : 0)
            data.append(sound.packet)
            body = data
        }
        guard body.count <= maximumBodySize else { throw WireError.bodyTooLarge(body.count) }
        var out = Data(capacity: headerSize + body.count)
        out.append(bigEndian: UInt32(body.count))
        out.append(kind.rawValue)
        out.append(body)
        return out
    }

    /// All that travels for it.
    static func size(of chunk: FileChunk) -> Int { headerSize + fileHeaderSize + chunk.data.count }

    /// `kind` is `nil` when only a newer version knows it.
    public static func decodeHeader(_ data: Data) throws -> (kind: Kind?, length: Int) {
        guard data.count == headerSize else { throw WireError.malformedHeader }
        let length = Int(data.readUInt32())
        guard length > 0 else { throw WireError.malformedHeader }
        guard length <= maximumBodySize else { throw WireError.bodyTooLarge(length) }
        return (Kind(rawValue: data[data.startIndex + 4]), length)
    }

    public static func decodeBody(_ body: Data, kind: Kind) throws -> Packet {
        switch kind {
        case .message:
            return .message(try JSONDecoder().decode(Message.self, from: body))
        case .video:
            guard body.count > videoHeaderSize else { throw WireError.malformedVideo }
            let width = body.dropFirst(5).readUInt32(), height = body.dropFirst(9).readUInt32()
            return .video(VideoFrame(
                windowID: body.readUInt32(),
                isKeyframe: body[body.startIndex + 4] == 1,
                content: width > 0 && height > 0 ? .init(width: width, height: height) : nil,
                data: Data(body.dropFirst(videoHeaderSize)),
                number: body.dropFirst(13).readUInt32()
            ))
        case .file:
            guard body.count > fileHeaderSize else { throw WireError.malformedFile }
            return .file(FileChunk(transferID: body.readUInt32(), entry: body.dropFirst(4).readUInt32(), data: Data(body.dropFirst(fileHeaderSize))))
        case .sound:
            guard body.count > 5, Sound.sampleRates.contains(body.readUInt32()) else { throw WireError.malformedSound }
            return .sound(Sound(sampleRate: body.readUInt32(), isStart: body[body.startIndex + 4] == 1, packet: Data(body.dropFirst(5))))
        }
    }
}

extension Data {
    mutating func append(bigEndian value: UInt32) {
        for shift in [24, 16, 8, 0] { append(UInt8(truncatingIfNeeded: value >> UInt32(shift))) }
    }

    func readUInt32() -> UInt32 {
        prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
    }
}
