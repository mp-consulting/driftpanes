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
        let encoder = try HEVCEncoder(width: width, height: height) { sets, _, frame in
            encoded.withLock { $0.append((sets, frame)) }
        }
        try encoder.encode(buffer, at: CMTime(value: 0, timescale: 60), forceKeyframe: true)
        try encoder.encode(buffer, at: CMTime(value: 1, timescale: 60), forceKeyframe: false)
        encoder.finish()

        let frames = encoded.withLock { $0 }
        try #require(frames.count == 2)
        #expect(frames[1].sets == nil)

        let decoder = HEVCDecoder()
        try decoder.setParameterSets(try #require(frames[0].sets))
        #expect(decoder.dimensions?.width == 640)
        for frame in frames {
            let gray = OSAllocatedUnfairLock<Int?>(initialState: nil)
            try decoder.decode(frame.frame) { picture in
                guard let image = picture?.buffer, picture?.surface != nil else { return }
                CVPixelBufferLockBaseAddress(image, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
                let offset = CVPixelBufferGetBytesPerRow(image) * 240 + 320 * 4
                let value = Int(CVPixelBufferGetBaseAddress(image)!.load(fromByteOffset: offset, as: UInt8.self))
                gray.withLock { $0 = value }
            }
            decoder.finish()
            // 180 in video, where black is 16 and white 235.
            let value = try #require(gray.withLock { $0 })
            #expect(abs(value - 191) <= 4)
        }
    }
}
