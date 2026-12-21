import AppKit

/// App state and menu bar item. Settings are remembered in UserDefaults.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let defaults = UserDefaults.standard
    private var item: NSStatusItem!
    private var session: Session?
    private var status = "Disconnected"
    private let initialHost: String?
    private var window: NSWindow!
    private var mainView: MainView!

    init(initialHost: String?) { self.initialHost = initialHost }

    private var useUSB: Bool {
        get { defaults.object(forKey: "useUSB") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "useUSB") }
    }
    private var tabletIP: String {
        get { defaults.string(forKey: "tabletIP") ?? "" }
        set { defaults.set(newValue, forKey: "tabletIP") }
    }
    private var autoConnect: Bool {
        get { defaults.bool(forKey: "autoConnect") }
        set { defaults.set(newValue, forKey: "autoConnect") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.on.rectangle",
                                     accessibilityDescription: "Diptych")
        buildMainMenu()
        buildWindow()
        if !CGPreflightScreenCaptureAccess() { askForScreenRecording() }
        if let host = initialHost {
            useUSB = host == "127.0.0.1"
            if !useUSB { tabletIP = host }
            connect()
        } else {
            rebuildMenu()
            if autoConnect { connect() }
        }
    }

    /// macOS shows its own prompt only once, so also open the right Settings pane.
    private func askForScreenRecording() {
        if CGRequestScreenCaptureAccess() { return }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        let title = NSMenuItem(title: status, action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        menu.addItem(.separator())
        add(menu, session == nil ? "Connect" : "Disconnect", #selector(toggle), key: "c")
        menu.addItem(.separator())
        add(menu, "USB (lowest latency)", #selector(chooseUSB), on: useUSB)
        add(menu, "Wi-Fi", #selector(chooseWiFi), on: !useUSB)
        add(menu, tabletIP.isEmpty ? "Set tablet IP..." : "Tablet IP: \(tabletIP)", #selector(askIP))
        menu.addItem(.separator())
        add(menu, "Connect on launch", #selector(toggleAuto), on: autoConnect)
        add(menu, "Display Settings...", #selector(openDisplays))
        add(menu, "Show Window", #selector(showWindow))
        add(menu, "Quit", #selector(quit), key: "q")
        item.menu = menu
        mainView?.update(status: status, active: session != nil, usb: useUSB,
                         ip: tabletIP, autoConnect: autoConnect)
    }

    private func add(_ menu: NSMenu, _ title: String, _ action: Selector,
                     on: Bool = false, key: String = "") {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        i.state = on ? .on : .off
        menu.addItem(i)
    }

    private func setStatus(_ text: String) {
        DispatchQueue.main.async {
            self.status = text
            self.rebuildMenu()
        }
    }

    @objc private func toggle() {
        if session == nil { connect() } else { disconnect() }
    }

    private func connect() {
        disconnect()
        if !CGPreflightScreenCaptureAccess() {
            setStatus("Allow Screen Recording, then reopen Diptych")
            askForScreenRecording()
            return
        }
        if !useUSB && tabletIP.isEmpty {
            setStatus("Enter the tablet IP first")
            return
        }
        if useUSB && !forwardUSB() {
            setStatus("USB failed: check cable and USB debugging")
            return
        }
        let s = Session()
        session = s
        status = "Starting..."
        rebuildMenu()
        s.start(host: useUSB ? "127.0.0.1" : tabletIP, wired: useUSB, onStatus: { [weak self, weak s] text in
            DispatchQueue.main.async {
                guard let self, let s, self.session === s else { return }
                self.setStatus(text)
            }
        }, onStats: { [weak self, weak s] stats in
            DispatchQueue.main.async {
                guard let self, let s, self.session === s else { return }
                self.mainView.statsView.add(stats)
            }
        })
    }

    private func disconnect() {
        session?.stop()
        session = nil
        status = "Disconnected"
        mainView?.statsView.reset()
        rebuildMenu()
    }

    private func forwardUSB() -> Bool {
        let paths = ["/opt/homebrew/share/android-commandlinetools/platform-tools/adb",
                     "/opt/homebrew/bin/adb"]
        guard let adb = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return false
        }
        guard run(adb, ["forward", "tcp:9000", "tcp:9000"]) else { return false }
        // Open the tablet app in USB mode, so nothing has to be touched on the tablet.
        _ = run(adb, ["shell", "am", "start", "-n",
                      "app.diptych.android/.MainActivity", "--es", "mode", "usb"])
        return true
    }

    private func run(_ path: String, _ arguments: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    private func reconnectIfActive() {
        if session != nil { connect() } else { rebuildMenu() }
    }

    @objc private func chooseUSB() { useUSB = true; reconnectIfActive() }
    @objc private func chooseWiFi() { useUSB = false; reconnectIfActive() }
    @objc private func toggleAuto() { autoConnect.toggle(); rebuildMenu() }
    @objc private func quit() { disconnect(); NSApp.terminate(nil) }

    @objc private func openDisplays() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func askIP() {
        showWindow()
        mainView.focusIP()
    }

    @objc private func showWindow() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) { session?.stop() }

    private func buildWindow() {
        mainView = MainView(frame: NSRect(x: 0, y: 0, width: 420, height: 580))
        mainView.onToggle = { [weak self] in self?.toggle() }
        mainView.onMode = { [weak self] usb in
            guard let self else { return }
            if usb { self.chooseUSB() } else { self.chooseWiFi() }
        }
        mainView.onIP = { [weak self] ip in self?.tabletIP = ip }
        mainView.onAuto = { [weak self] on in
            self?.autoConnect = on
            self?.rebuildMenu()
        }
        mainView.onDisplays = { [weak self] in self?.openDisplays() }
        window = NSWindow(contentRect: mainView.frame,
                          styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "Diptych"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = mainView
        window.center()
        showWindow()
    }

    /// Needed for Cmd+Q and for copy/paste in the IP field.
    private func buildMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Diptych", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }
}
