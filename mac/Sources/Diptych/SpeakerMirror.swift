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

    func update(on: Bool, gain: Float, delayMs: Double, device: AudioObjectID?) {
        q.async {
            guard on, let device else { self.stop(); return }
            // Also restarts after headphones are plugged in or out, which stops the engine.
            if self.engine?.isRunning != true || device != self.deviceID { self.start(device) }
            self.player?.volume = gain
            self.delay?.delayTime = delayMs / 1000
        }
    }

    /// 16-bit interleaved stereo, the same samples the tablet gets.
    func play(_ pcm: Data) {
        q.async {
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
