import AppKit

/// A small bar near the bottom of the screen that shows the display's volume for a moment.
@MainActor
final class VolumeHUD {
    private static let size = NSSize(width: 216, height: 44)

    private let panel: NSPanel
    private let icon = NSImageView(frame: NSRect(x: 16, y: 11, width: 26, height: 22))
    private let bar = LevelBar(frame: NSRect(x: 50, y: 19, width: 148, height: 6))
    private var hideTask: Task<Void, Never>?

    init() {
        let frame = NSRect(origin: .zero, size: Self.size)
        panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.ignoresMouseEvents = true
        // Panels hide when their app is not active, which Deskflip never is.
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        // Always dark, so the white bar reads on any wallpaper.
        panel.appearance = NSAppearance(named: .darkAqua)

        let background = NSVisualEffectView(frame: frame)
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.maskImage = Self.pillMask(height: Self.size.height)

        icon.imageAlignment = .alignLeft
        icon.contentTintColor = .white
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)

        background.addSubview(icon)
        background.addSubview(bar)
        panel.contentView = background
    }

    /// Shows a volume between 0 and 1 on the screen with the given name, or on the main screen.
    func show(level: Double, onScreenNamed screenName: String) {
        let percent = Int((level * 100).rounded())
        icon.image = level > 0
            ? NSImage(systemSymbolName: "speaker.wave.3.fill", variableValue: level, accessibilityDescription: "Volume \(percent)%")
            : NSImage(systemSymbolName: "speaker.slash.fill", accessibilityDescription: "Muted")
        bar.level = level

        let screen = NSScreen.screens.first { $0.localizedName == screenName } ?? NSScreen.main
        if let area = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: (area.midX - Self.size.width / 2).rounded(), y: area.minY + 72))
        }
        setAlpha(1, duration: 0)
        panel.orderFrontRegardless()

        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            setAlpha(0, duration: 0.25)
            try? await Task.sleep(for: .seconds(0.25))
            guard !Task.isCancelled else { return }
            panel.orderOut(nil)
        }
    }

    /// Goes through the animator even for an instant change, so that it replaces a fade in progress.
    private func setAlpha(_ alpha: CGFloat, duration: TimeInterval) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            panel.animator().alphaValue = alpha
        }
    }

    /// A stretchable mask that rounds the ends of the background.
    private static func pillMask(height: CGFloat) -> NSImage {
        let radius = height / 2
        let image = NSImage(size: NSSize(width: height + 1, height: height), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: 0, left: radius, bottom: 0, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// A rounded track that fills from the left.
private final class LevelBar: NSView {
    var level: Double = 0 {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        NSColor.white.withAlphaComponent(0.25).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()

        guard level > 0 else { return }
        var filled = bounds
        // Never narrower than a dot, so the lowest step stays visible.
        filled.size.width = max(bounds.height, bounds.width * min(level, 1))
        NSColor.white.setFill()
        NSBezierPath(roundedRect: filled, xRadius: radius, yRadius: radius).fill()
    }
}
