import AVFoundation
import CoreAudio

/// Plays the captured sound on the Mac's own speakers a little late, so that it lines up
/// with the tablet, which cannot play it any sooner.
final class SpeakerMirror {
    static let shared = SpeakerMirror()
    private let q = DispatchQueue(label: "mirror", qos: .userInteractive)
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var delay: AVAudioUnitDelay?
    private var deviceID = AudioObjectID(0)
    private var pending = 0
    private var channel: Int?           // nil = full stereo, 0 = left only, 1 = right only
    private var tabletMs: Double?       // how late the tablet is heard, smoothed
    private var appliedMs = 120.0       // the speaker delay in use

    /// Copies one channel onto both, so two devices can act as a left and a right speaker.
    static func only(_ channel: Int, of pcm: Data) -> Data {
        var out = pcm
        out.withUnsafeMutableBytes { raw in
            let s = raw.bindMemory(to: Int16.self)
            for i in 0..<(s.count / 2) {
                let value = s[i * 2 + channel]
                s[i * 2] = value
                s[i * 2 + 1] = value
            }
        }
        return out
    }

    /// The tablet says once a second how long its sound takes to be heard.
    func report(tabletLatency ms: Int) {
        q.async { self.tabletMs = self.tabletMs.map { $0 * 0.7 + Double(ms) * 0.3 } ?? Double(ms) }
    }

    var appliedDelayMs: Int? { q.sync { engine == nil ? nil : Int(appliedMs) } }

    func update(on: Bool, gain: Float, trimMs: Double, device: AudioObjectID?, channel: Int?) {
        q.async {
            self.channel = channel
            guard on, let device else { self.stop(); self.tabletMs = nil; return }
            // Also restarts after headphones are plugged in or out, which stops the engine.
            if self.engine?.isRunning != true || device != self.deviceID { self.start(device) }
            self.player?.volume = gain
            // Automatic delay: what the tablet needs, minus what the Mac's speakers need anyway.
            let own = (self.engine?.outputNode.presentationLatency ?? 0) * 1000
            let base = self.tabletMs.map { $0 - own } ?? 120
            let target = min(max(base + trimMs, 0), 500)
            // Small wobbles are ignored, because every change of delay is audible.
            if abs(target - self.appliedMs) > 15 { self.appliedMs = target }
            self.delay?.delayTime = self.appliedMs / 1000
        }
    }

    /// 16-bit interleaved stereo, the same samples the tablet gets.
    func play(_ samples: Data) {
        q.async {
            let pcm = self.channel.map { Self.only($0, of: samples) } ?? samples
            let frames = pcm.count / 4
            guard self.engine?.isRunning == true, let player = self.player, frames > 0,
                  self.pending < 10,      // never fall further behind
                  let buffer = AVAudioPCMBuffer(pcmFormat: self.format,
                                                frameCapacity: AVAudioFrameCount(frames)),
                  let out = buffer.floatChannelData else { return }
            buffer.frameLength = AVAudioFrameCount(frames)
            pcm.withUnsafeBytes { raw in
                let s = raw.bindMemory(to: Int16.self)
                for i in 0..<frames {
                    out[0][i] = Float(s[i * 2]) / 32768
                    out[1][i] = Float(s[i * 2 + 1]) / 32768
                }
            }
            self.pending += 1
            player.scheduleBuffer(buffer, completionHandler: { [weak self] in
                self?.q.async {
                    guard let self else { return }
                    self.pending = max(0, self.pending - 1)
                }
            })
        }
    }

    private func start(_ device: AudioObjectID) {
        stop()
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let delay = AVAudioUnitDelay()
        delay.wetDryMix = 100       // only the delayed signal
        delay.feedback = 0
        delay.lowPassCutoff = 22000
        do {
            try engine.outputNode.auAudioUnit.setDeviceID(device)
            engine.attach(player)
            engine.attach(delay)
            engine.connect(player, to: delay, format: format)
            engine.connect(delay, to: engine.mainMixerNode, format: format)
            try engine.start()
        } catch {
            print("speaker mirror failed:", error)
            return
        }
        player.play()
        self.engine = engine
        self.player = player
        self.delay = delay
        deviceID = device
    }

    private func stop() {
        player?.stop()
        engine?.stop()
        engine = nil
        player = nil
        delay = nil
        pending = 0
    }
}
