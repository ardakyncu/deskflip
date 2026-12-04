import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var menu: NSMenu!
    private var naturalScrollingItem: NSMenuItem!
    private var monitorVolumeItem: NSMenuItem!
    private var openAtLoginItem: NSMenuItem!
    private let monitorVolume = MonitorVolume()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            // VoiceOver and keyboard users cannot right-click, so offer the menu as an action.
            button.setAccessibilityCustomActions([
                NSAccessibilityCustomAction(name: "Show Menu", target: self, selector: #selector(showMenuForAccessibility)),
            ])
        }

        menu = makeMenu()

        // Menu bar apps are rarely the active app, so ask for delivery even while suspended.
        // Otherwise changes made in System Settings would only arrive much later.
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(scrollDirectionDidChange(_:)),
            name: ScrollDirection.didChangeNotification,
            object: nil,
            suspensionBehavior: .deliverImmediately
        )

        monitorVolume.start()
        refresh()
    }

    // MARK: - Status item

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let wantsMenu = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        if wantsMenu {
            showMenu()
        } else {
            toggleNaturalScrolling()
        }
    }

    private func showMenu() {
        // Attach the menu only while it is open, so a left-click keeps toggling.
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
    }

    @objc private func showMenuForAccessibility() -> Bool {
        showMenu()
        return true
    }

    @objc private func scrollDirectionDidChange(_ notification: Notification) {
        refresh()
    }

    private func toggleNaturalScrolling() {
        let natural = !ScrollDirection.isNatural
        if !ScrollDirection.setNatural(natural) {
            showAlert(
                title: "Couldn't change natural scrolling",
                message: "Deskflip could not save the setting. You can still change it in System Settings."
            )
        }
        refresh()
    }

    private func refresh() {
        let natural = ScrollDirection.isNatural
        if let button = statusItem.button {
            button.image = StatusIcon.image(natural: natural)
            var toolTip = natural
                ? "Natural scrolling: On (click to turn off)"
                : "Natural scrolling: Off (click to turn on)"
            if !ScrollDirection.appliesImmediately {
                toolTip += "\nChanges apply after you log out and back in."
            }
            button.toolTip = toolTip
        }
        naturalScrollingItem.state = natural ? .on : .off
    }

    // MARK: - Menu

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self

        naturalScrollingItem = NSMenuItem(
            title: "Natural scrolling",
            action: #selector(naturalScrollingItemClicked(_:)),
            keyEquivalent: ""
        )
        naturalScrollingItem.target = self
        menu.addItem(naturalScrollingItem)

        monitorVolumeItem = NSMenuItem(
            title: "Monitor volume keys",
            action: #selector(monitorVolumeItemClicked(_:)),
            keyEquivalent: ""
        )
        monitorVolumeItem.target = self
        monitorVolumeItem.isHidden = !DDCDisplay.isSupported
        menu.addItem(monitorVolumeItem)

        openAtLoginItem = NSMenuItem(
            title: "Open at Login",
            action: #selector(openAtLoginItemClicked(_:)),
            keyEquivalent: ""
        )
        openAtLoginItem.target = self
        menu.addItem(openAtLoginItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit Deskflip",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        quitItem.target = NSApp
        menu.addItem(quitItem)

        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        refresh()
        if !monitorVolume.isEnabled {
            monitorVolumeItem.state = .off
            monitorVolumeItem.toolTip = "Let the volume keys control a display's speakers while it is the sound output."
        } else if monitorVolume.isRunning {
            monitorVolumeItem.state = .on
            monitorVolumeItem.toolTip = "The volume keys control a display's speakers while it is the sound output."
        } else {
            monitorVolumeItem.state = .mixed
            monitorVolumeItem.toolTip = "Waiting for the Accessibility permission in System Settings."
        }
        switch SMAppService.mainApp.status {
        case .enabled:
            openAtLoginItem.state = .on
        case .requiresApproval:
            openAtLoginItem.state = .mixed
        default:
            openAtLoginItem.state = .off
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        statusItem.menu = nil
    }

    @objc private func naturalScrollingItemClicked(_ sender: NSMenuItem) {
        toggleNaturalScrolling()
    }

    @objc private func monitorVolumeItemClicked(_ sender: NSMenuItem) {
        // Clicking while the permission is pending cancels, like Open at Login.
        monitorVolume.isEnabled.toggle()
        guard monitorVolume.isEnabled, !monitorVolume.hasPermission else { return }

        // macOS asks by itself, but only the first time.
        guard !monitorVolume.requestPermission() else { return }
        let openSettings = showAlert(
            title: "Allow Deskflip to use the volume keys",
            message: "Turn on Deskflip under Privacy & Security → Accessibility in System Settings.",
            buttons: ["Open System Settings", "Cancel"]
        )
        if openSettings == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openAtLoginItemClicked(_ sender: NSMenuItem) {
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled, .requiresApproval:
                // Clicking a pending registration cancels it.
                try service.unregister()
            default:
                try service.register()
            }
        } catch {
            showAlert(title: "Couldn't change Open at Login", message: error.localizedDescription)
            return
        }

        if service.status == .requiresApproval {
            let openSettings = showAlert(
                title: "Allow Deskflip to open at login",
                message: "Turn on Deskflip in the Login Items section of System Settings.",
                buttons: ["Open System Settings", "Cancel"]
            )
            if openSettings == .alertFirstButtonReturn {
                SMAppService.openSystemSettingsLoginItems()
            }
        }
    }

    // MARK: - Alerts

    @discardableResult
    private func showAlert(title: String, message: String, buttons: [String] = []) -> NSApplication.ModalResponse {
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        for button in buttons {
            alert.addButton(withTitle: button)
        }
        return alert.runModal()
    }
}
