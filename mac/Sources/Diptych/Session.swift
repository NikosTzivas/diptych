import Foundation
import Network
import CVirtualDisplay
import ScreenCaptureKit

/// One connection: virtual display + capture + encoder + sender.
/// All methods must be called on the main thread.
final class Session {
    private var display: CGVirtualDisplay?
    private var stream: SCStream?
    private var counter: FrameCounter?
    private var sender: Sender?
    private var cancelled = false
    private var paused = false
    private var generation = 0          // invalidates capture starts that are still in flight
    private var width = 2560            // pixels sent to the tablet
    private var height = 1600
    private var tabletWidth = 2560      // the tablet window's own pixels
    private var tabletHeight = 1600
    private var textWidth = 1680        // how wide a full tablet screen is to macOS, in points
    /// The display's size in points: fewer points over the same pixels means larger text.
    private var pointsWide: Int { max(tabletWidth * textWidth / 2560 / 2 * 2, 640) }
    private var pointsHigh: Int { max(tabletHeight * textWidth / 2560 / 2 * 2, 480) }
    private var pendingResize: DispatchWorkItem?
    private(set) var connected = false
    private var wired = true
    private var refresh = 60
    private var onStatus: (String) -> Void = { _ in }

    var displayID: CGDirectDisplayID? { display?.displayID }

    func start(endpoint: NWEndpoint, pin: String?, wired: Bool, highRefresh: Bool, textWidth: Int,
               onStatus: @escaping (String) -> Void,
               onStats: @escaping (LinkStats) -> Void,
               onInput: @escaping (RemoteInput) -> Void) {
        self.wired = wired
        self.textWidth = textWidth
        if !wired { width = 1920; height = 1200 }
        self.refresh = wired && highRefresh ? 120 : 60
        self.onStatus = onStatus

        let descriptor = CGVirtualDisplayDescriptor()
        descriptor.setDispatchQueue(DispatchQueue.main)
        descriptor.name = "Diptych Display"
        descriptor.maxPixelsWide = 3840
        descriptor.maxPixelsHigh = 3840   // twice the points, also in portrait
        descriptor.sizeInMillimeters = CGSize(width: 237, height: 148)
        descriptor.productID = 0x5301
        descriptor.vendorID = 0x5302
        descriptor.serialNum = 0x0001
        display = CGVirtualDisplay(descriptor: descriptor)
        guard applyMode() else {
            onStatus("Could not create virtual display")
            return
        }

        let sender = Sender(endpoint: endpoint, pin: pin)
        sender.onReady = { [weak self] in
            DispatchQueue.main.async { self?.counter?.requestKeyframe() }
        }
        sender.onSize = { [weak self] w, h in
            DispatchQueue.main.async { self?.tabletResized(w, h) }
        }
        sender.onInput = { input in DispatchQueue.main.async { onInput(input) } }
        sender.onStatus = { [weak self] text in
            DispatchQueue.main.async { self?.connected = text == "Connected" }
            onStatus(text)
        }
        sender.onStats = onStats
        self.sender = sender
        beginCapture()
    }

    /// Sound goes to the tablet only while this is above zero.
    func setAudio(gain: Float, channel: Int?) { sender?.setAudio(gain: gain, channel: channel) }

    private func applyMode() -> Bool {
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = 1          // draw at twice the points, so text stays sharp
        settings.modes = [CGVirtualDisplayMode(width: numericCast(pointsWide), height: numericCast(pointsHigh),
                                               refreshRate: CGFloat(refresh))]
        return display?.apply(settings) ?? false
    }

    /// macOS may pick the plain 1x mode or one it remembers, so ask for the sharp one.
    private func selectSharpMode(_ id: CGDirectDisplayID) {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        guard let modes = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode],
              let mode = modes.first(where: {
                  $0.width == pointsWide && $0.height == pointsHigh && $0.pixelWidth == pointsWide * 2
              }) else {
            print("no HiDPI mode for", pointsWide, pointsHigh)
            return
        }
        CGDisplaySetDisplayMode(id, mode, nil)
    }

    /// Starts (or restarts) capture, then opens a fresh connection so the tablet gets a new decoder.
    private func beginCapture() {
        stopCapture()
        let g = generation
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard g == self.generation, !self.cancelled, !self.paused,
                  let id = self.display?.displayID else { return }
            self.selectSharpMode(id)
            do {
                let (stream, counter) = try await startCapture(
                    displayID: id, width: self.width, height: self.height,
                    fps: Int32(self.wired ? self.refresh : 30),
                    bitrate: self.wired ? (self.refresh > 60 ? 60_000_000 : 40_000_000) : 5_000_000,
                    audio: true)
                guard g == self.generation, !self.cancelled, !self.paused else {
                    counter.stop()
                    try? await stream.stopCapture()
                    return
                }
                counter.encoder.onPacket = { [weak sender = self.sender] data, isKey in
                    sender?.send(data, isKey: isKey)
                }
                counter.onAudio = { [weak sender = self.sender] pcm in
                    sender?.sendAudio(pcm)
                    SpeakerMirror.shared.play(pcm)
                }
                counter.onStopped = { [weak self] in
                    DispatchQueue.main.async {
                        guard let self, g == self.generation, !self.paused else { return }
                        self.beginCapture()
                    }
                }
                self.stream = stream
                self.counter = counter
                self.sender?.connectFresh()
            } catch {
                print("capture failed:", error)
                self.onStatus("Capture failed: check Screen Recording permission")
            }
        }
    }

    private func stopCapture() {
        generation += 1
        counter?.stop()
        stream?.stopCapture(completionHandler: nil)
        counter = nil
        stream = nil
    }

    /// The tablet reports the size of its window: full screen, upright or one half of a split screen.
    /// Over USB it gets exactly that many pixels, over Wi-Fi 3/4 of them to keep the stream light.
    private func tabletResized(_ w: Int, _ h: Int) {
        pendingResize?.cancel()     // dragging the split divider sends many sizes
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.cancelled else { return }
            let part = self.wired ? 4 : 3       // quarters
            let newWidth = min(max(w * part / 4 / 8 * 8, 640), 2560)
            let newHeight = min(max(h * part / 4 / 8 * 8, 600), 2560)
            guard abs(newWidth - self.width) > 16 || abs(newHeight - self.height) > 16 else { return }
            self.width = newWidth
            self.height = newHeight
            self.tabletWidth = w
            self.tabletHeight = h
            guard self.applyMode() else {
                self.onStatus("Could not resize the display")
                return
            }
            if !self.paused { self.beginCapture() }
        }
        pendingResize = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    /// Mac locked or its displays asleep: stop capturing and blank the tablet.
    /// The virtual display stays, so windows do not jump to the other screen.
    func pause() {
        guard !paused else { return }
        paused = true
        stopCapture()
        sender?.setAsleep(true)
        onStatus("Paused: Mac is locked or asleep")
    }

    func resume() {
        guard paused else { return }
        paused = false
        sender?.setAsleep(false)
        beginCapture()
    }

    func stop() {
        cancelled = true
        pendingResize?.cancel()
        stopCapture()
        sender?.stop()
        sender = nil
        display = nil
    }
}
