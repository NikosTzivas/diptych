import CoreAudio

/// Is the Mac's sound output set to "Diptych Tablet", and how loud?
enum TabletOutput {
    private static let deviceUID = "app.diptych.audio.tablet"

    /// The real output that was selected last, for playing on the Mac at the same time.
    private static var lastOther: AudioObjectID?

    static func speakers() -> AudioObjectID? { lastOther ?? builtIn() }

    private static func builtIn() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return nil }
        var devices = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices) == noErr else { return nil }
        return devices.first { device in
            var transport = UInt32(0)
            _ = read(device, kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal, &transport)
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                     mScope: kAudioObjectPropertyScopeOutput,
                                                     mElement: kAudioObjectPropertyElementMain)
            var bytes = UInt32(0)
            AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &bytes)
            return transport == kAudioDeviceTransportTypeBuiltIn && bytes > 0
        }
    }

    /// nil while another output is selected, 0 while muted.
    static func gain() -> Float? {
        var device = AudioObjectID(0)
        guard read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice,
                   kAudioObjectPropertyScopeGlobal, &device) else { return nil }
        var uid: Unmanaged<CFString>?
        guard read(device, kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal, &uid),
              let name = uid?.takeRetainedValue() else { return nil }
        guard name as String == deviceUID else {
            lastOther = device
            return nil
        }
        var muted: UInt32 = 0
        var volume: Float32 = 1
        _ = read(device, kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput, &muted)
        _ = read(device, kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeOutput, &volume)
        return muted != 0 ? 0 : volume * volume      // squared feels even to the ear
    }

    private static func read<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope, _ value: inout T) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0)
        } == noErr
    }
}
