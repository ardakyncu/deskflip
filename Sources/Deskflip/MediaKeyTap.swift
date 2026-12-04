import AppKit
import IOKit.hidsystem

/// Watches the volume keys and can keep them from reaching macOS.
///
/// Holding back a key means filtering the system's event stream, which macOS only
/// allows for apps with the Accessibility permission.
@MainActor
final class MediaKeyTap {
    enum Key {
        case volumeUp, volumeDown, mute
    }

    struct Event {
        let key: Key
        /// `false` when the key is released.
        let isDown: Bool
        /// Whether the press comes from holding the key down.
        let isRepeat: Bool
        let modifiers: NSEvent.ModifierFlags
    }

    /// Called for every press and release. Return `true` to keep the event from macOS.
    var handler: ((Event) -> Bool)?

    var isRunning: Bool { port != nil }

    private var port: CFMachPort?
    private var source: CFRunLoopSource?

    /// Starts watching. Returns `false` if macOS does not allow it.
    @discardableResult
    func start() -> Bool {
        guard port == nil else { return true }
        // Media keys arrive as "system defined" events, which CGEventType has no case for.
        let mask = CGEventMask(1) << NSEvent.EventType.systemDefined.rawValue
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: mediaKeyTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        self.port = port
        self.source = source
        return true
    }

    func stop() {
        guard let port else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        CFMachPortInvalidate(port)
        self.port = nil
        source = nil
    }

    /// macOS turns a tap off when it answers too slowly. Turn it back on.
    fileprivate func resume() {
        guard let port else { return }
        CGEvent.tapEnable(tap: port, enable: true)
    }

    fileprivate func handle(_ event: Event) -> Bool {
        handler?(event) ?? false
    }
}

/// Runs on the main thread, because the tap's source is on the main run loop.
private func mediaKeyTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    cgEvent: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    let unhandled = Unmanaged.passUnretained(cgEvent)
    guard let userInfo else { return unhandled }
    let tap = Unmanaged<MediaKeyTap>.fromOpaque(userInfo).takeUnretainedValue()

    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        MainActor.assumeIsolated { tap.resume() }
        return unhandled
    }

    // Subtype 8 marks the media and brightness keys. `data1` packs the key into its upper
    // 16 bits, then the state (0xA down, 0xB up) and, in the lowest bit, whether it repeats.
    guard type.rawValue == UInt32(NSEvent.EventType.systemDefined.rawValue),
          let nsEvent = NSEvent(cgEvent: cgEvent), nsEvent.subtype.rawValue == 8
    else { return unhandled }

    let data = nsEvent.data1
    let key: MediaKeyTap.Key
    switch Int32((data & 0xFFFF_0000) >> 16) {
    case NX_KEYTYPE_SOUND_UP: key = .volumeUp
    case NX_KEYTYPE_SOUND_DOWN: key = .volumeDown
    case NX_KEYTYPE_MUTE: key = .mute
    default: return unhandled
    }
    let event = MediaKeyTap.Event(
        key: key,
        isDown: (data & 0xFF00) >> 8 == 0xA,
        isRepeat: data & 0x1 == 1,
        modifiers: nsEvent.modifierFlags
    )
    return MainActor.assumeIsolated { tap.handle(event) } ? nil : unhandled
}
