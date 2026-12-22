import CoreMedia
import Foundation
import os
import Testing
import VideoToolbox
@testable import DriftCore

struct VideoTests {
    @Test func encodedFramesDecodeToTheSamePicture() throws {
        let width = 640, height = 480
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        let buffer = try #require(made)
        CVPixelBufferLockBaseAddress(buffer, [])
        for (plane, value) in [(0, Int32(180)), (1, Int32(128))] {
            memset(CVPixelBufferGetBaseAddressOfPlane(buffer, plane), value,
                   CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])

        let encoded = OSAllocatedUnfairLock(initialState: [(sets: [Data]?, frame: Data)]())
        let encoder = try HEVCEncoder(width: width, height: height) { sets, frame in
            encoded.withLock { $0.append((sets, frame)) }
        }
        try encoder.encode(buffer, at: CMTime(value: 0, timescale: 60), forceKeyframe: true)
        try encoder.encode(buffer, at: CMTime(value: 1, timescale: 60), forceKeyframe: false)
        encoder.finish()

        let frames = encoded.withLock { $0 }
        try #require(frames.count == 2)
        #expect(frames[1].sets == nil)

        var builder = SampleBuilder()
        try builder.setParameterSets(try #require(frames[0].sets))
        let format = try #require(builder.format)
        var session: VTDecompressionSession?
        VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
                                     imageBufferAttributes: [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange] as CFDictionary,
                                     outputCallback: nil, decompressionSessionOut: &session)
        let decoder = try #require(session)
        for frame in frames {
            let luma = OSAllocatedUnfairLock<Int?>(initialState: nil)
            VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: try builder.sample(from: frame.frame), flags: [], infoFlagsOut: nil) { _, _, image, _, _ in
                guard let image else { return }
                CVPixelBufferLockBaseAddress(image, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
                let base = CVPixelBufferGetBaseAddressOfPlane(image, 0)!
                let offset = CVPixelBufferGetBytesPerRowOfPlane(image, 0) * 240 + 320
                let value = Int(base.load(fromByteOffset: offset, as: UInt8.self))
                luma.withLock { $0 = value }
            }
            VTDecompressionSessionWaitForAsynchronousFrames(decoder)
            let value = try #require(luma.withLock { $0 })
            #expect(abs(value - 180) <= 3)
        }
    }
}
