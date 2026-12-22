import Foundation
import ScreenCaptureKit
import CoreAudio
import CoreMedia
import CoreVideo
import QuartzCore

final class FrameCounter: NSObject, SCStreamOutput, SCStreamDelegate {
    let queue = DispatchQueue(label: "capture")
    let audioQueue = DispatchQueue(label: "capture.audio", qos: .userInteractive)
    let encoder: H264Encoder
    private var frames = 0
    private var windowStart = CACurrentMediaTime()
    private var needKey = true
    private var last: CVPixelBuffer?
    private var lastEncode = CACurrentMediaTime()
    private var repeatTimer: DispatchSourceTimer?
    var onStopped: (() -> Void)?
    var onAudio: ((Data) -> Void)?

    init(encoder: H264Encoder) {
        self.encoder = encoder
        super.init()
        // Keep the decoder fed: when the screen is static, re-send the last frame (a tiny P-frame)
        // at least every 30 ms so the tablet's decoder never holds a frame back waiting for the next one.
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.1, repeating: .milliseconds(15))
        t.setEventHandler { [weak self] in
            guard let self, let pb = self.last else { return }
            let now = CACurrentMediaTime()
            if now - self.lastEncode > 0.030 {
                self.lastEncode = now
                self.encoder.encode(pb, pts: CMClockGetTime(CMClockGetHostTimeClock()), forceKey: false)
            }
        }
        t.resume()
        repeatTimer = t
    }

    func stop() {
        queue.async {
            self.repeatTimer?.cancel()
            self.repeatTimer = nil
            self.last = nil
        }
    }

    func requestKeyframe() {
        queue.async {
            self.needKey = true
            if let pb = self.last {
                self.needKey = false
                self.encoder.encode(pb, pts: CMClockGetTime(CMClockGetHostTimeClock()), forceKey: true)
            }
        }
    }

    func stream(_ stream: SCStream,
                didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        if type == .audio {
            if let pcm = pcm16(sampleBuffer) { onAudio?(pcm) }
            return
        }
        guard type == .screen else { return }
        guard let arr = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = arr.first?[.status] as? Int,
              SCFrameStatus(rawValue: raw) == .complete,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        last = pixelBuffer
        let fk = needKey
        needKey = false
        lastEncode = CACurrentMediaTime()
        encoder.encode(pixelBuffer, pts: CMClockGetTime(CMClockGetHostTimeClock()), forceKey: fk)
        frames += 1
        let now = CACurrentMediaTime()
        if now - windowStart >= 1 {
            print("capture fps:", frames)
            frames = 0
            windowStart = now
        }
    }

    /// ScreenCaptureKit delivers 32-bit float; the tablet wants interleaved 16-bit stereo.
    private func pcm16(_ sb: CMSampleBuffer) -> Data? {
        try? sb.withAudioBufferList { list, _ -> Data in
            guard list.count > 0 else { return Data() }
            let first = UnsafeBufferPointer<Float32>(list[0])
            let planar = list.count > 1
            let second = planar ? UnsafeBufferPointer<Float32>(list[1]) : first
            let frames = planar ? min(first.count, second.count) : first.count / 2
            var out = [Int16]()
            out.reserveCapacity(frames * 2)
            for i in 0..<frames {
                let left = planar ? first[i] : first[i * 2]
                let right = planar ? second[i] : first[i * 2 + 1]
                out.append(Int16(max(-1, min(1, left)) * 32767))
                out.append(Int16(max(-1, min(1, right)) * 32767))
            }
            return out.withUnsafeBufferPointer { Data(buffer: $0) }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        print("stream stopped:", error)
        onStopped?()
    }
}

func startCapture(displayID: CGDirectDisplayID,
                  width: Int, height: Int, fps: Int32, bitrate: Int = 5_000_000,
                  audio: Bool = false) async throws -> (SCStream, FrameCounter) {
    let content = try await SCShareableContent.excludingDesktopWindows(
        false, onScreenWindowsOnly: true)
    guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else {
        print("display \(displayID) not found, available:", content.displays.map { $0.displayID })
        throw NSError(domain: "ScreenShare", code: 1)
    }
    let filter = SCContentFilter(display: scDisplay, excludingWindows: [])
    let config = SCStreamConfiguration()
    config.width = width
    config.height = height
    // An interval of exactly 1/fps makes ScreenCaptureKit skip frames that arrive a bit early.
    config.minimumFrameInterval = CMTime(value: 1, timescale: fps > 30 ? fps * 2 : fps)
    config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    config.showsCursor = true
    config.queueDepth = 3
    if audio {
        config.capturesAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        config.excludesCurrentProcessAudio = true
    }

    let encoder = try H264Encoder(width: Int32(width), height: Int32(height),
                                  fps: Int(fps), bitrate: bitrate)
    let counter = FrameCounter(encoder: encoder)
    let stream = SCStream(filter: filter, configuration: config, delegate: counter)
    try stream.addStreamOutput(counter, type: .screen, sampleHandlerQueue: counter.queue)
    if audio {
        try stream.addStreamOutput(counter, type: .audio, sampleHandlerQueue: counter.audioQueue)
    }
    try await stream.startCapture()
    return (stream, counter)
}
