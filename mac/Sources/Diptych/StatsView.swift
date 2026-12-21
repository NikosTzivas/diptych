import AppKit

/// Statistics tab: six live tiles and a one-minute latency graph.
final class StatsView: NSView {
    private let titles = ["Sent fps", "Bitrate (Mbps)", "Decoded fps",
                          "Dropped", "Latency (ms)", "Worst (ms)"]
    private var values = Array(repeating: "-", count: 6)
    private var history: [Int] = []

    func add(_ s: LinkStats) {
        values = [String(format: "%.0f", s.sentFPS), String(format: "%.1f", s.mbps),
                  "\(s.decoded)", "\(s.dropped)", "\(s.latency)", "\(s.latencyMax)"]
        history.append(s.latency)
        if history.count > 60 { history.removeFirst() }
        needsDisplay = true
    }

    func reset() {
        values = Array(repeating: "-", count: 6)
        history = []
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed: 0.055, green: 0.063, blue: 0.09, alpha: 1).setFill()
        bounds.fill()
        let card = NSColor(srgbRed: 0.1, green: 0.11, blue: 0.17, alpha: 1)
        for i in 0..<6 {
            let r = NSRect(x: 24 + CGFloat(i % 2) * 192, y: 436 - CGFloat(i / 2) * 96,
                           width: 180, height: 84)
            card.setFill()
            NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12).fill()
            text(titles[i], at: NSPoint(x: r.minX + 14, y: r.maxY - 26), size: 12, color: .secondaryLabelColor)
            text(values[i], at: NSPoint(x: r.minX + 14, y: r.minY + 12), size: 30, color: .white)
        }
        let graph = NSRect(x: 24, y: 24, width: 372, height: 180)
        card.setFill()
        NSBezierPath(roundedRect: graph, xRadius: 12, yRadius: 12).fill()
        let top = max(history.max() ?? 0, 50)
        text("Decode latency, last 60 s (scale \(top) ms)",
             at: NSPoint(x: graph.minX + 14, y: graph.maxY - 26), size: 12, color: .secondaryLabelColor)
        guard history.count > 1 else {
            text("Connect to see live data", at: NSPoint(x: graph.minX + 110, y: graph.midY - 16),
                 size: 13, color: .tertiaryLabelColor)
            return
        }
        let line = NSBezierPath()
        line.lineWidth = 2
        for (i, v) in history.enumerated() {
            let p = NSPoint(x: graph.minX + 14 + CGFloat(i) * (graph.width - 28) / 59,
                            y: graph.minY + 14 + CGFloat(v) / CGFloat(top) * (graph.height - 54))
            if i == 0 { line.move(to: p) } else { line.line(to: p) }
        }
        NSColor(srgbRed: 0.31, green: 0.55, blue: 1, alpha: 1).setStroke()
        line.stroke()
    }

    private func text(_ s: String, at p: NSPoint, size: CGFloat, color: NSColor) {
        (s as NSString).draw(at: p, withAttributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium),
            .foregroundColor: color])
    }
}
