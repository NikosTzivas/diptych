import AVFoundation

/// Measures how far behind the tablet is, by listening to both devices with the Mac's microphone.
final class SyncCalibrator {
    /// The speakers are held back this much while measuring, so they are always heard second.
    static let probeDelayMs = 600.0

    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var samples: [Float] = []

    /// Calls back on the main thread with the delay in ms (nil on failure) and a message.
    func run(done: @escaping (Double?, String) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            DispatchQueue.main.async {
                guard granted else { done(nil, "Allow the microphone for Diptych"); return }
                self.record(done)
            }
        }
    }

    private func record(_ done: @escaping (Double?, String) -> Void) {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { done(nil, "No microphone found"); return }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self, let data = buffer.floatChannelData else { return }
            self.lock.lock()
            self.samples.append(contentsOf: UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
            self.lock.unlock()
        }
        do {
            try engine.start()
            try playClicks()
        } catch {
            stop()
            done(nil, "Measurement failed: \(error.localizedDescription)")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
            self.stop()
            self.lock.lock()
            let heard = self.samples
            self.lock.unlock()
            if let result = Self.measure(heard, rate: format.sampleRate) {
                done(result.ms, "Sync measured: \(Int(result.ms)) ms from \(result.count) clicks")
            } else {
                done(nil, "Could not hear both devices: raise the volume and try again")
            }
        }
    }

    private func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    /// Four short 2 kHz clicks, 1.5 s apart, played like any other sound on the Mac.
    private func playClicks() throws {
        let rate = 48_000
        var pcm = [Int16](repeating: 0, count: rate * 7 * 2)
        for click in 0..<4 {
            let start = rate * 7 / 10 + click * rate * 3 / 2
            for i in 0..<(rate / 100) {
                let value = Int16(sin(Double(i) * 2 * .pi * 2000 / Double(rate)) * 26_000)
                pcm[(start + i) * 2] = value
                pcm[(start + i) * 2 + 1] = value
            }
        }
        var wav = Data()
        func text(_ s: String) { wav.append(contentsOf: s.utf8) }
        func u32(_ v: Int) { var x = UInt32(v).littleEndian; wav.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: Int) { var x = UInt16(v).littleEndian; wav.append(Data(bytes: &x, count: 2)) }
        text("RIFF"); u32(36 + pcm.count * 2); text("WAVE")
        text("fmt "); u32(16); u16(1); u16(2); u32(rate); u32(rate * 4); u16(4); u16(16)
        text("data"); u32(pcm.count * 2)
        pcm.withUnsafeBufferPointer { wav.append(Data(buffer: $0)) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("diptych-clicks.wav")
        try wav.write(to: url)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
        p.arguments = [url.path]
        try p.run()
    }

    /// Finds where sounds start, pairs each tablet click with the delayed Mac click after it.
    private static func measure(_ samples: [Float], rate: Double) -> (ms: Double, count: Int)? {
        let level = samples.map { abs($0) }
        guard let peak = level.max(), peak > 0.01 else { return nil }
        let noise = level.sorted()[level.count / 2]
        let threshold = max(noise * 8, peak * 0.1)
        var onsets: [Int] = []
        var i = 0
        while i < level.count {
            if level[i] > threshold {
                onsets.append(i)
                i += Int(rate * 0.12)     // skip the rest of the click and its echo
            } else {
                i += 1
            }
        }
        var delays: [Double] = []
        var k = 0
        while k + 1 < onsets.count {
            let gap = Double(onsets[k + 1] - onsets[k]) / rate * 1000
            if gap > 130 && gap < probeDelayMs - 10 {
                delays.append(probeDelayMs - gap)
                k += 2
            } else {
                k += 1
            }
        }
        delays.sort()
        // At least two clicks must agree, otherwise it was some other noise.
        guard delays.count >= 2 else { return nil }
        let median = delays[delays.count / 2]
        let close = delays.filter { abs($0 - median) < 25 }.count
        return close >= 2 ? (median.rounded(), close) : nil
    }
}
