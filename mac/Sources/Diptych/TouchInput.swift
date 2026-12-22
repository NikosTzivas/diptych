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

/// Anything the tablet asks the Mac to do.
enum RemoteInput {
    case touch(TouchEvent)
    case pen(PenEvent)
    case shortcut(String)

    init?(parts: [Substring]) {
        if let t = TouchEvent(parts: parts) {
            self = .touch(t)
        } else if let p = PenEvent(parts: parts) {
            self = .pen(p)
        } else if parts.count == 2, parts[0] == "B" {
            self = .shortcut(String(parts[1]))
        } else {
            return nil
        }
    }
}

/// "P <D|M|U> <x> <y> <pressure 0...1000>"
struct PenEvent {
    var kind: TouchEvent.Kind
    var x: Int
    var y: Int
    var pressure: Double

    init?(parts: [Substring]) {
        guard parts.count == 5, parts[0] == "P", let kind = TouchEvent.Kind(rawValue: String(parts[1])),
              let x = Int(parts[2]), let y = Int(parts[3]), let p = Int(parts[4]) else { return nil }
        self.kind = kind
        self.x = min(max(x, 0), 10000)
        self.y = min(max(y, 0), 10000)
        self.pressure = Double(min(max(p, 0), 1000)) / 1000
    }
}

/// Turns tablet touches into mouse events on the virtual display. Needs Accessibility permission.
final class TouchInjector {
    private var asked = false
    private var lastDown = Date.distantPast
    private var lastPoint = CGPoint.zero
    private var clicks: Int64 = 1
    private var pressed = false

    /// Only these keys can be triggered from the tablet: name -> (key code, modifiers).
    private let shortcuts: [String: (CGKeyCode, CGEventFlags)] = [
        "esc": (53, []), "tab": (48, []),
        "copy": (8, .maskCommand), "paste": (9, .maskCommand), "undo": (6, .maskCommand),
        "apps": (48, .maskCommand), "search": (49, .maskCommand),
        "mission": (126, [.maskControl, .maskSecondaryFn, .maskNumericPad]),
    ]

    /// Returns false while Accessibility permission is missing.
    @discardableResult
    func handle(_ input: RemoteInput, on display: CGDirectDisplayID) -> Bool {
        guard AXIsProcessTrusted() else {
            if !asked {
                asked = true
                let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
                let pane = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
                if let url = URL(string: pane) { NSWorkspace.shared.open(url) }
            }
            return false
        }
        switch input {
        case .touch(let e): touch(e, on: display)
        case .pen(let e): pen(e, on: display)
        case .shortcut(let name): press(name)
        }
        return true
    }

    private func point(_ x: Int, _ y: Int, on display: CGDirectDisplayID) -> CGPoint {
        let b = CGDisplayBounds(display)
        return CGPoint(x: b.minX + CGFloat(x) / 10000 * (b.width - 1),
                       y: b.minY + CGFloat(y) / 10000 * (b.height - 1))
    }

    private func press(_ name: String) {
        guard let (code, flags) = shortcuts[name] else { return }
        // The app switcher stays open unless it also sees the Command key itself go up.
        let holdCommand = name == "apps"
        if holdCommand { key(55, down: true, flags: .maskCommand) }
        key(code, down: true, flags: flags)
        key(code, down: false, flags: flags)
        if holdCommand { key(55, down: false, flags: []) }
    }

    private func key(_ code: CGKeyCode, down: Bool, flags: CGEventFlags) {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
        event?.flags = flags
        event?.post(tap: .cghidEventTap)
    }

    /// A left button drag that also carries the pen pressure, for apps that read it.
    private func pen(_ e: PenEvent, on display: CGDirectDisplayID) {
        let p = point(e.x, e.y, on: display)
        let type: CGEventType
        switch e.kind {
        case .down: type = .leftMouseDown; pressed = true; clicks = 1; lastPoint = p
        case .move: type = pressed ? .leftMouseDragged : .mouseMoved
        case .up:
            guard pressed else { return }
            type = .leftMouseUp; pressed = false
        default: return
        }
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)
        event?.setIntegerValueField(.mouseEventClickState, value: 1)
        event?.setIntegerValueField(.mouseEventSubtype, value: 1)     // tablet point
        event?.setDoubleValueField(.mouseEventPressure, value: e.pressure)
        event?.setDoubleValueField(.tabletEventPointPressure, value: e.pressure)
        event?.post(tap: .cghidEventTap)
    }

    private func touch(_ e: TouchEvent, on display: CGDirectDisplayID) {
        let p = point(e.x, e.y, on: display)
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
