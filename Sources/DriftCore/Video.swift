import CoreMedia
import Foundation
import VideoToolbox

public struct VideoError: Error, CustomStringConvertible {
    public var operation: String
    public var status: OSStatus
    public var description: String { "\(operation) failed (\(status))" }
}

/// Low-latency HEVC encoder. Not thread-safe: use it from one queue.
/// `output` is called on a VideoToolbox thread, in order.
public final class HEVCEncoder {
    public let width: Int
    public let height: Int
    private let session: VTCompressionSession
    private let output: @Sendable (_ parameterSets: [Data]?, _ frame: Data) -> Void

    public init(width: Int, height: Int,
                output: @escaping @Sendable (_ parameterSets: [Data]?, _ frame: Data) -> Void) throws {
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil, width: Int32(width), height: Int32(height),
            codecType: kCMVideoCodecType_HEVC, encoderSpecification: nil, imageBufferAttributes: nil,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session)
        guard status == noErr, let session else { throw VideoError(operation: "Creating encoder", status: status) }

        // About 0.1 bit per pixel at 60 fps keeps text sharp; the encoder uses far less when little moves.
        let bitrate = max(4_000_000, width * height * 6)
        let properties: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_HEVC_Main_AutoLevel,
            kVTCompressionPropertyKey_ExpectedFrameRate: 60,
            kVTCompressionPropertyKey_AverageBitRate: bitrate,
            // TCP loses nothing, so keyframes are only needed at the start or on request.
            kVTCompressionPropertyKey_MaxKeyFrameInterval: 3600,
        ]
        VTSessionSetProperties(session, propertyDictionary: properties as CFDictionary)

        self.session = session
        self.width = width
        self.height = height
        self.output = output
    }

    deinit { VTCompressionSessionInvalidate(session) }

    public func encode(_ buffer: CVPixelBuffer, at time: CMTime, forceKeyframe: Bool) throws {
        let options = forceKeyframe ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let status = VTCompressionSessionEncodeFrame(
            session, imageBuffer: buffer, presentationTimeStamp: time, duration: .invalid,
            frameProperties: options, infoFlagsOut: nil
        ) { [output] status, _, sample in
            guard status == noErr, let sample, let data = try? sample.dataBuffer?.dataBytes() else { return }
            output(sample.isKeyframe ? sample.formatDescription?.hevcParameterSets : nil, data)
        }
        guard status == noErr else { throw VideoError(operation: "Encoding frame", status: status) }
    }

    public func finish() {
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
    }
}

/// Rebuilds sample buffers that `AVSampleBufferDisplayLayer` can decode and show.
public struct SampleBuilder {
    public private(set) var format: CMVideoFormatDescription?

    public init() {}

    public mutating func setParameterSets(_ sets: [Data]) throws {
        let arrays = sets.map { [UInt8]($0) }
        let storage = arrays.map { array in
            let pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: max(array.count, 1))
            pointer.initialize(from: array, count: array.count)
            return pointer
        }
        defer { storage.forEach { $0.deallocate() } }
        var result: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
            allocator: nil, parameterSetCount: arrays.count,
            parameterSetPointers: storage.map { UnsafePointer($0) }, parameterSetSizes: arrays.map(\.count),
            nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &result)
        guard status == noErr else { throw VideoError(operation: "Reading video format", status: status) }
        format = result
    }

    public func sample(from data: Data) throws -> CMSampleBuffer {
        guard let format else { throw VideoError(operation: "Decoding before format", status: -1) }
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: data.count, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: data.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard status == noErr, let block else { throw VideoError(operation: "Allocating frame", status: status) }
        status = data.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count)
        }
        guard status == noErr else { throw VideoError(operation: "Copying frame", status: status) }

        var sample: CMSampleBuffer?
        var size = data.count
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        status = CMSampleBufferCreateReady(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw VideoError(operation: "Creating sample", status: status) }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        return sample
    }
}

extension CMSampleBuffer {
    fileprivate var isKeyframe: Bool {
        let attachments = CMSampleBufferGetSampleAttachmentsArray(self, createIfNecessary: false) as? [[CFString: Any]]
        return attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true
    }
}

extension CMFormatDescription {
    fileprivate var hevcParameterSets: [Data] {
        var count = 0
        CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
            self, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
            parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
        return (0..<count).compactMap { index in
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            let status = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                self, parameterSetIndex: index, parameterSetPointerOut: &pointer, parameterSetSizeOut: &size,
                parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
            guard status == noErr, let pointer else { return nil }
            return Data(bytes: pointer, count: size)
        }
    }
}
