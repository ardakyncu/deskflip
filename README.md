<p align="center">
  <img src="assets/icon.png" width="128" alt="Deskflip icon">
</p>

<h1 align="center">Deskflip</h1>

<p align="center">
  One-click menu bar toggle for macOS natural scrolling,<br>
  and volume keys that work with your monitor's speakers.<br>
  For people who move between a MacBook on its own and a desk.
</p>

<p align="center">
  <a href="https://github.com/ardakyncu/deskflip/releases/latest"><img src="https://img.shields.io/github/v/release/ardakyncu/deskflip" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-blue" alt="macOS 13 or later">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/ardakyncu/deskflip" alt="MIT License"></a>
</p>

## Why

Natural scrolling feels right on a trackpad and backwards on a mouse wheel. macOS has only one setting for both: the switch in Trackpad settings and the one in Mouse settings are the same setting, so flipping one flips the other.

If you move between a MacBook on its own and a desk with a mouse, that means a trip to System Settings → Trackpad → Scroll & Zoom every time. Deskflip puts the switch in the menu bar instead: one click when you sit down at your desk, one click when you leave.

The desk often comes with a monitor as well. If its speakers are your sound output, the volume keys stop working, because macOS leaves the volume of an HDMI or DisplayPort display to the display itself. Deskflip can make the keys work again.

## Features

- **One click.** Toggles natural scrolling and applies it immediately, no logout needed.
- **Clear state.** The icon shows whether natural scrolling is on and stays in sync with System Settings.
- **Volume keys for your monitor.** Optionally lets the volume keys control the speakers of an external display, which macOS cannot do by itself.
- **Out of the way.** Lives in the menu bar with no Dock icon. Can open at login.
- **Private.** No network access, no data collection, no third-party code.

## Requirements

macOS 13 Ventura or later, on Apple silicon or Intel. Monitor volume keys need Apple silicon.

## Installation

### Download

1. Download `Deskflip-x.y.z.zip` from the [latest release](https://github.com/ardakyncu/deskflip/releases/latest).
2. Unzip it and move `Deskflip.app` to your Applications folder.
3. Open Deskflip. It appears in the menu bar.

Deskflip is open source but not notarized by Apple, so macOS blocks it the first time you open it. To allow it, go to **System Settings → Privacy & Security** and click **Open Anyway**. On macOS 14 and earlier you can also right-click the app and choose **Open**. Alternatively, run:

```bash
xattr -dr com.apple.quarantine /Applications/Deskflip.app
```

### Build from source

Requires Swift 6, included with Xcode 16 or later and with its Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/ardakyncu/deskflip.git
cd deskflip
make install
```

This builds the app, installs it to `~/Applications` and opens it. Apps you build yourself are not blocked by macOS.

## Usage

| Action | Result |
| --- | --- |
| Click the menu bar icon | Toggle natural scrolling |
| Right-click or Control-click the icon | Open the menu: Natural scrolling, Monitor volume keys, Open at Login, Quit |

A filled screen in the icon means natural scrolling is on. An outlined screen means it is off.

### Monitor volume keys

A display that gets its sound over HDMI or DisplayPort has no volume control in macOS. While it is the sound output, the volume and mute keys do nothing and the volume slider is greyed out, because macOS leaves the volume to the display.

Turn on **Monitor volume keys** in the menu and the keys change the display's own volume instead, with a small bar on screen that shows the level. As with the built-in speakers, holding Option and Shift moves in quarter steps. For any other output, such as the built-in speakers or headphones, the keys stay with macOS.

The first time, macOS asks you to allow Deskflip under **Privacy & Security → Accessibility**. Taking a key away from macOS requires that permission. Deskflip uses it for the volume and mute keys only.

It works with displays that support DDC/CI, which most monitors do. Many TVs do not, and neither do DisplayLink docks and adapters. You can still change the volume with the display's own buttons: after a pause of a few seconds, Deskflip asks the display for its volume before it acts on a key.

> [!NOTE]
> Deskflip is not signed with a developer certificate, so macOS ties the permission to one exact build. After you update or rebuild Deskflip, the keys stop working and the menu item shows a dash. Run `tccutil reset Accessibility io.github.ardakyncu.deskflip`, then turn Monitor volume keys off and on again.

## How it works

macOS stores natural scrolling in one global preference, `com.apple.swipescrolldirection`. When you click the icon, Deskflip:

1. Saves the new value with `defaults write -g com.apple.swipescrolldirection -bool YES|NO`.
2. Applies it to the running session by calling `setSwipeScrollDirection`, the same function the Trackpad and Mouse panes in System Settings use. It lives in the private `PreferencePanesSupport` framework and is loaded at runtime.
3. Posts `SwipeScrollDirectionDidChangeNotification` so other apps pick up the change.

> [!NOTE]
> Step 2 relies on a private macOS API that Apple could remove in a future release. If that happens, Deskflip still saves the setting, but it takes effect only after you log out and back in. The icon's tooltip tells you when this is the case.

With Monitor volume keys turned on, Deskflip also:

1. Asks Core Audio for the sound output device. It steps in only if that device is connected over HDMI or DisplayPort and has no volume control.
2. Catches the volume and mute keys with an event tap, before macOS handles them.
3. Sets the display's speaker volume over [DDC/CI](https://en.wikipedia.org/wiki/Display_Data_Channel), the channel in the video cable that carries a display's menu settings. Mute sets the volume to zero and remembers the level to return to.

Step 3 uses `IOAVService`, a private part of IOKit on Apple silicon. If Apple removes it, the menu item disappears and the volume keys stay with macOS.

## Uninstall

Turn off **Open at Login** if you enabled it, then quit Deskflip from its menu and delete the app. If you built it from source, `make uninstall` quits and removes it for you.

If you allowed Monitor volume keys, Deskflip stays listed under Privacy & Security → Accessibility. Select it there and click the minus button, or run `tccutil reset Accessibility io.github.ardakyncu.deskflip`.

## Alternatives

- **Shortcuts.** Recent versions of macOS include a built-in Shortcuts action that sets natural scrolling. Deskflip adds an icon that always shows the current state, one-click switching and support back to macOS 13.
- **Display volume and brightness.** [MonitorControl](https://github.com/MonitorControl/MonitorControl) controls the brightness of external displays as well as their volume, and supports more kinds of displays and connections.
- **Per-device scrolling.** If you would rather have the trackpad and the mouse scroll in different directions at the same time, take a look at [Mac Mouse Fix](https://github.com/noah-nuebling/mac-mouse-fix), [Scroll Reverser](https://github.com/pilotmoon/Scroll-Reverser) or [UnnaturalScrollWheels](https://github.com/ther0n/UnnaturalScrollWheels).

## License

Deskflip is released under the [MIT License](LICENSE).
