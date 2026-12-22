import AppKit
import Network
import ServiceManagement

/// App state and menu bar item. Settings are remembered in UserDefaults.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let defaults = UserDefaults.standard
    private var item: NSStatusItem!
    private var session: Session?
    private var status = "Disconnected"
    private let initialHost: String?
    private var window: NSWindow!
    private var mainView: MainView!
    private let touch = TouchInjector()
    private let adbQueue = DispatchQueue(label: "adb")
    private var attempt = 0             // cancels a connect that was replaced while adb was running
    private var screensAsleep = false
    private var screenLocked = false
    private var linkTimer: Timer?
    private var openedSinceDrop = false
    private var showingHint = false
    private let discovery = Discovery()
    private var waitingForDiscovery = false
    private var devicePresent = true    // so only a new plug-in connects by itself

    init(initialHost: String?) { self.initialHost = initialHost }

    private var useUSB: Bool {
        get { defaults.object(forKey: "useUSB") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "useUSB") }
    }
    private var tabletIP: String {
        get { defaults.string(forKey: "tabletIP") ?? "" }
        set { defaults.set(newValue, forKey: "tabletIP") }
    }
    private var pin: String {
        get { defaults.string(forKey: "pin") ?? "" }
        set { defaults.set(newValue, forKey: "pin") }
    }
    private var autoConnect: Bool {
        get { defaults.bool(forKey: "autoConnect") }
        set { defaults.set(newValue, forKey: "autoConnect") }
    }

    private var touchEnabled: Bool {
        get { defaults.bool(forKey: "touch") }
        set { defaults.set(newValue, forKey: "touch") }
    }
    /// false: both devices play the same. true: each one plays one side.
    private var stereo: Bool {
        get { defaults.integer(forKey: "speakerLayout") != 0 }
        set { defaults.set(newValue ? 1 : 0, forKey: "speakerLayout") }
    }
    /// While Diptych Tablet is the output: tablet only, or the Mac's speakers as well.
    private var tabletOnly: Bool {
        get { defaults.bool(forKey: "tabletOnly") }
        set { defaults.set(newValue, forKey: "tabletOnly") }
    }
    /// Extra hold on the Mac's speakers, in milliseconds, set by ear.
    private var speakerDelay: Double {
        get { defaults.double(forKey: "speakerDelay") }
        set { defaults.set(newValue, forKey: "speakerDelay") }
    }
    /// Where the Mac's own speakers stay while both play, in percent. Lowered by ear until
    /// they match the tablet; the volume keys then scale both by the same amount.
    private var speakerLevel: Double {
        get { defaults.object(forKey: "speakerLevel") == nil ? 60 : defaults.double(forKey: "speakerLevel") }
        set { defaults.set(newValue, forKey: "speakerLevel") }
    }
    /// The speakers' own volume from before both started playing, to put back afterwards.
    private var savedSpeakerLevel: Float? {
        get { defaults.object(forKey: "savedSpeakerLevel") as? Float }
        set {
            if let newValue { defaults.set(newValue, forKey: "savedSpeakerLevel") }
            else { defaults.removeObject(forKey: "savedSpeakerLevel") }
        }
    }
    private let loudnessLabel = NSTextField(labelWithString: "")
    private var volumeItem: NSMenuItem?
    private var volumePercent = 0
    private var shownSoundMode = 0
    /// 0 = Mac only, 1 = tablet only, 2 = both.
    private var soundMode: Int { TabletOutput.isSelected() ? (tabletOnly ? 1 : 2) : 0 }
    private let syncLabel = NSTextField(labelWithString: "")
    /// Width of the tablet display in points: 1440, 1680 or 1920.
    private var textWidth: Int {
        get { defaults.object(forKey: "textWidth") == nil ? 1680 : defaults.integer(forKey: "textWidth") }
        set { defaults.set(newValue, forKey: "textWidth") }
    }
    private var highRefresh: Bool {
        get { defaults.bool(forKey: "hz120") }
        set { defaults.set(newValue, forKey: "hz120") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.on.rectangle",
                                     accessibilityDescription: "Diptych")
        buildMainMenu()
        buildWindow()
        watchScreenState()
        discovery.onFound = { [weak self] in
            guard let self, self.waitingForDiscovery, !self.useUSB, self.session == nil else { return }
            self.connect()
        }
        if !useUSB { discovery.start() }
        let soundTimer = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in
            self?.updateSound()
        }
        // .common keeps it running while the menu is open, so the slider is heard live.
        RunLoop.main.add(soundTimer, forMode: .common)
        linkTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            self?.checkLink()
        }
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
        add(menu, tabletIP.isEmpty ? "Tablet IP: automatic..." : "Tablet IP: \(tabletIP)", #selector(askIP))
        menu.addItem(.separator())
        add(menu, "Connect automatically", #selector(toggleAuto), on: autoConnect)
        add(menu, "Open at login", #selector(toggleLogin), on: SMAppService.mainApp.status == .enabled)
        add(menu, "Touch, pen and shortcuts from tablet", #selector(toggleTouch), on: touchEnabled)
        shownSoundMode = soundMode
        add(menu, "Sound: Mac only", #selector(soundMac), on: shownSoundMode == 0)
        add(menu, "Sound: tablet only", #selector(soundTablet), on: shownSoundMode == 1)
        add(menu, "Sound: Mac and tablet", #selector(soundBoth), on: shownSoundMode == 2)
        volumeItem = nil
        if shownSoundMode != 0 {
            let line = NSMenuItem(title: volumeTitle(), action: nil, keyEquivalent: "")
            line.isEnabled = false
            menu.addItem(line)
            volumeItem = line
        }
        if shownSoundMode == 2 {
            updateLoudnessLabel()
            addSlider(menu, loudnessLabel, value: speakerLevel, from: 10, to: 100,
                      action: #selector(loudnessChanged(_:)))
            add(menu, "Stereo, one side on each", #selector(toggleStereo), on: stereo)
            updateSyncLabel()
            addSlider(menu, syncLabel, value: speakerDelay, from: 0, to: 200,
                      action: #selector(syncChanged(_:)))
        }
        add(menu, "Text: large (1440 x 900)", #selector(textLarge), on: textWidth == 1440)
        add(menu, "Text: medium (1680 x 1050)", #selector(textMedium), on: textWidth == 1680)
        add(menu, "Text: small (1920 x 1200)", #selector(textSmall), on: textWidth == 1920)
        add(menu, "120 Hz over USB (experimental)", #selector(toggleRefresh), on: highRefresh)
        add(menu, "Display Settings...", #selector(openDisplays))
        add(menu, "Show Window", #selector(showWindow))
        add(menu, "Quit", #selector(quit), key: "q")
        item.menu = menu
        mainView?.update(status: status, active: session != nil, usb: useUSB,
                         ip: tabletIP, pin: pin, autoConnect: autoConnect,
                         touch: touchEnabled, highRefresh: highRefresh)
    }

    /// Decides what each device plays, a few times a second.
    private func updateSound() {
        let selected = TabletOutput.isSelected()
        let speakers = TabletOutput.speakers()
        let device = TabletOutput.tablet()
        let both = selected && !tabletOnly && session != nil
        var level: Float = 0
        if selected, let device, !TabletOutput.isMuted(device) { level = TabletOutput.level(of: device) }
        volumePercent = Int((level * 100).rounded())
        volumeItem?.title = volumeTitle()
        // While both play, the speakers stay put and only the samples get louder or quieter.
        if both, let speakers {
            if savedSpeakerLevel == nil { savedSpeakerLevel = TabletOutput.level(of: speakers) }
            let wanted = Float(speakerLevel / 100)
            if abs(TabletOutput.level(of: speakers) - wanted) > 0.005 {
                TabletOutput.setLevel(wanted, of: speakers)
            }
        } else {
            restoreSpeakers()
        }
        // In stereo, the side follows where the tablet's screen is arranged.
        let tabletChannel: Int? = both && stereo ? (tabletIsOnTheRight() ? 1 : 0) : nil
        let gain = TabletOutput.gain(level: level)
        session?.setAudio(gain: gain, channel: tabletChannel)
        SpeakerMirror.shared.update(on: both, gain: gain, delayMs: speakerDelay,
                                    device: speakers, channel: tabletChannel.map { 1 - $0 })
        if soundMode != shownSoundMode { rebuildMenu() }
    }

    private func restoreSpeakers() {
        guard let saved = savedSpeakerLevel, let speakers = TabletOutput.speakers() else { return }
        TabletOutput.setLevel(saved, of: speakers)
        savedSpeakerLevel = nil
    }

    private func volumeTitle() -> String {
        "Volume \(volumePercent) % on \(shownSoundMode == 2 ? "Mac and tablet" : "tablet")"
    }

    private func tabletIsOnTheRight() -> Bool {
        guard let tablet = session?.displayID else { return false }
        var ids = [CGDirectDisplayID](repeating: 0, count: 8)
        var count: UInt32 = 0
        CGGetOnlineDisplayList(8, &ids, &count)
        let mac = ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 } ?? CGMainDisplayID()
        return CGDisplayBounds(tablet).midX > CGDisplayBounds(mac).midX
    }

    private func updateSyncLabel() {
        syncLabel.stringValue = "Speaker delay \(Int(speakerDelay)) ms"
    }

    @objc private func soundMac() {
        if let speakers = TabletOutput.speakers() { TabletOutput.select(speakers) }
        rebuildMenu()
    }
    @objc private func soundTablet() { useTabletOutput(only: true) }
    @objc private func soundBoth() { useTabletOutput(only: false) }
    private func useTabletOutput(only: Bool) {
        guard let device = TabletOutput.tablet() else {
            setStatus("Run install-audio-device.sh first")
            return
        }
        tabletOnly = only
        _ = TabletOutput.isSelected()     // remembers the speakers before switching away
        TabletOutput.select(device)
        rebuildMenu()
    }
    @objc private func toggleStereo() { stereo.toggle(); rebuildMenu() }

    private func updateLoudnessLabel() {
        loudnessLabel.stringValue = "Mac speaker level \(Int(speakerLevel)) %"
    }

    @objc private func loudnessChanged(_ slider: NSSlider) {
        speakerLevel = slider.doubleValue.rounded()
        updateLoudnessLabel()
    }

    private func addSlider(_ menu: NSMenu, _ label: NSTextField, value: Double,
                           from: Double, to: Double, action: Selector) {
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 46))
        label.removeFromSuperview()
        label.frame = NSRect(x: 20, y: 24, width: 230, height: 18)
        let slider = NSSlider(value: value, minValue: from, maxValue: to, target: self, action: action)
        slider.frame = NSRect(x: 20, y: 2, width: 220, height: 20)
        box.addSubview(label)
        box.addSubview(slider)
        let i = NSMenuItem()
        i.view = box
        menu.addItem(i)
    }

    @objc private func syncChanged(_ slider: NSSlider) {
        speakerDelay = slider.doubleValue.rounded()
        updateSyncLabel()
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

    private func showHint(_ text: String) {
        guard status != text else { return }
        showingHint = true
        setStatus(text)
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
        if !useUSB {
            discovery.start()
            if pin.isEmpty {
                setStatus("Enter the PIN shown on the tablet")
                return
            }
            if tabletIP.isEmpty && discovery.endpoint == nil {
                waitingForDiscovery = true
                setStatus("Searching for the tablet...")
                return
            }
        }
        attempt += 1
        guard useUSB else {
            startSession()
            return
        }
        status = "Starting..."
        rebuildMenu()
        let current = attempt
        adbQueue.async {
            let ok = self.forwardUSB()
            DispatchQueue.main.async {
                guard current == self.attempt else { return }
                if ok { self.startSession() } else { self.setStatus("USB failed: check cable and USB debugging") }
            }
        }
    }

    private func startSession() {
        let typed = NWEndpoint.hostPort(host: NWEndpoint.Host(useUSB ? "127.0.0.1" : tabletIP), port: 9000)
        let found = !useUSB && tabletIP.isEmpty ? discovery.endpoint : nil
        let s = Session()
        session = s
        status = "Starting..."
        rebuildMenu()
        s.start(endpoint: found ?? typed, pin: useUSB ? nil : pin, wired: useUSB, highRefresh: highRefresh, textWidth: textWidth, onStatus: { [weak self, weak s] text in
            DispatchQueue.main.async {
                guard let self, let s, self.session === s else { return }
                self.setStatus(text)
            }
        }, onStats: { [weak self, weak s] stats in
            DispatchQueue.main.async {
                guard let self, let s, self.session === s else { return }
                self.openedSinceDrop = false     // statistics prove the tablet app is really there
                self.mainView.statsView.add(stats)
            }
        }, onInput: { [weak self, weak s] input in
            guard let self, let s, self.session === s, let id = s.displayID else { return }
            // Say why nothing happens, instead of dropping the input silently.
            if !self.touchEnabled {
                self.showHint("Turn on Touch in Diptych to use the tablet")
            } else if !self.touch.handle(input, on: id) {
                self.showHint("Allow Accessibility for Diptych, then reopen it")
            } else if self.showingHint {
                self.showingHint = false
                self.setStatus("Connected")
            }
        })
        if screensAsleep || screenLocked { s.pause() }
    }

    /// The tablet follows the Mac: blank on lock or display sleep, back on unlock.
    private func watchScreenState() {
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.screensAsleep = true
            self?.applyScreenState()
        }
        workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.screensAsleep = false
            self?.applyScreenState()
        }
        let distributed = DistributedNotificationCenter.default()
        // Delivered at once: a menu bar app is never the active one while the screen saver runs.
        for name in ["com.apple.screensaver.didstart", "com.apple.screensaver.didstop"] {
            distributed.addObserver(self, selector: #selector(screenSaverChanged(_:)),
                                    name: Notification.Name(name), object: nil,
                                    suspensionBehavior: .deliverImmediately)
        }
        distributed.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            self?.screenLocked = true
            self?.applyScreenState()
        }
        distributed.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.screenLocked = false
            self?.applyScreenState()
        }
    }

    private var tabletOff = false

    private var screenSaverRunning = false

    /// The screen saver was seen to pause the stream (probably macOS reporting a lock), but
    /// the tablet should show the screen saver like any other monitor.
    @objc private func screenSaverChanged(_ note: Notification) {
        screenSaverRunning = note.name.rawValue.hasSuffix("didstart")
        // macOS may not send the unlock notification; the timer reads the real state anyway.
        if !screenSaverRunning { screenLocked = false }
        applyScreenState()
    }

    /// Sleep, a closed lid or a loose cable remove the adb tunnel, and macOS does not always
    /// send the unlock or wake notification. So look at the real state every few seconds.
    private func checkLink() {
        let info = CGSessionCopyCurrentDictionary() as? [String: Any]
        screenLocked = info?["CGSSessionScreenIsLocked"] as? Bool ?? false
        screensAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        applyScreenState()
        watchCable()
        guard let session, useUSB, !tabletOff else { return }
        if session.connected { return }
        let openApp = !openedSinceDrop      // once per drop, so it does not keep stealing focus
        adbQueue.async {
            guard let adb = self.adbPath,
                  self.run(adb, ["forward", "tcp:9000", "tcp:9000"]) else { return }
            guard openApp else { return }
            self.openTabletApp(adb)
            DispatchQueue.main.async { self.openedSinceDrop = true }
        }
    }

    /// Connects when the tablet's cable is plugged in, not after a manual disconnect.
    private func watchCable() {
        guard useUSB, autoConnect else { return }
        adbQueue.async {
            guard let adb = self.adbPath else { return }
            let present = self.run(adb, ["get-state"])
            DispatchQueue.main.async {
                let arrived = present && !self.devicePresent
                self.devicePresent = present
                if arrived && self.session == nil && !self.tabletOff { self.connect() }
            }
        }
    }

    private func applyScreenState() {
        // With the screen saver up, only displays that are really asleep count.
        let off = screenSaverRunning ? CGDisplayIsAsleep(CGMainDisplayID()) != 0
                                     : screensAsleep || screenLocked
        guard off != tabletOff else { return }
        tabletOff = off
        fputs("tablet off=\(off) locked=\(screenLocked) asleep=\(screensAsleep) saver=\(screenSaverRunning)\n", stderr)
        guard let session else { return }
        touch.release()
        if off { session.pause() } else { session.resume() }
    }

    private func disconnect() {
        attempt += 1
        waitingForDiscovery = false
        touch.release()
        session?.stop()
        session = nil
        status = "Disconnected"
        mainView?.statsView.reset()
        rebuildMenu()
    }

    private var adbPath: String? {
        let paths = ["/opt/homebrew/share/android-commandlinetools/platform-tools/adb",
                     "/opt/homebrew/bin/adb"]
        return paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
    }

    private func openTabletApp(_ adb: String) {
        _ = run(adb, ["shell", "am", "start", "-n",
                      "app.diptych.android/.MainActivity", "--es", "mode", "usb"])
    }

    private func forwardUSB() -> Bool {
        guard let adb = adbPath else { return false }
        guard run(adb, ["forward", "tcp:9000", "tcp:9000"]) else { return false }
        // Open the tablet app in USB mode, so nothing has to be touched on the tablet.
        _ = run(adb, ["shell", "input", "keyevent", "224"])
        openTabletApp(adb)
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
    @objc private func toggleTouch() { touchEnabled.toggle(); touch.release(); rebuildMenu() }
    @objc private func textLarge() { useTextWidth(1440) }
    @objc private func textMedium() { useTextWidth(1680) }
    @objc private func textSmall() { useTextWidth(1920) }
    private func useTextWidth(_ width: Int) {
        textWidth = width
        reconnectIfActive()
        rebuildMenu()
    }
    @objc private func toggleRefresh() { highRefresh.toggle(); reconnectIfActive() }
    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
            rebuildMenu()
        } catch {
            setStatus("Open at login failed: \(error.localizedDescription)")
        }
    }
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

    func applicationWillTerminate(_ notification: Notification) {
        restoreSpeakers()
        session?.stop()
    }

    private func buildWindow() {
        mainView = MainView(frame: NSRect(x: 0, y: 0, width: 420, height: 580))
        mainView.onToggle = { [weak self] in self?.toggle() }
        mainView.onMode = { [weak self] usb in
            guard let self else { return }
            if usb { self.chooseUSB() } else { self.chooseWiFi() }
        }
        mainView.onIP = { [weak self] ip in self?.tabletIP = ip }
        mainView.onPIN = { [weak self] pin in self?.pin = pin }
        mainView.onAuto = { [weak self] on in
            self?.autoConnect = on
            self?.rebuildMenu()
        }
        mainView.onTouch = { [weak self] on in
            self?.touchEnabled = on
            self?.touch.release()
            self?.rebuildMenu()
        }
        mainView.onRefresh = { [weak self] on in
            self?.highRefresh = on
            self?.reconnectIfActive()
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
