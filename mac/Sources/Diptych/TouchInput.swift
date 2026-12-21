import AppKit
import ApplicationServices

/// One message from the tablet. x and y are 0...10000 across the tablet screen.
struct TouchEvent {
    enum Kind: String { case down = "D", move = "M", up = "U", right = "R", scroll = "S" }
    var kind: Kind
    var x: Int
    var y: Int
    var dx = 0
    var dy = 0

    /// Parses "T <kind> <x> <y> [dx dy]".
    init?(parts: [Substring]) {
        guard parts.count >= 4, parts[0] == "T", let kind = Kind(rawValue: String(parts[1])),
              let x = Int(parts[2]), let y = Int(parts[3]) else { return nil }
        self.kind = kind
        self.x = min(max(x, 0), 10000)
        self.y = min(max(y, 0), 10000)
        if kind == .scroll {
            guard parts.count == 6, let dx = Int(parts[4]), let dy = Int(parts[5]) else { return nil }
            self.dx = dx
            self.dy = dy
        }
    }
}

/// Turns tablet touches into mouse events on the virtual display. Needs Accessibility permission.
final class TouchInjector {
    private var asked = false
    private var lastDown = Date.distantPast
    private var lastPoint = CGPoint.zero
    private var clicks: Int64 = 1
    private var pressed = false

    func handle(_ e: TouchEvent, on display: CGDirectDisplayID) {
        guard AXIsProcessTrusted() else {
            if !asked {
                asked = true
                let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
            }
            return
        }
        let b = CGDisplayBounds(display)
        let p = CGPoint(x: b.minX + CGFloat(e.x) / 10000 * (b.width - 1),
                        y: b.minY + CGFloat(e.y) / 10000 * (b.height - 1))
        switch e.kind {
        case .down:
            let again = Date().timeIntervalSince(lastDown) < NSEvent.doubleClickInterval
                && hypot(p.x - lastPoint.x, p.y - lastPoint.y) < 24
            clicks = again ? clicks + 1 : 1
            lastDown = Date()
            lastPoint = p
            pressed = true
            post(.leftMouseDown, at: p, button: .left)
        case .move:
            post(pressed ? .leftMouseDragged : .mouseMoved, at: p, button: .left)
        case .up:
            guard pressed else { return }
            pressed = false
            post(.leftMouseUp, at: p, button: .left)
        case .right:
            clicks = 1
            post(.rightMouseDown, at: p, button: .right)
            post(.rightMouseUp, at: p, button: .right)
        case .scroll:
            post(.mouseMoved, at: p, button: .left)
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                    wheel1: Int32(clamping: e.dy), wheel2: Int32(clamping: e.dx), wheel3: 0)?
                .post(tap: .cghidEventTap)
        }
    }

    /// Releases a held button when the session ends or pauses in the middle of a drag.
    func release() {
        guard pressed else { return }
        pressed = false
        post(.leftMouseUp, at: CGEvent(source: nil)?.location ?? lastPoint, button: .left)
    }

    private func post(_ type: CGEventType, at p: CGPoint, button: CGMouseButton) {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: button)
        event?.setIntegerValueField(.mouseEventClickState, value: clicks)
        event?.post(tap: .cghidEventTap)
    }
}
