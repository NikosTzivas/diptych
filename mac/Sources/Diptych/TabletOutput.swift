import CoreAudio

/// Is the Mac's sound output set to "Diptych Tablet", and how loud?
enum TabletOutput {
    private static let deviceUID = "app.diptych.audio.tablet"

    /// 0 while another output is selected or the sound is muted.
    static func gain() -> Float {
        var device = AudioObjectID(0)
        guard read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice,
                   kAudioObjectPropertyScopeGlobal, &device) else { return 0 }
        var uid: Unmanaged<CFString>?
        guard read(device, kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal, &uid),
              let name = uid?.takeRetainedValue(), name as String == deviceUID else { return 0 }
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
