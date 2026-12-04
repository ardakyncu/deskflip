import AudioToolbox
import CoreAudio

/// The device macOS currently plays sound through.
struct AudioOutput: Equatable {
    /// The name shown in Sound settings. For a display it is the display's name.
    let name: String
    let uid: String
    /// Whether the sound travels to a display over HDMI or DisplayPort.
    let isDisplay: Bool
    /// Whether macOS can change the volume. If not, the volume keys do nothing.
    let hasVolumeControl: Bool

    private static let defaultOutputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    /// The current output device, or `nil` if there is none.
    static var current: AudioOutput? {
        var address = defaultOutputAddress
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown,
              let name = string(kAudioObjectPropertyName, of: device),
              let uid = string(kAudioDevicePropertyDeviceUID, of: device)
        else { return nil }

        let transport = number(kAudioDevicePropertyTransportType, of: device)
        return AudioOutput(
            name: name,
            uid: uid,
            isDisplay: transport == kAudioDeviceTransportTypeHDMI || transport == kAudioDeviceTransportTypeDisplayPort,
            // The volume keys drive the virtual main volume, which exists only if the
            // device has a volume control of its own.
            hasVolumeControl: hasOutputProperty(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, of: device)
                || hasOutputProperty(kAudioDevicePropertyVolumeScalar, of: device)
        )
    }

    /// Calls `handler` on the main thread whenever macOS switches to another output device.
    @MainActor
    static func observeChanges(_ handler: @escaping @MainActor () -> Void) {
        var address = defaultOutputAddress
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { _, _ in
            MainActor.assumeIsolated(handler)
        }
    }

    private static func hasOutputProperty(_ selector: AudioObjectPropertySelector, of device: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        return AudioObjectHasProperty(device, &address)
    }

    private static func string(_ selector: AudioObjectPropertySelector, of device: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private static func number(_ selector: AudioObjectPropertySelector, of device: AudioDeviceID) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }
}
