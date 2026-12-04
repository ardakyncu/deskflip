import AppKit
import ApplicationServices
import os

/// Lets the volume keys control the speakers of an external display.
///
/// A display that gets its sound over HDMI or DisplayPort has no volume control in macOS,
/// so the volume keys do nothing while it is the output device. In that case, and only
/// then, Deskflip takes the keys and sets the display's own volume over DDC/CI.
@MainActor
final class MonitorVolume {
    private static let enabledKey = "monitorVolumeKeys"
    private static let requestedPermissionKey = "requestedAccessibility"
    private static let logger = Logger(subsystem: "io.github.ardakyncu.deskflip", category: "MonitorVolume")
    /// How long the volume Deskflip knows can be trusted. After that, someone may have
    /// changed it with the display's own buttons.
    private static let trustedFor: Duration = .seconds(3)

    /// The display the keys control at the moment.
    private struct Target {
        let output: AudioOutput
        let display: DDCDisplay
        let maximum: Int
        var volume: Int
    }

    private let keyTap = MediaKeyTap()
    private let hud = VolumeHUD()
    private var permissionTimer: Timer?

    /// `nil` while macOS can handle the keys itself or the display does not answer.
    private var target: Target?
    /// The volume to return to when the mute key is pressed again.
    private var muted: (uid: String, volume: Int)?
    /// Counts the searches for a display, so that an outdated one can tell it was replaced.
    private var search = 0
    private var writer: Task<Void, Never>?
    /// When the volume was last read from the display or set by a key.
    private var lastSync = ContinuousClock.now
    /// The keys pressed while the display is asked for its volume. `nil` when it is not.
    private var waitingKeys: [MediaKeyTap.Event]?

    /// Whether the user turned the feature on. It works once `isRunning` is also true.
    var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: Self.enabledKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.enabledKey)
            update()
        }
    }

    /// Whether Deskflip is watching the volume keys.
    var isRunning: Bool { keyTap.isRunning }

    /// Whether macOS allows Deskflip to watch the volume keys.
    var hasPermission: Bool { AXIsProcessTrusted() }

    func start() {
        keyTap.handler = { [weak self] event in self?.handle(event) ?? false }

        // The display to control changes with the output device, and it has to be found
        // again after it was unplugged or asleep.
        AudioOutput.observeChanges { [weak self] in self?.findTarget() }
        let notifications = [
            (NotificationCenter.default, NSApplication.didChangeScreenParametersNotification),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification),
        ]
        for (center, name) in notifications {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.findTarget() }
            }
        }

        update()
    }

    /// Asks macOS for the Accessibility permission, which adds Deskflip to the list in
    /// System Settings. Returns `false` if macOS will not show its own prompt, because
    /// it does so only the first time an app asks.
    func requestPermission() -> Bool {
        // The value of kAXTrustedCheckOptionPrompt, which Swift 6 cannot read safely.
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        let isFirstRequest = !UserDefaults.standard.bool(forKey: Self.requestedPermissionKey)
        UserDefaults.standard.set(true, forKey: Self.requestedPermissionKey)
        return isFirstRequest
    }

    /// Starts or stops watching the keys to match the setting and the permission.
    private func update() {
        permissionTimer?.invalidate()
        permissionTimer = nil

        if !isEnabled || !DDCDisplay.isSupported {
            keyTap.stop()
        } else if !hasPermission || !keyTap.start() {
            // macOS does not tell when the permission is granted, so look again shortly.
            keyTap.stop()
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            }
        }
        findTarget()
    }

    // MARK: - Finding the display

    /// Checks whether the output device is a display without a volume control and, if so,
    /// asks that display for its volume.
    private func findTarget() {
        search += 1
        let search = search

        guard isRunning, let output = AudioOutput.current, output.isDisplay, !output.hasVolumeControl else {
            target = nil
            return
        }
        // Keep controlling the same display while it is looked up again.
        if target?.output != output {
            target = nil
        }

        Task {
            // A display that was just plugged in or woken up can take a moment to answer.
            for attempt in 0..<3 {
                if attempt > 0 {
                    try? await Task.sleep(for: .seconds(1))
                }
                guard search == self.search else { return }
                guard let display = await DDCDisplay.find(audioDeviceUID: output.uid),
                      let volume = await display.read(DDCDisplay.volume), volume.maximum > 0
                else { continue }
                guard search == self.search else { return }

                if volume.current > 0 || muted?.uid != output.uid {
                    muted = nil
                }
                target = Target(output: output, display: display, maximum: volume.maximum, volume: volume.current)
                lastSync = .now
                return
            }
            Self.logger.info("\(output.name, privacy: .public) does not answer over DDC, leaving the volume keys to macOS")
            target = nil
        }
    }

    // MARK: - Volume keys

    private func handle(_ event: MediaKeyTap.Event) -> Bool {
        guard let target else { return false }
        let modifiers = event.modifiers.intersection([.option, .shift])
        // Option with a volume key opens Sound settings.
        guard modifiers != .option else { return false }
        guard event.isDown else { return true }

        if waitingKeys != nil {
            waitingKeys?.append(event)
        } else if ContinuousClock.now - lastSync > Self.trustedFor {
            // Without this, a key would jump back to the old volume, which can be much louder.
            waitingKeys = [event]
            Task {
                let volume = await target.display.read(DDCDisplay.volume)
                let keys = waitingKeys ?? []
                waitingKeys = nil
                // The output may have changed while the display was answering.
                guard self.target?.output == target.output else { return }
                if let volume {
                    self.target?.volume = volume.current
                    if volume.current > 0 {
                        muted = nil
                    }
                }
                lastSync = .now
                keys.forEach(apply)
            }
        } else {
            apply(event)
        }
        return true
    }

    private func apply(_ event: MediaKeyTap.Event) {
        guard let target else { return }
        switch event.key {
        case .mute:
            guard !event.isRepeat else { break }
            if let muted {
                self.muted = nil
                setVolume(muted.volume)
            } else {
                muted = (target.output.uid, target.volume)
                setVolume(0)
            }
        case .volumeUp, .volumeDown:
            // Like macOS, start from the volume before muting.
            let volume = muted?.volume ?? target.volume
            muted = nil
            setVolume(Self.step(
                from: volume,
                maximum: target.maximum,
                up: event.key == .volumeUp,
                fine: event.modifiers.isSuperset(of: [.option, .shift])
            ))
        }
    }

    /// The next volume one key press away. macOS divides the range into 16 steps, or 64
    /// with Option and Shift held, and a volume between two steps moves to the nearest one.
    static func step(from volume: Int, maximum: Int, up: Bool, fine: Bool) -> Int {
        let steps = Double(min(fine ? 64 : 16, maximum))
        let position = Double(volume) / Double(maximum) * steps
        // Volumes are whole numbers, so a step can be off by up to half a unit.
        let tolerance = 0.5 * steps / Double(maximum) + 0.001
        let next = up ? (position + tolerance).rounded(.down) + 1 : (position - tolerance).rounded(.up) - 1
        return Int((min(max(next, 0), steps) / steps * Double(maximum)).rounded())
    }

    private func setVolume(_ volume: Int) {
        guard let target else { return }
        self.target?.volume = volume
        lastSync = .now
        hud.show(level: Double(volume) / Double(target.maximum), onScreenNamed: target.output.name)

        // A held key asks for volumes faster than the display takes them, so each
        // command sends the latest one and the ones in between are skipped.
        guard writer == nil else { return }
        writer = Task {
            var sent: Int?
            while let target = self.target, target.volume != sent {
                sent = target.volume
                await target.display.write(DDCDisplay.volume, value: target.volume)
            }
            writer = nil
        }
    }
}
