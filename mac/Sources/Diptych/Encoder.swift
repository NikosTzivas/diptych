import Foundation
import VideoToolbox
import CoreMedia
import QuartzCore

final class H264Encoder {
    private var session: VTCompressionSession?
    private var bytes = 0
    private var frames = 0
    private var windowStart = CACurrentMediaTime()
    var onPacket: ((Data, Bool) -> Void)?

    init(width: Int32, height: Int32, fps: Int, bitrate: Int) throws {
        var s: VTCompressionSession?
        let st = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault, width: width, height: height,
            codecType: kCMVideoCodecType_H264, encoderSpecification: nil,
            imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        guard st == noErr, let s else { throw NSError(domain: "VT", code: Int(st)) }
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Baseline_AutoLevel)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_DataRateLimits, value: [bitrate / 8 * 3 / 2, 1] as CFArray)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: fps as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: (fps * 2) as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, value: kCFBooleanTrue)
        VTCompressionSessionPrepareToEncodeFrames(s)
        session = s
    }

    deinit {
        if let session { VTCompressionSessionInvalidate(session) }
    }

    func encode(_ pixelBuffer: CVPixelBuffer, pts: CMTime, forceKey: Bool = false) {
        guard let session else { return }
        VTCompressionSessionEncodeFrame(
            session, imageBuffer: pixelBuffer, presentationTimeStamp: pts,
            duration: .invalid, frameProperties: forceKey ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil, infoFlagsOut: nil
        ) { [weak self] status, _, sb in
            guard status == noErr, let sb else { return }
            self?.handle(sb)
        }
    }

    private func handle(_ sb: CMSampleBuffer) {
        guard let block = CMSampleBufferGetDataBuffer(sb) else { return }
        var isKey = true
        if let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]],
           let first = arr.first, (first[kCMSampleAttachmentKey_NotSync] as? Bool) == true {
            isKey = false
        }
        let start: [UInt8] = [0, 0, 0, 1]
        var out = Data()
        if isKey, let fd = CMSampleBufferGetFormatDescription(sb) {
            for i in 0..<2 {
                var ptr: UnsafePointer<UInt8>?
                var size = 0
                CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    fd, parameterSetIndex: i, parameterSetPointerOut: &ptr,
                    parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                if let ptr { out.append(contentsOf: start); out.append(ptr, count: size) }
            }
        }
        var length = 0
        var base: UnsafeMutablePointer<Int8>?
        CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil,
                                    totalLengthOut: &length, dataPointerOut: &base)
        guard let base else { return }
        var offset = 0
        while offset + 4 <= length {
            var n: UInt32 = 0
            memcpy(&n, base + offset, 4)
            let nalLen = Int(UInt32(bigEndian: n))
            offset += 4
            guard offset + nalLen <= length else { break }
            out.append(contentsOf: start)
            out.append(Data(bytes: base + offset, count: nalLen))
            offset += nalLen
        }
        bytes += out.count
        frames += 1
        let now = CACurrentMediaTime()
        if now - windowStart >= 1 {
            let mbps = Double(bytes) * 8 / (now - windowStart) / 1_000_000
            print(String(format: "encode: %d fps, %.1f Mbps", frames, mbps))
            bytes = 0; frames = 0; windowStart = now
        }
        onPacket?(out, isKey)
    }
}
