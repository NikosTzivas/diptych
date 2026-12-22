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
    private var width = 1920
    private var height = 1200
    private var pendingResize: DispatchWorkItem?
    private(set) var connected = false
    private var wired = true
    private var refresh = 60
    private var onStatus: (String) -> Void = { _ in }

    var displayID: CGDirectDisplayID? { display?.displayID }

    func start(endpoint: NWEndpoint, pin: String?, wired: Bool, highRefresh: Bool,
               onStatus: @escaping (String) -> Void,
               onStats: @escaping (LinkStats) -> Void,
               onInput: @escaping (RemoteInput) -> Void) {
        self.wired = wired
        self.refresh = wired && highRefresh ? 120 : 60
        self.onStatus = onStatus

        let descriptor = CGVirtualDisplayDescriptor()
        descriptor.setDispatchQueue(DispatchQueue.main)
        descriptor.name = "Diptych Display"
        descriptor.maxPixelsWide = 2560
        descriptor.maxPixelsHigh = 2560   // room for portrait modes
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
        settings.hiDPI = 0
        settings.modes = [CGVirtualDisplayMode(width: numericCast(width), height: numericCast(height),
                                               refreshRate: CGFloat(refresh))]
        return display?.apply(settings) ?? false
    }

    /// Starts (or restarts) capture, then opens a fresh connection so the tablet gets a new decoder.
    private func beginCapture() {
        stopCapture()
        let g = generation
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard g == self.generation, !self.cancelled, !self.paused,
                  let id = self.display?.displayID else { return }
            do {
                let (stream, counter) = try await startCapture(
                    displayID: id, width: self.width, height: self.height,
                    fps: Int32(self.wired ? self.refresh : 30),
                    bitrate: self.wired ? (self.refresh > 60 ? 40_000_000 : 25_000_000) : 5_000_000,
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

    /// A stream that was already running can go black when the screen saver starts,
    /// while a new one sees it, so start over.
    func restartCapture() {
        guard !paused, !cancelled, display != nil else { return }
        beginCapture()
    }

    private func stopCapture() {
        generation += 1
        counter?.stop()
        stream?.stopCapture(completionHandler: nil)
        counter = nil
        stream = nil
    }

    /// The tablet reports the size of its window: full screen, upright or one half of a split screen.
    /// The display takes the same shape at 3/4 of the pixels (2560 x 1600 becomes 1920 x 1200).
    private func tabletResized(_ w: Int, _ h: Int) {
        pendingResize?.cancel()     // dragging the split divider sends many sizes
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.cancelled else { return }
            let newWidth = min(max(w * 3 / 4 / 8 * 8, 640), 2560)
            let newHeight = min(max(h * 3 / 4 / 8 * 8, 600), 2560)
            guard abs(newWidth - self.width) > 16 || abs(newHeight - self.height) > 16 else { return }
            self.width = newWidth
            self.height = newHeight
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
