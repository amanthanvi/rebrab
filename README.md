# Rebrab

A free, open-source menu bar manager for Apple silicon Macs running **macOS 27.2 or later**.

**[Download Rebrab 1.2.0](https://github.com/amanthanvi/rebrab/releases/download/v1.2.0/Rebrab-1.2.0.dmg)** · [Website and demo](https://amanthanvi.github.io/rebrab/) · [Release notes](CHANGELOG.md) · [Verify your download](docs/VERIFYING_RELEASES.md) · [Source with dependencies](https://github.com/amanthanvi/rebrab/releases/download/v1.2.0/Rebrab-1.2.0-source.tar.gz)

[![A sample Mac menu bar with eight hidden items revealed in a row below it](site/rebrab.jpg)](https://amanthanvi.github.io/rebrab/)

Keep the icons you use all day in **Visible**. Move occasional tools into **Hidden**, and put the
rest in **Always Hidden**. Click Rebrab to bring the hidden row back, or type an app’s name
in **Search**. When the menu bar runs out of space, the **Rebrab Bar** opens beneath it.
[Watch the 24-second demo](https://amanthanvi.github.io/rebrab/rebrab.mp4).

## Get started

1. Open the disk image, drag **Rebrab** to **Applications** and eject the disk image.
2. Quit other menu bar managers and open Rebrab from Applications. Allow **Accessibility**
   so Rebrab can find, hide and show items.
3. Open **Settings → Layout** and drag one app from Visible to Hidden. Click Rebrab’s icon
   to bring it back. [Follow the illustrated demo](https://amanthanvi.github.io/rebrab/#main)
   or [read the setup guide](docs/GETTING_STARTED.md).

Layout access is optional and lets Rebrab rearrange items. Screen Recording adds pictures of
the actual menu bar items. Without it, Rebrab uses app icons. See [permissions](docs/PERMISSIONS.md)
for the file pickers and optional features.

## Switching from Bartender

Quit Bartender first. During Rebrab setup, choose **Import…** and check the preview.
**Review Profiles** shows the layouts you saved. Choose **Apply** when you’re ready.
Imported triggers start off. You can assign your own profile shortcuts, displays and Spaces
after setup. [Switching guide and feature map](docs/SWITCHING_FROM_BARTENDER.md)

## Make it yours

- Assign a [shortcut](docs/SHORTCUTS.md) to open the Rebrab Bar at your pointer.
- Save a profile for your desk and another for your laptop. Link them to connected displays, a Space or a Focus. Rebrab also imports layouts from Ice and SaneBar.
- Set a trigger to show an icon when your battery runs low. Zen Mode pauses triggers.
- Build a widget with a memory graph, a weather reading or a one-click action. Use [AppleScript](docs/APPLESCRIPT.md) to open an item or apply a profile.
- Open the [notch tray](docs/GETTING_STARTED.md#use-the-notch-or-floating-capsule) for music, audio, device status, weather, meetings, Clipboard History, files and coding agents. There’s a floating capsule for displays without a notch.
- [Move your settings](docs/FILE_LOCATIONS.md#move-your-settings-to-another-mac) in one file, or share selected preferences and layouts through a folder you choose.

Rebrab has no account, subscription or telemetry. Release notes ship in the app.
In **About → More**, [check for updates](docs/VERSIONS.md) and verify the download.
[Network access](docs/NETWORK.md) explains the optional checks, widget requests,
weather forecasts and missing cover searches.
Only run scripts you trust. Automatic script choices expire when their module restarts.

## Limits and recovery

Rebrab relies on macOS behavior that can change with an OS update. Several icons from one app
can hide together. Standard hiding can also hide system indicators and icons for apps running
outside Applications. During some transitions macOS can briefly reveal hidden items.
For sensitive work, share a single window. [Known limitations and fixes](FREQUENT_ISSUES.md)

**Before uninstalling**, quit other menu bar managers and choose **Restore Original Layout and
Quit…** in Rebrab’s icon menu if offered. This can undo manual changes made after the layout
was saved. If restoration fails, keep Rebrab and the recovery files and follow the
[recovery and removal guide](docs/RESET_AND_UNINSTALL.md).

## Build and contribute

Use Xcode 27.2 and the [build and test guide](docs/DEVELOPMENT.md) to compile without
a developer account. The Xcode project and scheme retain the upstream name `Thaw`.
The app includes English, German, Spanish, French, Japanese, Brazilian Portuguese and
Simplified Chinese. Other translations are partial and fall back to English.

[Contributing](CONTRIBUTING.md) · [Architecture](docs/ARCHITECTURE.md) · [Security and private reports](SECURITY.md) · [Release process](docs/RELEASING.md) · [Corresponding source](docs/SOURCE_DISTRIBUTION.md)

## License and credits

Rebrab is a modified version of [Thaw](https://github.com/thaw-app/Thaw) 3.0.0-alpha.15,
which began as [Ice](https://github.com/jordanbaird/Ice). Rebrab implements menu bar control
in its own open-source code. It is licensed under the [GNU General Public License version 3 only](LICENSE).
See [NOTICE](NOTICE) for attribution and [credits](CREDITS.md) for translators.
