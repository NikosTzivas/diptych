import Foundation
import Network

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
    private let host: NWEndpoint.Host
    private let port: NWEndpoint.Port
    private let q = DispatchQueue(label: "sender")
    private var conn: NWConnection?
    private var ready = false
    private var stopped = false
    private var inflight = 0
    private var dropped = false
    var onReady: (() -> Void)?
    var onStatus: ((String) -> Void)?
    var onStats: ((LinkStats) -> Void)?
    private var incoming = ""
    private var sentFrames = 0
    private var sentBytes = 0
    private var windowStart = Date()

    init(host: String, port: UInt16) {
        self.host = NWEndpoint.Host(host)
        self.port = NWEndpoint.Port(rawValue: port)!
    }

    func start() { q.async { self.connect() } }

    func stop() {
        q.async {
            self.stopped = true
            self.ready = false
            self.conn?.cancel()
            self.conn = nil
        }
    }

    private func connect() {
        guard !stopped else { return }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let c = NWConnection(host: host, port: port, using: NWParameters(tls: nil, tcp: tcp))
        conn = c
        c.stateUpdateHandler = { [weak self] state in
            guard let self, c === self.conn else { return }
            switch state {
            case .ready:
                self.ready = true
                self.inflight = 0
                self.dropped = false
                self.incoming = ""
                self.sentFrames = 0
                self.sentBytes = 0
                self.windowStart = Date()
                self.onStatus?("Connected")
                self.watch(c)
                self.onReady?()
            case .failed, .waiting:
                self.retry(c)
            default:
                break
            }
        }
        c.start(queue: q)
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
        if incoming.count > 2048 { incoming = "" }
    }

    private func retry(_ c: NWConnection) {
        guard c === conn else { return }
        conn = nil
        ready = false
        c.cancel()
        onStatus?("Waiting for tablet")
        q.asyncAfter(deadline: .now() + 2) { self.connect() }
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
