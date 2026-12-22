import CoreAudio
import Foundation

/// The Mac's sound outputs: "Diptych Tablet", the real speakers, and their volume.
enum TabletOutput {
    private static let deviceUID = "app.diptych.audio.tablet"
    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static let global = kAudioObjectPropertyScopeGlobal
    private static let output = kAudioObjectPropertyScopeOutput

    /// The real output that was selected last.
    private static var lastOther: AudioObjectID?

    static func tablet() -> AudioObjectID? {
        devices().first { uid($0) == deviceUID }
    }

    static func speakers() -> AudioObjectID? {
        let all = devices()
        if let last = lastOther, all.contains(last) { return last }
        return all.first(where: isBuiltInOutput)
    }

    /// True while the Mac's sound output is "Diptych Tablet".
    static func isSelected() -> Bool {
        var device = AudioObjectID(0)
        guard read(system, kAudioHardwarePropertyDefaultOutputDevice, global, &device) else { return false }
        if uid(device) == deviceUID { return true }
        lastOther = device
        return false
    }

    static func select(_ device: AudioObjectID) {
        var value = device
        _ = write(system, kAudioHardwarePropertyDefaultOutputDevice, global, &value)
    }

    static func isMuted(_ device: AudioObjectID) -> Bool {
        var muted: UInt32 = 0
        _ = read(device, kAudioDevicePropertyMute, output, &muted)
        return muted != 0
    }

    /// Position of the volume slider, 0...1.
    static func level(of device: AudioObjectID) -> Float {
        var value: Float32 = 1
        if !read(device, kAudioDevicePropertyVolumeScalar, output, &value) {
            _ = read(device, kAudioDevicePropertyVolumeScalar, output, &value, element: 1)
        }
        return value
    }

    static func setLevel(_ level: Float, of device: AudioObjectID) {
        var value = level
        if write(device, kAudioDevicePropertyVolumeScalar, output, &value) { return }
        // Some devices only have a volume per channel.
        _ = write(device, kAudioDevicePropertyVolumeScalar, output, &value, element: 1)
        _ = write(device, kAudioDevicePropertyVolumeScalar, output, &value, element: 2)
    }

    /// What a slider position means as a factor on the samples, following the speakers' own curve,
    /// so the tablet gets louder and quieter in the same steps as the Mac.
    static func gain(level: Float, curveOf speakers: AudioObjectID?) -> Float {
        guard level > 0 else { return 0 }
        if let speakers {
            for element: UInt32 in [kAudioObjectPropertyElementMain, 1] {
                var decibels = level      // goes in as a position, comes back in dB
                if read(speakers, kAudioDevicePropertyVolumeScalarToDecibels, output,
                        &decibels, element: element) {
                    return min(1, powf(10, decibels / 20))
                }
            }
        }
        return level * level
    }

    private static func devices() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: global,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var found = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &found) == noErr else { return [] }
        return found
    }

    private static func uid(_ device: AudioObjectID) -> String? {
        var value: Unmanaged<CFString>?
        guard read(device, kAudioDevicePropertyDeviceUID, global, &value),
              let name = value?.takeRetainedValue() else { return nil }
        return name as String
    }

    private static func isBuiltInOutput(_ device: AudioObjectID) -> Bool {
        var transport = UInt32(0)
        _ = read(device, kAudioDevicePropertyTransportType, global, &transport)
        var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                 mScope: output,
                                                 mElement: kAudioObjectPropertyElementMain)
        var bytes = UInt32(0)
        AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &bytes)
        return transport == kAudioDeviceTransportTypeBuiltIn && bytes > 0
    }

    private static func read<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope, _ value: inout T,
                                element: UInt32 = kAudioObjectPropertyElementMain) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        var size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0)
        } == noErr
    }

    private static func write<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                 _ scope: AudioObjectPropertyScope, _ value: inout T,
                                 element: UInt32 = kAudioObjectPropertyElementMain) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        let size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &value) {
            AudioObjectSetPropertyData(id, &address, 0, nil, size, $0)
        } == noErr
    }
}
