import Foundation
import CVirtualDisplay
import ScreenCaptureKit

/// One connection: virtual display + capture + encoder + sender.
final class Session {
    private var display: CGVirtualDisplay?
    private var stream: SCStream?
    private var counter: FrameCounter?
    private var sender: Sender?
    private var cancelled = false

    func start(host: String, wired: Bool, onStatus: @escaping (String) -> Void,
               onStats: @escaping (LinkStats) -> Void) {
        let descriptor = CGVirtualDisplayDescriptor()
        descriptor.setDispatchQueue(DispatchQueue.main)
        descriptor.name = "Diptych Display"
        descriptor.maxPixelsWide = 2560
        descriptor.maxPixelsHigh = 1600
        descriptor.sizeInMillimeters = CGSize(width: 237, height: 148)
        descriptor.productID = 0x5301
        descriptor.vendorID = 0x5302
        descriptor.serialNum = 0x0001

        let display = CGVirtualDisplay(descriptor: descriptor)
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = 0
        settings.modes = [CGVirtualDisplayMode(width: 1920, height: 1200, refreshRate: 60)]
        guard display.apply(settings) else {
            onStatus("Could not create virtual display")
            return
        }
        self.display = display

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !self.cancelled else { return }
            do {
                let (stream, counter) = try await startCapture(
                    displayID: display.displayID, width: 1920, height: 1200,
                    fps: wired ? 60 : 30, bitrate: wired ? 25_000_000 : 5_000_000)
                guard !self.cancelled else {
                    counter.stop()
                    try? await stream.stopCapture()
                    return
                }
                let sender = Sender(host: host, port: 9000)
                counter.encoder.onPacket = { data, isKey in sender.send(data, isKey: isKey) }
                sender.onReady = { [weak counter] in counter?.requestKeyframe() }
                sender.onStatus = onStatus
                sender.onStats = onStats
                self.stream = stream
                self.counter = counter
                self.sender = sender
                onStatus("Waiting for tablet")
                sender.start()
            } catch {
                print("capture failed:", error)
                onStatus("Capture failed: check Screen Recording permission")
            }
        }
    }

    func stop() {
        cancelled = true
        sender?.stop()
        counter?.stop()
        stream?.stopCapture(completionHandler: nil)
        sender = nil
        counter = nil
        stream = nil
        display = nil
    }
}
