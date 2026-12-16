# Rebrab URI Schemes & Deep Linking

Trigger Rebrab actions and read/write settings from `rebrab://` URLs. Use it with Raycast, Alfred, Shortcuts, or shell scripts.

Rebrab registers its scheme in `Info.plist` (`CFBundleURLTypes`, from the `REBRAB_URL_SCHEME` build setting):
- Signed builds, Rebrab and Rebrab Dev, register `rebrab://`. With both installed, macOS opens one of them, so test against a single installed build.
- Unsigned builds, Rebrab Test, register `rebrab-test://`, so a test build never takes a link meant for the signed app.

The examples use `rebrab://`.

## rebrab:// URL Scheme

### Supported Actions

| URL                               | Action                | Description                              |
| --------------------------------- | --------------------- | ---------------------------------------- |
| `rebrab://toggle-hidden`            | Toggle Hidden Section | Shows/hides the hidden menu bar section; during Zen Mode it only hides |
| `rebrab://toggle-always-hidden`     | Toggle Always-Hidden  | Shows/hides the always-hidden section; during Zen Mode it only hides |
| `rebrab://search`                   | Open Search Panel     | Displays the menu bar item search panel; during Zen Mode it only closes an open panel, since Search lists hidden items |
| `rebrab://search?query=…&layout=…`  | Open Search, Prefilled | Opens the panel with `query` in the field and, for this showing only, in `layout` (`extended` lists every item at once, `compact` waits for a letter). Either parameter alone is enough. Needs Settings URI on and an approved app, like the other routes that carry data; a bare `rebrab://search` needs neither. Turned away during Zen Mode, before anyone is asked, and again if Zen Mode began while the approval dialog was up |
| `rebrab://toggle-swap`              | Toggle Swap           | Trades the shown and hidden items; a second call trades them back. During Zen Mode only the trade back runs |
| `rebrab://toggle-thawbar`           | Toggle Rebrab Bar       | Toggles the Rebrab Bar on the active display and saves it; needs Settings URI on and an approved app |
| `rebrab://toggle-application-menus` | Toggle App Menus      | Shows/hides application menus            |
| `rebrab://toggle-zen-mode`          | Toggle Zen Mode       | Turns Zen Mode on or off. Zen Mode locks reveal gestures and conceals sections until toggled back (see below) |
| `rebrab://toggle-layout-editor`     | Toggle Layout Editor  | Opens or closes the Layout editor; during Zen Mode it only closes, since Layout shows every item |
| `rebrab://item-hints`               | Item Hints            | Puts a letter under every menu bar item; typing a letter opens that item |
| `rebrab://open-settings`            | Open Settings         | Opens the Rebrab settings window           |
| `rebrab://authorize`                | Authorize App         | Triggers auth dialog to grant an app whitelist access to settings |

### During Zen Mode

Zen Mode [pauses Triggers](#how-zen-mode-pauses-triggers) and releases that module’s holds.
Approved external apps can still use `apply-profile`, which can run profile scripts.
See [Zen Mode and screen sharing](../FREQUENT_ISSUES.md#zen-mode-and-screen-sharing).

Rebrab’s own hotkeys, icon, Search, group folders and Bar still let you reveal items at
the Mac. External reveal actions can only hide or close items during Zen Mode.
`toggle-hidden` and `toggle-always-hidden` hide what is out and otherwise do nothing, `search` and
`toggle-layout-editor` only close what is open, and `toggle-swap` only trades back. The log says "Zen is on". `toggle-zen-mode`,
`toggle-application-menus`, `item-hints` (it labels only what is shown) and `open-settings` work as always. Hovering,
scrolling, clicking and ⌘-dragging in the menu bar show nothing either; a click on empty bar space or a scroll down still
closes a section.

A request let in just before Zen Mode began shows nothing after: a plain `reveal-item`, `reveal-section` or `search` with
text approved while Zen Mode began is turned away, and a Touch ID or password prompt for a reveal answered after Zen Mode
began unlocks nothing. Two things already under way when Zen Mode begins are left to finish. An item opened on its own,
from Search, the Rebrab Bar or a `reveal-item` link, stays until its usual timer runs out: about 15 seconds, the
`tempShowInterval` setting, and longer while its menu is open. A swap in force stays, and `toggle-swap` trades it back; a
swap not yet in force when Zen Mode begins never takes effect.

No Menu Bar Access dialog comes up during Zen Mode. `list-items`, `dump-items`, `activate-item` and `proxy-press` from
an app that would be asked are turned away first, with a "Zen Mode is on" HUD (once per app in 10 seconds) and no callback; the log says `reason=zen-active`.
The List Menu Bar Items shortcut action fails the same way and says Zen Mode is on. An app you allowed before Zen Mode
began, and Rebrab's own modules, keep reading the list as before; an Allow given in a dialog that was up when Zen Mode
began counts for nothing, and the dialog for List Menu Bar Items closes when Zen Mode begins. From any app, `activate-item` and `proxy-press` open
only an item already on show in the menu bar: for any other item `activate-item` answers `zenModeOn`, with the same HUD,
and `proxy-press` presses nothing. During Zen Mode `proxy-press` never presses an app's item through its process, only
its one listed item, and only when that item is on show. A move out of a locked section, by `move-item` or in Layout,
whose Touch ID or password prompt is answered after Zen Mode began moves nothing; make it again.

### Usage Examples

```bash
open "rebrab://toggle-hidden"
open "rebrab://search"
open "rebrab://open-settings"
```

```swift
NSWorkspace.shared.open(URL(string: "rebrab://search")!)
```

```applescript
tell application "System Events"
    open location "rebrab://toggle-hidden"
end tell
```

### Raycast Integration

Quicklink: create one with link `rebrab://toggle-hidden` and assign a hotkey (e.g. `⌃⌥⌘H`).

Script command with a dropdown:

```bash
#!/bin/bash

# @raycast.schemaVersion 1
# @raycast.title Rebrab Actions
# @raycast.mode silent
# @raycast.argument1 { "type": "dropdown", "placeholder": "Action", "data": [{"title": "Toggle Hidden", "value": "toggle-hidden"}, {"title": "Search", "value": "search"}, {"title": "Settings", "value": "open-settings"}] }

open "rebrab://${1}"
```

### Alfred Workflow

Add an `Open URL` object with `rebrab://toggle-hidden` and connect it to a hotkey trigger.

## Info.plist URLs

The [Info.plist](../Thaw/Resources/Info.plist) keys keep their upstream names.

| Key                                   | Value                                 | Description                          |
| ------------------------------------- | ------------------------------------- | ------------------------------------ |
| `ThawRepositoryURL`                   | `https://github.com/amanthanvi/rebrab-macos`             | GitHub repository                    |
| `ThawChangelogURL`                    | `https://raw.githubusercontent.com/amanthanvi/rebrab-macos/main/CHANGELOG.md` | Changelog reference. Rebrab 1.1.0 reads bundled notes locally. |
| `ThawMenuBarItemSpacingExecutableURI` | `file:///usr/bin/env`                 | Executable path for spacing commands |

## System URLs

macOS Settings URLs Rebrab opens:

| URL                                                                             | Opens                     |
| ------------------------------------------------------------------------------- | ------------------------- |
| `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility` | Accessibility settings    |
| `x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture` | Screen Recording settings |
| `x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles`      | Full Disk Access, the alternative to picking the layout file |
| `x-apple.systempreferences:com.apple.ControlCenter-Settings.extension`         | Menu Bar settings, where each app's menu bar switch is |
| `x-apple.systempreferences:com.apple.Focus`                                     | Focus settings, for the profile Focus filter |
| `x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=<bundle ID>` | Rebrab's notification settings |

## Settings URI

Read and write Rebrab settings via `rebrab://` URLs, gated by a security whitelist.

### Security Model

1. Feature toggle: Settings URI is off by default. Turn it on in **Settings → Privacy → Apps that change settings → Let apps change settings**
2. Whitelist: only approved apps can modify settings
3. First-time authorization: new apps trigger a confirmation dialog with app name and permissions. Apps can proactively request authorization via `rebrab://authorize` without reading or writing settings
4. Silent failures: unauthorized requests fail without user interruption
5. Signature pinning: the sending app is identified by its own code signature, not only by its bundle ID. An approval is tied to the app's signing team, or for an app signed without a team, to that exact build, so a rebuilt unsigned app is asked again
6. Diagnostics: `rebrab://proxy-press` and `rebrab://dump-items` need the same switch, and ask you every time in a dialog of their own, whatever the list says (an approved app is asked too). `dump-items` writes its report to `~/Library/Logs/Rebrab` (keeping at most 5 dumps for at most 2 days, or the log retention if shorter) and sends the report path only to a `callback` whose URL scheme the requesting app handles itself, never to a web address. **Save…** in Troubleshooting writes only to the chosen file, and **Export** omits item dumps from the diagnostics archive

### Supported Settings Keys

#### Global Settings (All Displays)

| Key                                       | Type | Description                                  |
| ----------------------------------------- | ---- | -------------------------------------------- |
| `autoRehide`                              | Bool | Hide shown items again; `false` is Never in Hide items again |
| `showOnClick`                             | Bool | Show hidden items when clicking the menu bar |
| `showOnHover`                             | Bool | Show hidden items on hover                   |
| `showOnScroll`                            | Bool | Show hidden items on scroll                  |
| `showAlwaysHiddenOnIconDoubleClick`       | Bool | Double-click the Rebrab icon to show always-hidden items (default: true) |
| `useThawBarOnlyOnNotchedDisplay`          | Bool | New displays get the Bar only if notched       |
| `showAppIconsInThawBar`                   | Bool | Show each item's app icon beside it in the Rebrab Bar (default: false) |
| `thawBarLocationOnHotkey`                 | Bool | For a section shortcut, `true` means “Centered on the pointer” and `false` means “Use Location”. The dedicated [Bar at the pointer shortcut](SHORTCUTS.md#set-a-keyboard-shortcut) ignores this setting |
| `lockThawBarPosition`                     | Bool | Keep the Rebrab Bar where it opens; `false` lets you drag it by its background (default: true) |
| `openHiddenItemsInMenuBar`                | Bool | Show an item opened from the Rebrab Bar or search in the menu bar and open its menu under its icon |
| `hideApplicationMenus`                    | Bool | Hide application menu titles                 |
| `enableDesktopMenuHiding`                 | Bool | Cover the Finder's menu titles while the desktop is frontmost |
| `enableAlwaysHiddenSection`               | Bool | Enable the always-hidden section             |
| `enableSecondaryContextMenu`              | Bool | Option-right-click shows alternate menu      |
| `showAllSectionsOnUserDrag`               | Bool | Reveal all sections during drag              |
| `showMenuBarTooltips`                     | Bool | Show hover tooltips on menu bar items        |
| `enableMenuBarItemDescenders`             | Bool | Show a small readout below a menu bar item while the pointer rests on it |
| `enableDiagnosticLogging`                 | Bool | Enable debug logging                         |
| `customThawIconIsTemplate`                | Bool | Custom icon renders as template              |
| `showThawIcon`                            | Bool | Show the Rebrab icon in menu bar               |
| `simpleMode`                              | Bool | Show only the essential settings in Settings |
| `showSettingDescriptions`                 | Bool | Explain each setting beneath it in Settings (default: true) |
| `showDockIconWithSettings`                | Bool | Show the Dock icon while Settings is open (default: true) |
| `enableExperimentalOverflowPrevention`    | Bool | Experimental. Give hidden items extreme weights so native overflow collapses them first on notched displays. Not in Settings |
| `enableExperimentalSystemItemHiding`      | Bool | Read-only. `true` when the hiding method can hide Apple's own items |
| `alwaysUseAppIconForMenuBarItems`         | Bool | Show each item's app icon in the Rebrab Bar and Layout instead of a live screenshot |
| `enableSwapBar`                           | Bool | Show the Swap Bar, a strip under the menu bar that trades shown and hidden items in one click |
| `swapOnThawIconClick`                     | Bool | Clicking the Rebrab icon swaps shown and hidden items |
| `enableControlItemPanel`                  | Bool | Right-click the Rebrab icon for a panel of controls instead of a text menu |
| `showSpaceIndicator`                      | Bool | Add a menu bar item with the name of the current Space |
| `enableRecordingWatch`                    | Bool | Show a short notice when the camera or microphone turns on |
| `zenModeWhileRecording`                   | Bool | Turn on Zen Mode while any app uses the camera or microphone |
| `autoZenWhileSharingScreen`               | Bool | Turn on Zen Mode for macOS Screen Sharing or mirrored displays |
| `fetchReleaseNotes`                       | Bool | Reserved for automatic updates. Setting this key has no effect in Rebrab 1.1.0. |
| `showReleaseNotesAfterUpdate`             | Bool | Reserved for automatic updates. Setting this key has no effect in Rebrab 1.1.0. |

`useThawBarOnNotchOverflow` was removed: Rebrab always uses its Bar when items don't fit beside the notch, and a `set` of it is refused as an unknown key.

Older Ice-era names still work: `showIceIcon`, `customIceIconIsTemplate`, `useIceBarOnlyOnNotchedDisplay`, `iceBarLocationOnHotkey`, `useIceBar`, `iceBarLocation` and `iceBarLayout` are accepted for `showThawIcon`, `customThawIconIsTemplate`, `useThawBarOnlyOnNotchedDisplay`, `thawBarLocationOnHotkey`, `useThawBar`, `thawBarLocation` and `thawBarLayout`. Responses use the current names.

#### Double/Time Interval Settings

| Key                      | Type | Range | Description |
| ------------------------ | ---- | ----- | ----------- |
| `rehideInterval`         | Double | 1-300 seconds | The delay for After N seconds in Hide items again (default: 15) |
| `tempShowInterval`       | Double | 0-30 seconds | Keep opened items in the menu bar for: how long an item opened from search or the Rebrab Bar stays (default: 15) |
| `showOnHoverDelay`       | Double | 0-5 seconds | Delay before hover reveals items (default: 0.2) |
| `tooltipDelay`           | Double | 0-5 seconds | Delay before showing tooltips (default: 0.5) |
| `iconRefreshInterval`    | Double | 0-5 seconds | Interval between icon refreshes in panels; `0` means Off (default: 0.25) |
| `menuBarOrderFulfillmentTimeout` | Double | 1-15 seconds | How long Rebrab waits for the system to apply a menu bar reorder before it carries on (default: 3). The Layout setting for it is hidden because the timeout has no effect on macOS 27 |

Values outside the valid range are clamped to the nearest boundary.

#### Enum Settings

| Key            | Type | Valid Values | Description |
| -------------- | ---- | ------------ | ----------- |
| `rehideStrategy` | String/Int | `smart` (0), `timed` (1), `focusedApp`/`focused_app` (2) | Hide items again: When I click elsewhere (`smart`), After N seconds (`timed`) or When I switch apps (`focusedApp`) (default: smart) |
| `settingsAppearance` | String/Int | `system` (3), `light` (0), `dark` (1), `black` (2) | How Settings and onboarding look. `system` follows macOS. Black is dark on pure black, for OLED displays |

The older `blackSettingsBackground` Boolean still works. `true` chooses Black. `false` changes Black back to System and leaves the other appearances as they are.

#### Per-Display Settings

These settings affect specific displays. For writes, the **Scope** column applies when `display` is omitted or empty. Set `display=<UUID>` to target a connected display or a disconnected display with a saved configuration. Writes with a malformed or unknown UUID have no effect. A read for an unknown display returns an error in the callback.

| Key                      | Type | Scope | Description |
| ------------------------ | ---- | ----- | ----------- |
| `useThawBar`              | Bool | Active display only | Enable/disable Rebrab Bar on the display with the active menu bar |
| `useThawBarForAlwaysHidden` | Bool | All displays without Rebrab Bar | Open only the always-hidden section in the Rebrab Bar, leaving hidden items to expand inline |
| `thawBarLocation`         | String | All displays with Rebrab Bar enabled | Where the Rebrab Bar opens: `dynamic` (Pointer or Rebrab icon), `mousePointer` (Under the pointer), `thawIcon` or `iceIcon` (Under the Rebrab icon), `leftAligned` (Left edge) or `rightAligned` (Right edge). Numbers 0 to 4 work too |
| `alwaysShowHiddenItems`  | Bool | All displays without Rebrab Bar | Show hidden items inline when Rebrab Bar is disabled |
| `thawBarLayout`           | String | All displays with Rebrab Bar enabled | Rebrab Bar layout: `horizontal` (`0`), `vertical` (`1`), or `grid` (`2`) |
| `gridColumns`            | Int | All displays with Rebrab Bar enabled | Maximum items per row in grid layout (2 to 10) |
| `thawBarItemScale`       | Double | All displays with Rebrab Bar enabled | How large the Rebrab Bar draws items: 0.6 to 1, where 1 is the menu bar's size |
| `thawBarContents`         | String | All displays with Rebrab Bar enabled | What the Rebrab Bar lists: `hidden` (Hidden's items, the default) or `hiddenAndVisible` (Hidden's items, then a divider and the Visible items a click on the menu bar reaches now). A forced open on a display whose Bar is off lists Hidden only |
| `itemSpacingOffset`      | Double | Active display only | Menu bar item spacing for the display, from -16 to 16 points; applied when it has the active menu bar. A link can't ask first, so while **When spacing changes** is set to **Ask before restarting menu bar apps**, the value is saved and each app picks it up when it next starts |

Find display UUIDs in System Settings → Displays, or via `system_profiler SPDisplaysDataType`.

### Settings URL Format

**Send commands that need approval from `rebrabctl` or your own running app.** Rebrab cannot approve `/usr/bin/open` as a sender. The actions in the first table that need no approval still work with `open`; `rebrab://authorize`, `rebrab://toggle-thawbar` and a `rebrab://search` with `query` or `layout` don't.

For the shell examples, put `rebrabctl` on your `PATH` or use its full path. Build it from [the ThawCtl package](../packages/ThawCtl) with `swift build --package-path packages/ThawCtl --product rebrabctl`. Start a signed copy of Rebrab and turn on **Settings → Privacy → Apps that change settings → Let apps change settings**. Replace the example UUIDs with your display's UUID.

Set a boolean:

```text
rebrab://set?key=<setting>&value=<true|false>
```

```bash
rebrabctl set autoRehide=true
rebrabctl set useThawBar=true --display 37D8832A-2D66-02CA-B9F7-8F30A301B230
```

Toggle a boolean:

```text
rebrab://toggle?key=<setting>
```

```bash
rebrabctl toggle-setting autoRehide
rebrabctl toggle-setting useThawBar --display 37D8832A-2D66-02CA-B9F7-8F30A301B230
```

Set a non-boolean (enum, double, location, layout) with `rebrab://set`:

```bash
rebrabctl set thawBarLocation=mousePointer
rebrabctl set thawBarLayout=grid
rebrabctl set gridColumns=5
rebrabctl set rehideInterval=10
rebrabctl set showOnHoverDelay=0.5
rebrabctl set rehideStrategy=timed  # or rehideStrategy=1
```

### Authorizing an App

An external app can ask for settings approval without reading or writing settings by sending `rebrab://authorize`. If you want to approve the CLI first, run:

```bash
rebrabctl authorize
```

To approve your own app, send the request from that running app:

```swift
import AppKit

NSWorkspace.shared.open(URL(string: "rebrab://authorize")!)
```

After you choose **Allow**, send the read or write from the same sender. Opening the URL only hands the request to Rebrab.

- If the app is already whitelisted: silent no-op.
- If not whitelisted: shows the authorization dialog with app name, bundle ID, and signing info. After approval, the app can use all settings URIs. The four that press or read other apps' menu bar items (`activate-item`, `list-items`, `proxy-press` and `dump-items`) ask separately, in a dialog that says which it is; see "What this protects against" below.
- The dialog makes approving the harder answer: **Deny** is the default button (Return) and Escape also denies, **Allow** needs a click, and Allow stays disabled for the first second after the dialog appears, so a keystroke meant for another app cannot approve it. Only a click on Allow approves.
- The dialog is limited, so a program that keeps asking can't wear you down:
  - Only one is up at a time, and no two open within 3 seconds of each other, an Allow included.
  - After you Deny an app it gets no dialog for 60 seconds. The wait before any dialog for an app you haven't approved grows with every refusal in a row (3 seconds, then 10, 30 and 60 seconds, then 5 minutes), until you allow an app (which keeps the 3-second pause), or add or remove an approval in Privacy (which ends it too). Opening Privacy, or changing the stored list from outside, resets nothing.
  - A request from another login session (an SSH session, say), or one whose session can't be read, raises no dialog on the console. A tool that claims to come with macOS says so in the dialog only when Apple signed it.
  - Shells and script hosts (`sh`, `bash`, `python`, `node`, `osascript`, `nc` and the like) and pass-through tools (`/usr/bin/open`, Script Editor, Automator and its command-line tool) can't be approved, since approving one would approve whatever it is fed. Shortcuts can be: it runs shortcuts you wrote, and its dialog says any shortcut you run can use it. An app is judged by its signing identifier, a bare tool by its executable name too. An entry made for one earlier is no longer honoured, and Privacy says so.
  - A malformed request, one naming a setting that doesn't exist or can't be written, or one with a value that doesn't parse or a display that isn't known, is dropped before any dialog.
  - **Nothing the sender wrote is in the title or the text.** Its name, identifier and path are in labels of their own that never wrap and cut a long value in the middle, each cleaned first (invisible and control characters, quotes and look-alikes removed, the length capped; an identifier shows only letters, digits, dots, dashes and underscores). An unsigned program's path is shown, a program that comes with macOS says so, and when a different program is using the identifier of one you approved before, the dialog says so. For a command-line tool such as `rebrabctl`, it adds "Any program you run can use this tool to control Rebrab." For Shortcuts and the `shortcuts` command-line tool, it adds "Any shortcut you run can use this to control Rebrab." The Menu Bar Access dialog ends each warning with "to do the same."
  - On this path the dialog stays up until you answer, even if the sender has gone.
- Approving an automation app that runs commands or scripts for other programs passes your approval on to everything it runs for, so approve one only if you trust what it runs.
- **What this protects against, and what it doesn't.** The dialog protects against a program that only sends a `rebrab://` link. A program running as you can add itself to the list of approved apps by writing Rebrab's preferences, with no dialog. That gives it the settings, reveal, layout and profile routes, and it can turn the reveal lock off, since the lock is a preference too. Pressing other apps' menu bar items (which opens a menu, or does what a click on the item does, such as turning something on or off) and reading their names and text need your approval in a separate dialog that says which it is: once per Rebrab launch for `activate-item` and `list-items` (the approval ends when Rebrab quits, when your Mac locks, sleeps or switches to another user, or when you turn off "Let apps change settings", choose End Menu Bar Access Now, add or remove an approved app in Privacy, or reset all settings), and every time for `proxy-press` and `dump-items`. Rebrab's own modules, signed by its team, aren't asked. No route chooses a command in a menu or types. A dump is saved in `~/Library/Logs/Rebrab`, where every program you run can read it. Settings › Privacy shows how each approved app is identified (its signing team, or that exact build) and marks a row that doesn't match the app installed under its identifier: remove any you didn't approve, and leave the switch off unless you use it. [ADR 0017](adr/0017-accept-a-same-user-writable-approval-list-gate-the-menu-bar-deputy-in-memory.md) records this decision.

- Privacy waits for Rebrab to confirm an approval edit, the switch, or End Menu Bar Access Now, each of which ends Menu Bar Access first. A dialog that is up when that happens is withdrawn. See [the approval settings](PERMISSIONS.md#who-may-change-settings-through-a-link) for which dialogs each withdraws, Reset and recovery after a lost reply.

`rebrabctl authorize`, `set`, `toggle-setting` and the other commands that need an approved sender stay running for about three seconds after macOS accepts the URL. Rebrab looks the sender up when the event arrives, and a process that has already exited can't be looked up (the app logs "Cannot identify the sender" and does nothing). The tool then prints `sent: <url>; Rebrab will ask for approval if needed`. That line means only that the URL was handed over: it doesn't say anything was approved or changed. If Rebrab is too busy to read the event within the wait, the request is still ignored and logged.

Those commands go to the running signed build (the release build, else the `.dev` build) and never start one: with none running, `rebrabctl` prints `not running` and exits 69. The commands that need no sender (`search`, `open-settings`, `toggle-hidden`, `toggle-always-hidden`, `toggle-application-menus`, `toggle-zen-mode` and `toggle-layout-editor`) still start Rebrab when it isn't running. `toggle-thawbar` and `toggle-setting` need an approved sender, so they never do. `rebrabctl` refuses to run as root (exit 77): Rebrab's approvals belong to the person who runs it.

### Getting Settings (Read Operations)

Read settings via `rebrab://get`. Provide a response mechanism: a `callback` URL (recommended, receives full data) or `broadcast=true` (acknowledgement only).

For security, full settings data is only sent via callback. `broadcast=true` returns only an acknowledgement.

Use the RebrabCtl companion app (built with `bash packages/ThawCtl/build.sh`) or send the request from your own running, approved app. Register a callback scheme in your app's Info.plist, handle the incoming URL and keep the app running until the reply arrives. Replace `myapp` below with your scheme. The `rebrabctl` CLI has no callback handler.

```swift
import AppKit

NSWorkspace.shared.open(URL(string: "rebrab://get?key=all&callback=myapp://rebrab-response&requestId=abc123")!)
NSWorkspace.shared.open(URL(string: "rebrab://get?key=autoRehide&callback=myapp://rebrab-response")!)
NSWorkspace.shared.open(URL(string: "rebrab://get?key=useThawBar&display=37D8832A-2D66-02CA-B9F7-8F30A301B230&callback=myapp://rebrab-response")!)
NSWorkspace.shared.open(URL(string: "rebrab://get?key=displays&callback=myapp://rebrab-response")!)
NSWorkspace.shared.open(URL(string: "rebrab://get?key=display&display=37D8832A-2D66-02CA-B9F7-8F30A301B230&callback=myapp://rebrab-response")!)
```

With **Let apps change settings** on, the app version is readable without approval. For callback delivery, the request must come from a live running app that declares its own custom callback scheme in its signed `Info.plist` (never `/usr/bin/open`, web or messaging schemes, LaunchServices handler fallbacks, or `rebrab://` / `rebrab-test://`). If both `callback` and `broadcast=true` are supplied and the callback is refused, the request fails without falling back to broadcast.

```swift
NSWorkspace.shared.open(URL(string: "rebrab://get?key=version&callback=myapp://rebrab-response&requestId=abc123")!)
```

From Terminal or scripts, use `broadcast=true` (which needs no sender identification and returns `appVersion` in the acknowledgement):

```bash
open "rebrab://get?key=version&broadcast=true&requestId=abc123"
```

#### Response shapes

All-settings (via callback):

```json
{
  "requestId": "abc123",
  "status": "success",
  "data": {
    "appVersion": {"value": "1.2.3", "build": "42"},
    "global": {
      "autoRehide": {"value": true, "type": "boolean"},
      "rehideInterval": {"value": 5.0, "type": "double", "range": {"min": 1, "max": 300}},
      "rehideStrategy": {"value": "timed", "rawValue": 1, "type": "enum", "validValues": {"smart": 0, "timed": 1, "focusedApp": 2}}
    },
    "displays": {
      "37D8832A-2D66-02CA-B9F7-8F30A301B230": {
        "name": "Built-in Retina Display",
        "isConnected": true,
        "isPrimary": true,
        "hasNotch": true,
        "resolution": "2560x1600",
        "useThawBar": true,
        "useThawBarForAlwaysHidden": false,
        "thawBarLocation": "mousePointer",
        "thawBarLayout": "horizontal",
        "gridColumns": 6,
        "thawBarItemScale": 1.0,
        "itemSpacingOffset": 0,
        "alwaysShowHiddenItems": false
      }
    }
  }
}
```

Single setting:

```json
{
  "requestId": "uuid",
  "status": "success",
  "key": "autoRehide",
  "data": {"value": true, "type": "boolean"}
}
```

Displays:

```json
{
  "requestId": "uuid",
  "status": "success",
  "data": {
    "displays": [
      {
        "uuid": "37D8832A-...",
        "name": "Built-in Retina Display",
        "isConnected": true,
        "isPrimary": true,
        "hasNotch": true,
        "resolution": "2560x1600",
        "useThawBar": true,
        "useThawBarForAlwaysHidden": false,
        "thawBarLocation": "mousePointer",
        "thawBarLayout": "horizontal",
        "gridColumns": 6,
        "thawBarItemScale": 1.0,
        "itemSpacingOffset": 0,
        "alwaysShowHiddenItems": false
      }
    ]
  }
}
```

Broadcast (ack only; `key=version` also includes `appVersion`):

```json
{
  "requestId": "abc123",
  "status": "ack",
  "message": "Use callback URL to receive full settings data"
}
```

Broadcast for `key=version`:

```json
{
  "appVersion": {"build": "42", "value": "1.2.3"},
  "message": "Use callback URL to receive full settings data",
  "requestId": "abc123",
  "status": "ack"
}
```

Error:

```json
{
  "requestId": "uuid",
  "status": "error",
  "error": "Display not found",
  "details": "UUID: INVALID-UUID"
}
```

#### Response mechanisms

Callback URL (recommended): Rebrab opens `yourapp://rebrab-response?data=<url-encoded-json>` with the full payload. Your app must implement a URI handler. Rebrab never opens a callback URL without verifying the sender's code signature and blocks its own URL schemes (`rebrab://`, `rebrab-test://`, and the current build's scheme) globally on all callbacks. Public `key=version` callbacks deliver only to the live running sending app when it declares that custom scheme in its signed `Info.plist`, and refuse web and messaging schemes.

The callback goes to the copy of your app that sent the request when that copy declares the callback's scheme in its signed Info.plist. If that copy has quit, no callback is sent: the scheme's registered handler could be another copy with the same bundle ID, which opening it would start. A callback in a scheme the sending app doesn't declare goes to the scheme's registered handler, which must carry the sender's signature. Rebrab's own modules are launched with `THAW_HOST_PID`, the launching Rebrab's process ID, and receive host push events (profile switches, active-profile updates, and host-quitting notices) only over Rebrab's authenticated local socket, which admits solely team-signed modules bundled inside `<Rebrab.app>/Contents/Library/Modules/` (never standalone or unsigned copies). A module Rebrab launched quits when that process ends, however it ends, so a Rebrab stopped by a signal or a crash leaves none of them running. A module Rebrab took over instead, one already running because it was opened by hand, by LaunchServices or by an older build, may not quit with it. A module inside a Rebrab bundle talks only to that Rebrab; a standalone module talks to the copy that launched it, else to the first one running; either way the module first checks the running Rebrab's own signature, by its process, against an Apple-issued certificate for the module's team, so Finder tags, labels or a custom icon on the app don't stop it. The code that checks out must be the app at that bundle's place, signed with Rebrab's identifier. Only a module whose running code checks out and names no team at all (an ad-hoc test build) trusts its enclosing Rebrab for outbound `rebrab://` requests without that team check; the host event socket itself remains team-only. A module whose own running code doesn't check out, or names a team its signature can't back, trusts no Rebrab. Every callback opens its app in the background, so a reply never brings that app to the front.

If Rebrab.app is overwritten or deleted on disk while it runs, the running copy no longer matches its files, so its signature no longer checks out (or its code can no longer be found). From then on a module checking that copy refuses it, and a module from that bundle that hasn't yet read its own signature trusts no Rebrab. A module that had already checked that copy keeps sending to it. Each refusal is logged with its reason. If the old bundle is moved aside instead, to the Trash or by an updater, the running copy still checks out while its files exist, now at their new place, so the place checks decide: a module inside a Rebrab bundle talks only to the Rebrab at its own enclosing place (otherwise it logs that no Rebrab is running), and any module refuses a copy whose running code isn't at the place macOS reports for it. A copy accepted this way is still the signed code it was. This lasts until Rebrab restarts from the new files, which starts the modules it launches again.

Distributed notification (ack only): Rebrab broadcasts on `DistributedNotificationCenter`, notification name `com.amanthanvi.rebrab.settingsURIGetResponse`. Returns only an acknowledgement (plus `appVersion` when `key=version`), not full settings data.

```swift
NSWorkspace.shared.open(URL(string: "rebrab://get?key=all&broadcast=true&requestId=abc123")!)
```

#### Testing from Terminal (Debug builds only)

Use `rebrabctl` for terminal testing. A Debug build can also take a manual `bundleId` when it cannot identify the sender, for example if `/usr/bin/open` exits before Rebrab checks it:

```bash
open "rebrab://set?key=showOnHover&value=true&bundleId=com.example.test"
```

If Rebrab identifies `/usr/bin/open`, it refuses the request. A manual sender has no code signature, so each request needs fresh approval and rate limits can suppress the prompt. Release builds ignore `bundleId`.

### Launcher Operations

Five operations let a launcher list, drive and arrange menu bar items and profiles. They use the same `callback`, `broadcast`, and `requestId` parameters as `rebrab://get`. External apps need the feature switch on. `list-profiles`, `apply-profile`, and `move-item` use the settings approval list in Privacy. The first eligible `list-items` and `activate-item` requests ask separately for Menu Bar Access to read or press items. That consent lasts in memory until Rebrab quits or clears it, for example when the Mac locks or sleeps, you switch users, edit the list in Privacy, or turn on a reveal lock. A `list-items` with neither `callback` nor `broadcast`, or an `activate-item` with no `item-id`, is dropped before anyone is asked. During Zen Mode nobody is asked: a request that would be is turned away (see During Zen Mode).

Floe (`com.thaw.floe`) and Rebrab's own module apps can use these routes without the feature switch or a dialog when Rebrab verifies them as built-in senders signed by its team.

| URL | Parameters | Description |
| --- | ---------- | ----------- |
| `rebrab://list-items` | `callback` or `broadcast` | Menu bar items that can be activated |
| `rebrab://activate-item` | `item-id` | Presses an item, revealing it first if hidden: opens its menu, or does what a click on it does |
| `rebrab://list-profiles` | `callback` or `broadcast` | Saved profiles and which one is active |
| `rebrab://apply-profile` | `profile-id` | Applies a saved profile and waits for its layout |
| `rebrab://move-item` | `item-id` (repeatable), `section`, optional `after-id` | Moves items into a section as a drop in Layout does |

Send these from the app that handles the callback. Use the item and profile IDs returned by the list calls in place of the examples:

```swift
NSWorkspace.shared.open(URL(string: "rebrab://list-items?callback=myapp://rebrab-response&requestId=1")!)
NSWorkspace.shared.open(URL(string: "rebrab://activate-item?item-id=com.example.app%3AItem-0&callback=myapp://rebrab-response&requestId=2")!)
NSWorkspace.shared.open(URL(string: "rebrab://list-profiles?callback=myapp://rebrab-response&requestId=3")!)
NSWorkspace.shared.open(URL(string: "rebrab://apply-profile?profile-id=1B4E28BA-2FA1-11D2-883F-0016D3CCA427&callback=myapp://rebrab-response&requestId=4")!)
```

`item-id` is an `id` from `list-items`, percent-encoded; `profile-id` is an `id` from `list-profiles`. The actions run with or without a response mechanism. The lists need one.

Responses use the `rebrab://get` envelope plus an `operation` field. `data` always carries a `version` (currently `1`); fields may be added without changing it. As with `rebrab://get`, the full response goes only to the callback, and `broadcast=true` returns an acknowledgement.

`list-items`:

```json
{
  "requestId": "1",
  "operation": "list-items",
  "status": "success",
  "data": {
    "version": 1,
    "items": [
      {"id": "com.example.app:Item-0", "name": "Example", "section": "hidden", "bundleId": "com.example.app"}
    ]
  }
}
```

`section` is `visible`, `hidden`, or `alwaysHidden`. `bundleId` is omitted when the owner is unknown. Items come in the order
Layout lists them, section by section, each labelled with the section Layout lists it in: while Always Hidden is off, its
items read `hidden`. An item caught mid-move is listed once.

`activate-item`:

```json
{
  "requestId": "2",
  "operation": "activate-item",
  "status": "success",
  "data": {"version": 1, "itemId": "com.example.app:Item-0", "outcome": "completed", "reactionObserved": true}
}
```

| `outcome` | `status` | Meaning |
| --------- | -------- | ------- |
| `completed` | `success` | The press or click was delivered. `reactionObserved` says whether the app was then seen opening a menu or window; an item that acts without opening one reports `false` |
| `itemUnavailable` | `error` | No actionable item has that identifier, for example because its app quit |
| `permissionMissing` | `error` | Rebrab lacks Accessibility permission |
| `activationFailed` | `error` | The item is present but did not respond to any activation method |
| `zenModeOn` | `error` | Zen Mode is on and the item isn't on show in the menu bar, so nothing was pressed (see During Zen Mode) |

`list-profiles`:

```json
{
  "requestId": "3",
  "operation": "list-profiles",
  "status": "success",
  "data": {
    "version": 1,
    "activeProfileId": "1B4E28BA-2FA1-11D2-883F-0016D3CCA427",
    "profiles": [
      {"id": "1B4E28BA-2FA1-11D2-883F-0016D3CCA427", "name": "Work", "isActive": true}
    ]
  }
}
```

`activeProfileId` is omitted when no profile is active. The [startup profile](SHORTCUTS.md#startup-profile)
is a separate choice in Settings. The list reports the active profile, and `apply-profile`
leaves the startup choice unchanged.

`apply-profile`:

```json
{
  "requestId": "4",
  "operation": "apply-profile",
  "status": "success",
  "data": {"version": 1, "profileId": "1B4E28BA-2FA1-11D2-883F-0016D3CCA427", "outcome": "applied"}
}
```

An `applied` outcome has status `success`. A `layoutUnverified` outcome has status `unverified` and includes a human-readable explanation in `details`. Refusals and failures have status `error`, with codes `layoutRefused`, `layoutFailed`, `interrupted`, `superseded`, `profileUnavailable`, `applyFailed`, or `profilesOff`. When an attempt ran, `data.settingsApplied` says whether its settings took effect.

Rebrab's own Triggers module adds `profile-episode=<UUID>` to `apply-profile`, so the apply counts as one automatic switch: the same episode sent again doesn't apply the profile a second time. Rebrab honours it only from that module, verified as a built-in sender signed by its team; from anyone else it's ignored and the request applies as a manual one. A reply to such a request carries the episode in `data.profileEpisode`. When Rebrab couldn't read the bar to back it up first, the reply has `data.retryPending: true` and Rebrab tries once more when the bar is next readable; a second reply with the same `requestId` then gives the retry's outcome, `superseded` if the retry was dropped.

An error response puts a stable code in `error` and a readable explanation in `details`. A failed action that produced an outcome can include it in `data`. An early refusal such as `permissionMissing` for `move-item` has no `data`. The common codes include `invalidRequest` (a missing required parameter) and `permissionMissing` (for example when Accessibility is off for `list-items` or `move-item`):

```json
{
  "requestId": "2",
  "operation": "activate-item",
  "status": "error",
  "error": "itemUnavailable",
  "details": "No actionable menu bar item has this identifier",
  "data": {"version": 1, "itemId": "com.example.app:Item-0", "outcome": "itemUnavailable"}
}
```

`move-item`:

```text
rebrab://move-item?item-id=<id>[&item-id=<id>...]&section=<visible|hidden|alwaysHidden>[&after-id=<id>]
```

```swift
NSWorkspace.shared.open(URL(string: "rebrab://move-item?item-id=com.example.app%3AItem-0&section=hidden&callback=myapp://rebrab-response&requestId=5")!)
NSWorkspace.shared.open(URL(string: "rebrab://move-item?item-id=com.example.a%3AItem-0&item-id=com.example.b%3AItem-0&section=visible&after-id=com.example.c%3AItem-0")!)
```

`item-id` is an `id` from `list-items`, percent-encoded. Repeat it to move several items in one call; they keep the order given. `section` is matched without regard to case. Without `after-id`, the items go to the right end of the section. With `after-id`, they go directly to the right of that item as the Layout pane shows the section. `after-id` must already be in the target section and must not be one of the moved items.

Rebrab checks every item before it moves any. If one is unknown, is one of Rebrab's own control items, belongs to a group whose other members aren't listed too, or can't go to that section, the whole call is refused and `details` names that item. Groups move as a whole, as in Layout, so list every member to move one. `alwaysHidden` is refused while that section is turned off. The items then move in one pass, the same way a drop in Layout does, so the bar is laid out once. Rebrab counts the move as a user edit, so automatic layout passes waiting at the time give way to it.

```json
{
  "requestId": "5",
  "operation": "move-item",
  "status": "success",
  "data": {"version": 1, "itemIds": ["com.example.app:Item-0"], "section": "hidden", "outcome": "moved"}
}
```

`afterId` is included when `after-id` was given. `outcome` is `moved` (Rebrab recorded the new order and started applying it; as with a drop in Layout, the bar can take a moment to catch up), `unchanged` (the items were already there), or one of these error codes:

| Code | Meaning |
| ---- | ------- |
| `invalidRequest` | No `item-id`, no or an unknown `section`, an item listed twice, or `after-id` naming a moved item |
| `itemUnavailable` | No item in Layout has that identifier |
| `itemNotMovable` | A control item, a group member listed without the rest of its group, or an item that cannot go to that section |
| `sectionDisabled` | The target section is turned off |
| `anchorUnavailable` | `after-id` is not in the target section |
| `notApplied` | A move to Visible was saved, but the bar still did not show the new order after about eight seconds, so `move-item` waits that long before answering. Moves to other sections do not wait and answer `moved` |
| `moveRefused` | The move path declined the move, for example because an item quit in the meantime or macOS would not assign it |
| `permissionMissing` | Rebrab lacks Accessibility permission |

`move-item` is not available in reduced mode.

A callback is a response, not a command. Any app can open your callback URL, so accept one only when its `requestId` and `operation` match a request you sent and are still waiting on, and never act on a callback beyond completing that request.

### Showing One Item

`rebrab://reveal-item` shows one hidden item without opening its section. Pass exactly one of `item-id` (an `id` from `list-items`) or `bundle` (an app with a single item). The item hides again on its own after a short delay, the same way an item opened from the Rebrab Bar does.

With `hold=true` (only the literal `true` counts), the item stays shown until the same app sends `rebrab://release-item` with the same `item-id` or `bundle`. A bundle in `release-item` is matched against the items that app holds. Several apps can hold one item; it hides once the last of them releases it. Clicking the item, or Rebrab showing it for another reason, leaves it shown while it is held. Holds end when Rebrab quits, and a module's holds end when the module stops running. Removing the app in Privacy, turning off **Let apps change settings** or Reset All Settings ends its holds too. A hold shows the item as a reveal of its own, so its end leaves a reveal made by a click, Search or an icon change to run out on its own timer. The [Triggers module](#how-zen-mode-pauses-triggers) also uses this route, with extra checks.

During Zen Mode a request without `hold=true` is turned away at once, with no dialog or
callback. The log says `reason=zen-active`. A hold from an approved external app stays
registered but shows nothing. If the hold is still active when Zen ends, the item can return.

Both URLs pass the same feature toggle and whitelist as the settings URLs, need macOS 27, and send no callback.

For a one-shot reveal from the shell, use your item ID:

```bash
rebrabctl reveal-item --item-id "com.example.app:Item-0"
```

To hold the reveal, send this from an approved app:

```swift
NSWorkspace.shared.open(URL(string: "rebrab://reveal-item?item-id=com.example.app%3AItem-0&hold=true")!)
```

When your app is ready to let go, have it send:

```swift
NSWorkspace.shared.open(URL(string: "rebrab://release-item?item-id=com.example.app%3AItem-0")!)
```

### Keeping the Hidden Section Open

`rebrab://reveal-section?section=hidden` shows the hidden section. With `hold=true` (only the literal `true` counts) it stays open until the same app sends `rebrab://release-section?section=hidden`, and the automatic rehide leaves it alone meanwhile. Several apps can hold it; it closes once the last one lets go. Only `hidden` is accepted for now.

A hold shows Hidden on the menu bar itself, including on a display set to use the Rebrab Bar.
It leaves the front app’s menus in place. A wide menu or the notch can still cover held items.

- **Always Hidden** still closes normally. If it closes automatically, Hidden can reopen
  under the hold, unless you closed Hidden by hand beforehand or the reveal lock refuses
  it. This includes closes when a grant expires, the Mac locks, sleeps or changes users,
  a display sleeps, or you turn on the lock. A locked section stays closed without asking.
  If Hidden was yours before Always Hidden opened, it remains yours when it returns.
  Closing Always Hidden yourself closes both.
- **Zen Mode** suspends an external app’s hold, including a hold requested during Zen.
  A `reveal-section` without `hold=true` gets no dialog or callback. The log records
  `reason=zen-active`. When Zen ends, only a current hold can reveal Hidden again.
  Rebrab can also restore a section you had open in the Bar as a panel.
  The [Triggers module](#how-zen-mode-pauses-triggers) releases its holds during Zen.
- **A Bar panel or folder** takes priority. A hold waits behind it without keeping it open.
  When the panel closes automatically, on an outside click or because a new panel replaces
  it, the hold can reveal Hidden once the last panel closes, subject to Zen and the lock.
- **Closing by hand** keeps Hidden closed until another hold begins. This includes Esc,
  the toggle, its hotkey, Rebrab’s icon, a click or downward scroll on empty menu bar
  space, a second click on a folder icon and the hidden-items snippet’s Hide button.
- **The last release** closes only a section the hold opened. A section you opened,
  reopened or asked to show while held stays open, as does Always Hidden opened over it.
  Removing the sender in Privacy, turning off **Let apps change settings**, resetting all
  settings or quitting either app ends the sender’s hold.

Both URLs use the settings feature switch and approval list. Neither sends a callback.

To hold the section open, send this from an approved app:

```swift
NSWorkspace.shared.open(URL(string: "rebrab://reveal-section?section=hidden&hold=true")!)
```

When your app is ready to let go, have it send:

```swift
NSWorkspace.shared.open(URL(string: "rebrab://release-section?section=hidden")!)
```

### Following the Active Profile

Rebrab no longer broadcasts profile switches, active-profile changes, or host-quitting notices over `DistributedNotificationCenter` (`<host>.module.profile.*` and `<host>.module.hostQuitting` were removed). Rebrab's bundled modules (`Scripts`, `Triggers`, and `Widgets`) receive those events exclusively over Rebrab's authenticated per-host local socket, where both peers verify each other's kernel audit token (`LOCAL_PEERTOKEN`) and Apple-anchored signing team and bind the peer to a bundled copy inside `<Rebrab.app>/Contents/Library/Modules/`.

External tools or scripts that previously observed `<Rebrab's bundle ID>.module.profile.active` should migrate to the approval-gated `rebrab://list-profiles` route or the **List Menu Bar Profiles** App Intent. Under [ADR 0017](adr/0017-accept-a-same-user-writable-approval-list-gate-the-menu-bar-deputy-in-memory.md), the authenticated socket closes forged notifications from both sandboxed apps (which could post payload-free `hostQuitting` and readiness notices) and unsandboxed same-user apps (which could forge switch payloads and active-profile broadcasts), while same-user preference files remain writable by unsandboxed processes of the same user.

### How Zen Mode pauses Triggers

The bundled Triggers module waits for Rebrab to confirm the current Zen state and hold
list over the authenticated socket. A disconnect or a change in Zen state invalidates
old readings and requests. In Zen Mode the module stops checking conditions, including
script conditions. Rebrab releases the module’s item and section holds and refuses new
trigger requests. When the module resumes, it checks conditions again. Timed reveals
keep their original deadlines.

The module adds `trigger-epoch` to `apply-profile` and hold requests. It also sends
`trigger-revision` for holds. Rebrab checks the sending process and the current connection
after the usual sender checks. A new hold needs a matching, eligible entry in the current
list and a successful reveal request. Synchronizing the list alone can only retain,
shorten or release holds.

Rebrab checks a trigger’s profile request again before applying it, including on a retry.
A switch already applying can finish. The Scripts module cancels pending and running
tasks for that trigger’s profile scripts, but it can’t undo work a script has done.
Switches from other sources and their scripts are independent. A macOS Focus alone
doesn’t pause Triggers.

A switch back after a condition clears, **End Override** or a standalone Triggers quit
includes `trigger-restore-request`, the ID of the confirmed switch it would undo. Rebrab
binds that ID to the current selection and checks it again after preflight. A newer choice
takes priority, even if you choose the same profile. Reapplying the same layout after a
spacing change or a menu bar scan keeps the original override. Disconnecting the module
ends its authority to restore. A new connection learns which profile is active.

### Trigger Drafts From an Import

A Bartender import can add up to 50 triggers, **all switched off**. The preview lists
unsupported rules and explains why Rebrab skipped them. Review the drafts in **Triggers**
before enabling them. A draft waits if the module is off or can’t save its rules.

- Older rules can show items while one app is running, the Mac is on battery power
  or Wi-Fi is on but disconnected. The power rule ignores any saved slider position.
  Disconnection needs no network name or location grant. Rules filtered to a specific
  network are skipped.
- Bartender 7’s newer rules can combine up to 50 conditions using **all** or **any**.
  Each checks whether an app is running or the battery level is above or below
  a threshold from 1% to 99%.
- A rule can show up to 50 identified items or switch to one preset in the same import.
  Rebrab keeps the choice to restore the previous profile or keep the new one. A preset
  must match uniquely, and Rebrab must confirm the new profile IDs before queuing a
  switch. A missing item or unsupported condition skips the whole rule.
- Rebrab skips duplicate rules. The comparison uses conditions and action, including
  the profile ID and restore choice. Names and item order don’t distinguish rules.

#### How the module receives drafts

Rebrab writes JSON data to `ImportedTriggerDraftsV1` in its own defaults domain.
The key name stays the same. The current payload is `{"version": 2, "rules": [...]}`.
Each rule has a UUID `id`, `combination`, `conditions`, one `action` and `isEnabled`.
Both processes also read version 1 app-running rules with `appBundleID`, `appName`
and `targets`. Both force every draft off regardless of its stored value.

After adding drafts, Rebrab posts `<Rebrab bundle ID>.module.triggers.drafts` with no
payload. The module checks the key on this notification and at launch. Any process
running as the same user can write the key or post the notification. Neither can
activate a draft through this channel. The format has no script action or condition.

`ImportedTriggerDraftLimits` and `ImportedTriggerDraftBatch` in ThawModuleKit enforce
the limits on both sides.

- The reader loads the data before checking its size. It ignores batches over 256 KiB,
  unreadable batches and unknown versions, then checks the first 50 records individually.
  Malformed records are discarded. The writer trims new drafts from the end to fit and
  reports dropped drafts.
- Names and item IDs are limited to 300 Unicode scalars, excluding control, line separator
  and direction-changing characters. Item IDs use `bundleID:title`. Bundle IDs start with
  an ASCII letter or digit and use at most 255 ASCII letters, digits, dots, hyphens or
  underscores.
- Import stops adding to the module’s list at 200 saved triggers. Deferred drafts wait for
  a later read. After saving, the module checks that the bytes are unchanged before
  updating or clearing the key. A second import between that check and the write can be
  lost. Repeat the missing import from the sheet.

### Telling Modules About Spaces

The Triggers module's "desktop is showing" condition needs to know which Space each display shows. Rebrab reads that through private window server calls, so the call stays in Rebrab and the module gets a report instead.

A module asks for it with `rebrab://watch-spaces` and says it is done with `rebrab://unwatch-spaces`. Both go through the same Settings URI switch and sender approval as the hold routes, so another process can neither start nor stop the reports. Rebrab also forgets a module's request when the module quits, and the module asks again when Rebrab launches. Removing the app in Privacy, turning off **Let apps change settings** or Reset All Settings ends its watch: a change already waiting to be reported then reaches no one, and modules still watching keep getting the shared report.

Rebrab answers by posting `<Rebrab's bundle ID>.module.spaces.report` on `DistributedNotificationCenter`: at once, then each time the active Space changes (`NSWorkspace.activeSpaceDidChangeNotification` and the window server's own events) or a Space is made or removed, while any module is watching. Nothing polls, and nothing is posted while none is. User info is two strings, `version` and `report`. The report is a JSON object with, for each display, its UUID, its name, the numbers of its desktops and the number of the one it shows. It holds no Space ID, label or app name. Its `version` is 1. A change a reader could misread raises it, and a module treats a report of a version it doesn't know as missing, so its conditions read unknown.

Only the report is a broadcast, so any process can read it. It holds display UUIDs and names and the desktop numbers. This is accepted: any process of the same user can read the same UUIDs and names through public CoreGraphics and NSScreen calls, so the broadcast gives away nothing it couldn't already get.

Any process of the same user can also post a forged report, and the module believes it until the next real one. The next real one comes on the next Space change, on wake (the module asks again then), or when a module launches or asks again. Until then a forged report can make a Space condition read wrongly, so it can fire a Space trigger's actions, including a profile switch. This is an accepted same-user risk: a process of the same user can already edit the trigger store directly. Nothing a forger posts can start or stop the real reports.

A Space's ID changes at every login, so a module must not save one. It matches a desktop by its display's UUID and its number on that display, which survive a restart while the desktops keep their order. With displays sharing their Spaces the window server names the one display "Main", and Rebrab reports the main screen's UUID in its place.

### Now Playing for the Widgets module

A widget's Now playing step shows the title, the artist or whether it is playing. The Widgets module asks Rebrab for them with `rebrab://watch-now-playing?fields=title,artist,playing` and says it is done with `rebrab://unwatch-now-playing`. `fields` is any subset of `title`, `artist` and `playing` (the file's `isPlaying`); a request with no `fields`, an empty one or any other name is refused, never taken as all three.

Unlike every other route, these two are for one sender alone: the Widgets module, by its exact bundle ID (`<Rebrab's bundle ID>.module.widgets`) and a signature from Rebrab's own team. Anyone else, an approved app included, is refused with no dialog and no approval is stored, whatever the Settings URI switch says. Each watch belongs to the process that sent it, from its audit token (or its sender PID when there is none); a request without one is refused. A watch ends with its process: Rebrab keeps a process source for each watcher, keyed by the process's ID and start time, since macOS posts no quit notification for a background app. A second watch from the same process replaces its fields, and a process that exits, or a module that quits, takes only its own watch.

Rebrab answers by writing `~/Library/Caches/<Rebrab's bundle ID>/nowPlaying.plist`, a binary property list, and by nothing else: no broadcast and no callback. It holds `version`, `state` (`off`, `idle` or `track`), `reason` with `off` (`moduleOff`, `suiteOff` or `keptOffAfterCrash`), `title`, `artist` and `isPlaying` with `track` and only for the fields asked for, and the nested `host` dictionary with Rebrab's process ID and start time, so a module uses it only if both match the Rebrab that launched it. It is written at once when the first watch arrives, when the fields change and when Now Playing starts or goes off, and at most once a second for a change of title, artist or whether it is playing. It is deleted when the last watcher goes, at quit, and at the next launch if a crash left it. Nothing is written while no one watches.

The file is hygiene, not a boundary: any process of the same user can write a forged one, so the module cleans the text, reads the file only when it is the user's own regular file with no group or other access, and only ever shows what it reads.

### Raycast Settings Integration

Run a signed copy of Rebrab with **Let apps change settings** on. Put `rebrabctl` on the Raycast script's `PATH` or replace it below with its full path. Run `rebrabctl authorize` and approve the tool before using the command.

```bash
#!/bin/bash

# @raycast.schemaVersion 1
# @raycast.title Toggle Rebrab Setting
# @raycast.mode silent
# @raycast.argument1 { "type": "dropdown", "placeholder": "Setting", "data": [{"title": "Auto-Rehide", "value": "autoRehide"}, {"title": "Hover Reveal", "value": "showOnHover"}, {"title": "Rebrab Bar", "value": "useThawBar"}] }

rebrabctl toggle-setting "${1}"
```

### Whitelist Management

Manage authorized apps in **Settings → Privacy → Apps that change settings**:

- Each allowed app is listed with its icon and name, with the switch on or off
- **Remove** revokes an app's access, with the switch on or off, and ends its reveal holds and Spaces watches. **Remove again**, for an app whose row went from the list before Rebrab confirmed, ends whatever access the app still had, or says nothing was left
- **Choose App…** adds an app before it asks, while **Let apps change settings** is on in the app
- **Add Rebrab (Test)** adds the running build itself (Debug builds only), on the same terms
- **End Menu Bar Access Now** ends the grants you gave apps and Shortcuts to press or read menu bar items, leaving the list and the switch as they are

### Error Handling

Settings URI requests fail silently when the feature is disabled, the requesting app is not whitelisted (and the user denied authorization), the setting key is invalid, or the boolean value is not `true`/`false`/`1`/`0`/`yes`/`no`. Check Rebrab's diagnostic logs for details.

#### get-appearance

`rebrab://get-appearance?callback=<url>[&requestId=<id>]` returns the menu bar appearance resolved for the current color scheme, so a partner app can match it.

```
{"requestId":"5","operation":"get-appearance","status":"success",
 "data":{"version":1,"colorScheme":"dark","shape":"full","hasRoundedShape":true,"hasShadow":true,
  "border":{"color":{"red":0,"green":0,"blue":0,"alpha":1},"width":1,"style":"solid"},
  "tint":{"kind":"solid","opacity":0.2,"color":{"red":0,"green":0,"blue":0,"alpha":1}},
  "background":{"kind":"none","opacity":1}}}
```

- `shape` is `none`, `full`, `split` or `notch`.
- A fill's `kind` is `none`, `solid`, `gradient`, `glass`, `adaptive` or (tint only) `adaptiveGradient`. The adaptive kinds follow the wallpaper and carry no color. `color` is present for `solid` and for colored glass, `stops` (each with `color` and `location` from 0 to 1) and `angle` (degrees: 0 runs top to bottom, 90 leading to trailing) for `gradient`, and `glassStyle` (`regular`, `clear`, `liquid`, `dynamic`) with `glassIsColored` for `glass`.
- Colors are sRGB components from 0 to 1.
- `border` is omitted when the border is off; its `style` is `solid`, `dashed` or `dotted`.

Rebrab posts the distributed notification `com.amanthanvi.rebrab.appearanceDidChange` when the appearance changes. It carries no payload: fetch again. The values are for one color scheme, so also fetch again when the system switches between light and dark.

## Notes

- All `rebrab://` URLs work even when Rebrab is not in the foreground
- The app may activate itself depending on the action
- URL handling is case-insensitive for the host portion
- Invalid URLs are logged but silently ignored
- Settings changes via URI trigger the same UI updates as manual changes
