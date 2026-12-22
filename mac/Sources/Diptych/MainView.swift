import AppKit

private extension NSColor {
    convenience init(rgb: Int, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                  blue: CGFloat(rgb & 255) / 255, alpha: alpha)
    }
}

private let blue = NSColor(rgb: 0x4F8CFF)
private let violet = NSColor(rgb: 0x8B5CF6)

/// Gradient pill button with a soft glow.
final class GlowButton: NSButton {
    private let gradient = CAGradientLayer()
    var label = "" { didSet { restyle() } }
    var active = false { didSet { restyle() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        wantsLayer = true
        gradient.frame = bounds
        gradient.cornerRadius = bounds.height / 2
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        layer?.insertSublayer(gradient, at: 0)
        layer?.masksToBounds = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func restyle() {
        let colors = active ? [NSColor(rgb: 0x2A2F3A), NSColor(rgb: 0x2A2F3A)] : [blue, violet]
        gradient.colors = colors.map { $0.cgColor }
        gradient.shadowColor = violet.cgColor
        gradient.shadowOpacity = active ? 0 : 0.6
        gradient.shadowRadius = 18
        gradient.shadowOffset = .zero
        attributedTitle = NSAttributedString(string: label, attributes: [
            .foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 16, weight: .semibold)])
    }
}

/// The whole window: logo, status, connection mode and connect button.
final class MainView: NSView, NSTextFieldDelegate {
    var onToggle: (() -> Void)?
    var onMode: ((Bool) -> Void)?
    var onIP: ((String) -> Void)?
    var onPIN: ((String) -> Void)?
    private let pinField = NSTextField(string: "")
    var onAuto: ((Bool) -> Void)?
    var onDisplays: (() -> Void)?
    var onTouch: ((Bool) -> Void)?
    var onRefresh: ((Bool) -> Void)?
    private let touchSwitch = NSSwitch()
    private let refreshSwitch = NSSwitch()

    private let statusDot = NSView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
    private let statusLabel = NSTextField(labelWithString: "")
    private let mode = NSSegmentedControl(labels: ["USB", "Wi-Fi"], trackingMode: .selectOne,
                                          target: nil, action: nil)
    private let ipField = NSTextField(string: "")
    private let hint = NSTextField(labelWithString: "")
    private let button = GlowButton(frame: NSRect(x: 60, y: 130, width: 300, height: 52))
    private let auto = NSSwitch()
    let statsView = StatsView(frame: NSRect(x: 0, y: 0, width: 420, height: 544))
    private let tabs = NSSegmentedControl(labels: ["Display", "Statistics"], trackingMode: .selectOne,
                                          target: nil, action: nil)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let back = CAGradientLayer()
        back.frame = bounds
        back.colors = [NSColor(rgb: 0x0B0D12).cgColor, NSColor(rgb: 0x171A2B).cgColor]
        layer?.addSublayer(back)

        let logo = NSImageView(frame: NSRect(x: 150, y: 420, width: 120, height: 120))
        logo.image = Bundle.main.image(forResource: "logo")
            ?? NSImage(systemSymbolName: "rectangle.on.rectangle", accessibilityDescription: "Diptych")
        logo.imageScaling = .scaleProportionallyUpOrDown
        addSubview(logo)

        label("Diptych", size: 30, weight: .bold, y: 372)
        label("Your tablet, as a second display", size: 13, color: .secondaryLabelColor, y: 350)

        let row = NSStackView(views: [statusDot, statusLabel])
        row.spacing = 8
        row.alignment = .centerY
        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 5
        statusDot.widthAnchor.constraint(equalToConstant: 10).isActive = true
        statusDot.heightAnchor.constraint(equalToConstant: 10).isActive = true
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        row.centerXAnchor.constraint(equalTo: centerXAnchor).isActive = true
        row.topAnchor.constraint(equalTo: topAnchor, constant: 262).isActive = true

        mode.frame = NSRect(x: 110, y: 254, width: 200, height: 30)
        mode.segmentDistribution = .fillEqually
        mode.target = self
        mode.action = #selector(modeChanged)
        addSubview(mode)

        ipField.frame = NSRect(x: 110, y: 214, width: 200, height: 26)
        ipField.placeholderString = "IP: automatic"
        ipField.alignment = .center
        ipField.delegate = self
        addSubview(ipField)

        pinField.frame = NSRect(x: 110, y: 185, width: 200, height: 24)
        pinField.placeholderString = "PIN shown on the tablet"
        pinField.alignment = .center
        pinField.delegate = self
        addSubview(pinField)

        hint.frame = NSRect(x: 20, y: 216, width: 380, height: 20)
        hint.alignment = .center
        hint.textColor = .secondaryLabelColor
        hint.stringValue = "Plug in the cable. The tablet app opens by itself."
        addSubview(hint)

        button.target = self
        button.action = #selector(pressed)
        addSubview(button)

        label("Touch and pen from tablet", size: 13, x: 60, y: 68, width: 220, align: .left)
        touchSwitch.frame = NSRect(x: 318, y: 70, width: 42, height: 24)
        touchSwitch.target = self
        touchSwitch.action = #selector(touchChanged)
        addSubview(touchSwitch)

        label("120 Hz over USB (experimental)", size: 13, x: 60, y: 40, width: 220, align: .left)
        refreshSwitch.frame = NSRect(x: 318, y: 42, width: 42, height: 24)
        refreshSwitch.target = self
        refreshSwitch.action = #selector(refreshChanged)
        addSubview(refreshSwitch)

        label("Connect automatically", size: 13, x: 60, y: 96, width: 220, align: .left)
        auto.frame = NSRect(x: 318, y: 98, width: 42, height: 24)
        auto.target = self
        auto.action = #selector(autoChanged)
        addSubview(auto)

        let displays = NSButton(title: "Arrange displays...", target: self, action: #selector(displaysPressed))
        displays.isBordered = false
        displays.contentTintColor = blue
        displays.frame = NSRect(x: 130, y: 10, width: 160, height: 22)
        addSubview(displays)

        statsView.isHidden = true
        addSubview(statsView)
        tabs.frame = NSRect(x: 110, y: 546, width: 200, height: 26)
        tabs.segmentDistribution = .fillEqually
        tabs.selectedSegment = 0
        tabs.target = self
        tabs.action = #selector(tabChanged)
        addSubview(tabs)
    }

    @objc private func tabChanged() { statsView.isHidden = tabs.selectedSegment == 0 }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular,
                       color: NSColor = .labelColor, x: CGFloat = 20, y: CGFloat,
                       width: CGFloat = 380, align: NSTextAlignment = .center) {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = color
        l.alignment = align
        l.frame = NSRect(x: x, y: y, width: width, height: size + 10)
        addSubview(l)
    }

    func update(status: String, active: Bool, usb: Bool, ip: String, pin: String, autoConnect: Bool,
                touch: Bool, highRefresh: Bool) {
        touchSwitch.state = touch ? .on : .off
        refreshSwitch.state = highRefresh ? .on : .off
        statusLabel.stringValue = status
        let connected = status == "Connected"
        let color: NSColor = connected ? .systemGreen : (active ? .systemOrange : .systemGray)
        statusDot.layer?.backgroundColor = color.cgColor
        statusDot.layer?.removeAllAnimations()
        if active && !connected {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1
            pulse.toValue = 0.25
            pulse.duration = 0.7
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            statusDot.layer?.add(pulse, forKey: "pulse")
        }
        mode.selectedSegment = usb ? 0 : 1
        ipField.isHidden = usb
        pinField.isHidden = usb
        if pinField.currentEditor() == nil { pinField.stringValue = pin }
        hint.isHidden = !usb
        if ipField.currentEditor() == nil { ipField.stringValue = ip }
        button.active = active
        button.label = active ? "Disconnect" : "Connect"
        auto.state = autoConnect ? .on : .off
    }

    func focusIP() { window?.makeFirstResponder(ipField) }

    func controlTextDidChange(_ note: Notification) {
        let text = (note.object as? NSTextField)?.stringValue.trimmingCharacters(in: .whitespaces) ?? ""
        if note.object as? NSTextField === pinField { onPIN?(text) } else { onIP?(text) }
    }

    @objc private func modeChanged() { onMode?(mode.selectedSegment == 0) }
    @objc private func pressed() { onToggle?() }
    @objc private func autoChanged() { onAuto?(auto.state == .on) }
    @objc private func touchChanged() { onTouch?(touchSwitch.state == .on) }
    @objc private func refreshChanged() { onRefresh?(refreshSwitch.state == .on) }
    @objc private func displaysPressed() { onDisplays?() }
}
