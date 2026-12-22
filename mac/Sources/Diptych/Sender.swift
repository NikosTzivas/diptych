import Foundation
import Network
import CryptoKit

/// One second of numbers from both ends of the link.
struct LinkStats {
    var sentFPS = 0.0
    var mbps = 0.0
    var received = 0
    var decoded = 0
    var dropped = 0
    var latency = 0
    var latencyMax = 0
}

/// TCP client: 4-byte big-endian length + one Annex B H.264 frame.
final class Sender {
    private let endpoint: NWEndpoint
    private let pin: String?            // nil over USB; Wi-Fi proves both ends know it
    private var nonceTablet = ""
    private var nonceMac = ""
    private var proofSent = false
    private let q = DispatchQueue(label: "sender")
    private var conn: NWConnection?
    private var ready = false
    private var stopped = false
    private var inflight = 0
    private var dropped = false
    var onReady: (() -> Void)?
    var onStatus: ((String) -> Void)?
    var onStats: ((LinkStats) -> Void)?
    var onSize: ((Int, Int) -> Void)?
    var onInput: ((RemoteInput) -> Void)?
    private var asleep = false
    private var audioGain: Float = 0    // 0 = the Mac plays its sound elsewhere
    private var audioInflight = 0
    private var lastGain: Float = 0     // the gain the previous sound packet ended on
    private var audioChannel: Int?
    private var incoming = ""
    private var sentFrames = 0
    private var sentBytes = 0
    private var windowStart = Date()

    init(endpoint: NWEndpoint, pin: String?) {
        self.endpoint = endpoint
        self.pin = pin
    }

    /// Drops any current connection and connects again, so the tablet starts a new decoder.
    func connectFresh() {
        q.async {
            guard !self.stopped else { return }
            self.ready = false
            self.conn?.cancel()
            self.conn = nil
            self.connect()
        }
    }

    /// Tells the tablet to blank its screen. Repeated after a reconnect while still asleep.
    func setAsleep(_ value: Bool) {
        q.async {
            self.asleep = value
            if value { self.sendSleep() }
        }
    }

    private func sendSleep() {
        guard ready, let c = conn else { return }
        c.send(content: Data([0, 0, 0, 2, 0x43, 0x30]), completion: .contentProcessed { _ in })
    }

    func stop() {
        q.async {
            self.stopped = true
            self.ready = false
            self.conn?.cancel()
            self.conn = nil
        }
    }

    private func connect() {
        guard !stopped, conn == nil else { return }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let c = NWConnection(to: endpoint, using: NWParameters(tls: nil, tcp: tcp))
        conn = c
        c.stateUpdateHandler = { [weak self] state in
            guard let self, c === self.conn else { return }
            switch state {
            case .ready:
                self.ready = false
                self.proofSent = false
                self.incoming = ""
                self.watch(c)
                if self.pin == nil {
                    self.open()
                } else {
                    self.q.asyncAfter(deadline: .now() + 5) {
                        if c === self.conn && !self.ready { self.retry(c) }
                    }
                }
            case .failed, .waiting:
                self.retry(c)
            default:
                break
            }
        }
        c.start(queue: q)
    }

    /// The link is usable: over USB at once, over Wi-Fi after the PIN check.
    private func open() {
        ready = true
        inflight = 0
        audioInflight = 0
        dropped = false
        sentFrames = 0
        sentBytes = 0
        windowStart = Date()
        onStatus?("Connected")
        if asleep { sendSleep() } else { onReady?() }
    }

    private func proof(_ text: String) -> String {
        let key = SymmetricKey(data: Data((pin ?? "").utf8))
        return HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: key)
            .map { String(format: "%02x", $0) }.joined()
    }

    /// "A <nonce>" from the tablet, our proof back, then "K <proof>" from the tablet.
    private func handshake(_ parts: [Substring]) {
        guard pin != nil, let c = conn, parts.count == 2 else { return }
        if parts[0] == "A" && !proofSent {
            nonceTablet = String(parts[1])
            nonceMac = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
            var body = Data([0x48])     // "H"
            body.append(contentsOf: nonceMac.utf8)
            body.append(contentsOf: proof("mac" + nonceTablet + nonceMac).utf8)
            var len = UInt32(body.count).bigEndian
            var packet = Data(bytes: &len, count: 4)
            packet.append(body)
            proofSent = true
            c.send(content: packet, completion: .contentProcessed { _ in })
        } else if parts[0] == "K" && proofSent && String(parts[1]) == proof("tab" + nonceMac + nonceTablet) {
            open()
        }
    }

    /// The tablet sends one statistics line per second. EOF or an error means it went away.
    private func watch(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 512) { [weak self] data, _, done, error in
            guard let self, c === self.conn else { return }
            if let data, let text = String(data: data, encoding: .ascii) { self.consume(text) }
            if done || error != nil { self.retry(c) } else { self.watch(c) }
        }
    }

    private func consume(_ text: String) {
        incoming += text
        while let end = incoming.firstIndex(of: "\n") {
            let parts = incoming[..<end].split(separator: " ")
            incoming.removeSubrange(...end)
            // Nothing from an unverified tablet is obeyed, above all not touches.
            if !ready {
                handshake(parts)
                continue
            }
            if let input = RemoteInput(parts: parts) {
                onInput?(input)
                continue
            }
            if parts.count == 3, parts[0] == "O", let w = Int(parts[1]), let h = Int(parts[2]) {
                onSize?(w, h)
                continue
            }
            guard parts.count == 6, parts[0] == "S" else { continue }
            let v = parts.dropFirst().compactMap { Int($0) }
            guard v.count == 5 else { continue }
            let seconds = max(Date().timeIntervalSince(windowStart), 0.001)
            onStats?(LinkStats(sentFPS: Double(sentFrames) / seconds,
                               mbps: Double(sentBytes) * 8 / seconds / 1_000_000,
                               received: v[0], decoded: v[1], dropped: v[2],
                               latency: v[3], latencyMax: v[4]))
            sentFrames = 0
            sentBytes = 0
            windowStart = Date()
        }
        if incoming.count > 8192 { incoming = "" }
    }

    private func retry(_ c: NWConnection) {
        guard c === conn else { return }
        conn = nil
        let refused = proofSent && !ready
        ready = false
        c.cancel()
        onStatus?(refused ? "Wrong PIN?" : "Waiting for tablet")
        q.asyncAfter(deadline: .now() + 2) { self.connect() }
    }

    func setAudio(gain: Float, channel: Int?) {
        q.async {
            self.audioGain = gain
            self.audioChannel = channel
        }
    }

    /// Sound packets start with "a"; video always starts with a zero byte.
    func sendAudio(_ pcm: Data) {
        q.async {
            let gain = self.audioGain
            guard gain > 0 || self.lastGain > 0, self.ready, !self.asleep, !pcm.isEmpty,
                  self.audioInflight < 10, let c = self.conn else { return }
            var len = UInt32(pcm.count + 1).bigEndian
            var packet = Data(bytes: &len, count: 4)
            packet.append(0x61)
            var samples = self.audioChannel.map { SpeakerMirror.only($0, of: pcm) } ?? pcm
            // Slide to the new volume across the packet; a sudden step is heard as a click.
            let from = self.lastGain
            self.lastGain = gain
            if gain < 1 || from < 1 {
                samples.withUnsafeMutableBytes { raw in
                    let s = raw.bindMemory(to: Int16.self)
                    let frames = s.count / 2
                    for i in 0..<frames {
                        let g = from + (gain - from) * Float(i + 1) / Float(frames)
                        s[i * 2] = Int16(Float(s[i * 2]) * g)
                        s[i * 2 + 1] = Int16(Float(s[i * 2 + 1]) * g)
                    }
                }
            }
            packet.append(samples)
            // Counted apart from video, so a busy picture does not punch holes in the sound.
            self.audioInflight += 1
            c.send(content: packet, completion: .contentProcessed { [weak self] _ in
                guard let self, c === self.conn else { return }
                self.audioInflight -= 1
            })
        }
    }

    func send(_ frame: Data, isKey: Bool) {
        q.async {
            guard self.ready, let c = self.conn else { return }
            if self.dropped && !isKey { return }
            if self.inflight > 6 {
                self.dropped = true
                return
            }
            if isKey { self.dropped = false }
            var len = UInt32(frame.count).bigEndian
            var pkt = Data(bytes: &len, count: 4)
            pkt.append(frame)
            self.inflight += 1
            self.sentFrames += 1
            self.sentBytes += pkt.count
            c.send(content: pkt, completion: .contentProcessed { [weak self] error in
                guard let self, c === self.conn else { return }
                if error != nil { self.retry(c); return }
                self.inflight -= 1
                if self.dropped && self.inflight == 0 { self.onReady?() }
            })
        }
    }
}
