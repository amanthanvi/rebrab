# Rebrab links and command-line tool

Use `rebrab://` links to toggle a section, open Search or automate settings from
a launcher, script or app. For direct replies from a script, see
[AppleScript](APPLESCRIPT.md). For keyboard shortcuts and Control Center, see
[Shortcuts](SHORTCUTS.md).

Try this in Terminal after setup. Rebrab opens Settings without asking for
permission to change settings.

```sh
open "rebrab://open-settings"
```

The examples use the release scheme. Rebrab and Rebrab Dev both register
`rebrab://`. If you have both, macOS chooses a handler. Rebrab Test registers
`rebrab-test://` separately. For settings changes from Terminal, use the
[command-line tool](#command-line-tool) with the intended signed build running.

## rebrab:// URL Scheme

### Supported Actions

These links work without the privacy switch. They respect reveal locks.
A toggle inverts the current state, so sending one twice can undo the first.

| Link | Action |
| --- | --- |
| `rebrab://toggle-hidden` | Open or close Hidden |
| `rebrab://toggle-always-hidden` | Open or close Always Hidden when enabled |
| `rebrab://search` | Open or close [Search](SHORTCUTS.md#search-by-keyboard). Opening follows **Remember last search** |
| `rebrab://toggle-swap` | Swap shown and hidden items or swap them back |
| `rebrab://toggle-application-menus` | Hide or show the front app’s menu titles |
| `rebrab://toggle-zen-mode` | Enter or leave Zen Mode |
| `rebrab://toggle-layout-editor` | Open or close the quick layout editor |
| `rebrab://item-hints` | Toggle letter hints for opening items by keyboard |
| `rebrab://open-settings` | Open Settings |

The next links use **Settings → Privacy → Apps that change settings → Let apps change settings**.
See [authorizing an app](#authorizing-an-app) for who can send them.

| Link | Action |
| --- | --- |
| `rebrab://authorize` | Request permission to use settings links |
| `rebrab://toggle-thawbar` | Change and save the Rebrab Bar setting for the active display |
| `rebrab://search?query=clock&layout=extended` | Open Search with the given text and layout. Either parameter can be used on its own |

A nonempty `query` or a recognized `layout` requires approval. `extended` lists
items immediately. `compact` shows just the field until there’s text. A layout
override applies to this opening only. Specifying just the layout starts with
an empty field. Rebrab ignores unknown layouts. Without a usable parameter,
the link acts like bare `search` and can close an open panel.

A prefilled search replaces any open module search. It never submits text to
Clipboard History or runs a result. Check the highlighted row before pressing
Return. A match can be an app, a profile or an automation.

### During Zen Mode

Zen Mode [pauses Triggers](#how-zen-mode-pauses-triggers) and releases its holds.
Approved apps can still use `apply-profile`, which can run approved scripts.
Check the [screen sharing limits](../FREQUENT_ISSUES.md#zen-mode-and-screen-sharing)
before presenting.

- External section toggles can only close open sections. Bare `search` and
  `toggle-layout-editor` can only close open panels. `toggle-swap` can undo a
  swap. Zen Mode cancels pending swaps that haven’t taken effect.
- A prefilled search and one-time `reveal-item` or `reveal-section` requests are
  refused before approval. A pending reveal authentication can’t unlock a
  section once Zen Mode starts. Retry a pending move out of a locked section
  after Zen Mode ends.
- No new Menu Bar Access dialog appears. A request that would need one receives
  no callback. Existing read grants still work. `activate-item` can act only on
  a visible item already in view. Otherwise it returns `zenModeOn` if admitted.
  `proxy-press` can’t press a concealed item or fall back to its app process.
- `toggle-zen-mode`, `toggle-application-menus`, `item-hints` and `open-settings`
  still work. Hints only label items in view. Rebrab’s own icon, shortcuts,
  Search, folders and Bar remain available at the Mac. Hovering, scrolling,
  clicking empty space or Command-dragging won’t reveal items.
- An item already opened on its own can stay visible through its usual interval
  (`tempShowInterval`, 15 seconds by default) and while its menu remains open.
  Check the bar before sharing.

### Usage Examples

Use `open` for links that require no sender approval.

```sh
open "rebrab://toggle-hidden"
open "rebrab://search"
```

An approved app can use `URLComponents` to encode search text. In a running
AppKit app, send this from the main actor.

```swift
import AppKit

var request = URLComponents()
request.scheme = "rebrab"
request.host = "search"
request.queryItems = [
    URLQueryItem(name: "query", value: "Example Meter"),
    URLQueryItem(name: "layout", value: "compact")
]
if let url = request.url {
    NSWorkspace.shared.open(url)
}
```

For a script that must open Hidden only if it’s closed, use the
[AppleScript command](APPLESCRIPT.md#sections-and-search).

```applescript
tell application "Rebrab" to show hidden items
```

### Reduced Mode

Reduced Mode handles just four ordinary links. `rebrab://toggle-hidden` toggles
hiding for the saved apps. `rebrab://list-apps` logs the numbers of available,
hidden and shown apps. Neither needs approval or sends a reply.

`rebrab://hide-app?bundle=org.example.meter` adds an app to the saved hidden
list and turns hiding on. `rebrab://show-app?bundle=org.example.meter` removes
it from that list. Replace the example with the app’s bundle ID. These edits
require the switch and a sender already approved in the full app. Reduced Mode
doesn’t offer a new approval dialog.

### Raycast Integration

Create a Quicklink for `rebrab://toggle-hidden` and give it a hotkey such as
⌃⌥⌘H. For a choice of actions, create a script command with this dropdown.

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
The app includes the [changelog](../CHANGELOG.md).

| Key | Value | Description |
| --- | --- | --- |
| `ThawRepositoryURL` | `https://github.com/amanthanvi/rebrab` | GitHub repository |
| `ThawMenuBarItemSpacingExecutableURI` | `file:///usr/bin/env` | Executable for spacing commands |

## System URLs

Rebrab opens these panes in System Settings.

| URL                                                                             | Opens                     |
| ------------------------------------------------------------------------------- | ------------------------- |
| `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility` | Accessibility settings    |
| `x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture` | Screen Recording settings |
| `x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles`      | Full Disk Access, the alternative to picking the layout file |
| `x-apple.systempreferences:com.apple.ControlCenter-Settings.extension`         | Menu Bar settings, where each app's menu bar switch is |
| `x-apple.systempreferences:com.apple.Focus`                                     | Focus settings, for the profile Focus filter |
| `x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=<bundle ID>` | Rebrab's notification settings |

## Settings URI

### Security Model

Leave **Let apps change settings** off unless you need it. Turning it on lets
apps request access and enables the [AppleScript commands](APPLESCRIPT.md#what-requires-approval)
that ask for individual approval.

| Request from another app | What Rebrab requires while the switch is on |
| --- | --- |
| `get?key=version` | No approval. A callback must belong to the live requesting app |
| Settings, prefilled Search, Bar setting, reveal and release, profiles, moves and appearance | [Settings approval](#authorizing-an-app), saved for the sending app |
| `list-items` or `activate-item` | Separate Menu Bar Access for reading or pressing. Each grant lasts at most until Rebrab quits |
| `dump-items` or `proxy-press` | One approval for each request, even for an app with saved access |

An approval to change settings gives no Menu Bar Access. A read or press
approval adds nothing to the saved list. [Shortcuts](SHORTCUTS.md#the-list-actions)
and AppleScript have separate rules.

### Diagnostics

`rebrab://proxy-press?bundle=org.example.meter` requests a press for an app.
A click can change something immediately. For a particular item and a result,
use [`activate-item`](#launcher-operations).

`rebrab://dump-items` writes an item report to `~/Library/Logs/Rebrab`.
A reveal lock prevents this export. Reports can contain private item titles,
descriptions, help and values. Other programs running as you can read the file.
Rebrab keeps up to five dumps for at most two days, or less if log retention
is shorter. An optional `callback` sends the path and a summary only to a
verified handler belonging to the sender. Web URLs are refused. This callback includes `type=item-dump`, `file` and a JSON `data` array of per-app counts. A refused callback can still leave a local file.

In **Settings → Troubleshooting → Diagnostics**, **Save…** writes to your
chosen location. **Export** leaves item dumps out of the diagnostics archive.

### Supported Settings Keys

#### Global Settings (All Displays)

| Key                                       | Type | Description                                  |
| ----------------------------------------- | ---- | -------------------------------------------- |
| `autoRehide`                              | Bool | Hide shown items again. `false` selects Never |
| `showOnClick`                             | Bool | Show hidden items when clicking the menu bar |
| `showOnHover`                             | Bool | Show hidden items on hover. **Hover over** in Settings sets where; it has no key |
| `showOnScroll`                            | Bool | Show hidden items on scroll                  |
| `showAlwaysHiddenOnIconDoubleClick`       | Bool | Double-click the Rebrab icon to show always-hidden items (on by default) |
| `useThawBarOnlyOnNotchedDisplay`          | Bool | New displays get the Bar only if notched       |
| `showAppIconsInThawBar`                   | Bool | Show each item's app icon beside it in the Rebrab Bar (off by default) |
| `thawBarLocationOnHotkey`                 | Bool | For a section shortcut, `true` means “Centered on the pointer” and `false` means “Use Location”. The dedicated [Bar at the pointer shortcut](SHORTCUTS.md#set-a-keyboard-shortcut) ignores this setting |
| `lockThawBarPosition`                     | Bool | Keep the Rebrab Bar where it opens. `false` lets you drag it by its background (on by default) |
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
| `showSettingDescriptions`                 | Bool | Explain each setting beneath it in Settings (on by default) |
| `showDockIconWithSettings`                | Bool | Show the Dock icon while Settings is open (on by default) |
| `enableExperimentalOverflowPrevention`    | Bool | Legacy preference. Use `enableMenuBarItemOverflow` for automatic overflow |
| `enableExperimentalSystemItemHiding`      | Bool | Read-only. `true` when the hiding method can hide Apple's own items |
| `alwaysUseAppIconForMenuBarItems`         | Bool | Show each item's app icon in the Rebrab Bar and Layout instead of a live screenshot |
| `enableSwapBar`                           | Bool | Show the Swap Bar, a strip under the menu bar that trades shown and hidden items in one click |
| `swapOnThawIconClick`                     | Bool | Clicking the Rebrab icon swaps shown and hidden items |
| `enableControlItemPanel`                  | Bool | Right-click the Rebrab icon for a panel of controls instead of a text menu |
| `showNotifications` | Bool | Allow Rebrab notifications where macOS also permits them. On by default |
| `showAppIconsInLayout` | Bool | Add app icons beside live item previews in Layout. Off by default |
| `requireOptionForSpacerEdit` | Bool | Require Option-click to edit a spacer in the menu bar. Right-click still opens its menu. Off by default |
| `guardMovingItemClicks` | Bool | Check unmodified pointer clicks on moving Rebrab Bar items and defer certain moves near the pointer. Off by default. Other apps still handle their own clicks |
| `enableMenuBarItemOverflow` | Bool | With Standard hiding and one display, automatically move eligible single-item apps aside when space runs out. While it’s on, hidden items open in the Rebrab Bar. Off by default. Saved layout order stays intact |
| `makeRoomForOverflow` | Bool | With Standard hiding, temporarily hide other app items to open an overflow item. On by default |
| `zenKeepsControls` | Bool | Keep the clock and Control Center when Standard hiding clears shown items in Zen Mode. Off by default |
| `showSpaceIndicator`                      | Bool | Add a menu bar item with the name of the current Space |
| `enableRecordingWatch`                    | Bool | Show a short notice when the camera or microphone turns on |
| `zenModeWhileRecording`                   | Bool | Turn on Zen Mode while any app uses the camera or microphone |
| `autoZenWhileSharingScreen`               | Bool | Turn on Zen Mode for macOS Screen Sharing or mirrored displays |
| `fetchReleaseNotes`                       | Bool | Stored for compatibility. This key does not control update checks in Rebrab 1.2.0. |
| `showReleaseNotesAfterUpdate`             | Bool | Stored for compatibility. This key does not control update checks in Rebrab 1.2.0. |

`useThawBarOnNotchOverflow` and `useThawBarOnNativeOverflow` are no longer valid keys. The Bar opens on displays where `useThawBar` is on, whether or not items would fit in the menu bar. For automatic overflow, use `enableMenuBarItemOverflow` with Standard hiding on one display.

Older Ice-era names still work. `showIceIcon`, `customIceIconIsTemplate`, `useIceBarOnlyOnNotchedDisplay`, `iceBarLocationOnHotkey`, `useIceBar`, `iceBarLocation` and `iceBarLayout` are accepted for `showThawIcon`, `customThawIconIsTemplate`, `useThawBarOnlyOnNotchedDisplay`, `thawBarLocationOnHotkey`, `useThawBar`, `thawBarLocation` and `thawBarLayout`. Responses use the current names.

#### Double/Time Interval Settings

| Key                      | Type | Range | Description |
| ------------------------ | ---- | ----- | ----------- |
| `rehideInterval`         | Double | 1-300 seconds | Delay when hiding again after a fixed interval (15 by default) |
| `tempShowInterval`       | Double | 0-30 seconds | How long an item opened from Search or the Rebrab Bar stays visible (15 by default) |
| `showOnHoverDelay`       | Double | 0-5 seconds | Delay before hover reveals items (0.2 by default) |
| `tooltipDelay`           | Double | 0-5 seconds | Delay before showing tooltips (0.5 by default) |
| `iconRefreshInterval`    | Double | 0-5 seconds | Live preview refresh setting. `0` stops periodic checks. `0.25` selects Automatic, which waits at least 2.5 seconds between checks and slows down when icons stay unchanged |
| `menuBarOrderFulfillmentTimeout` | Double | 1-15 seconds | How long Rebrab waits for the system to apply a menu bar reorder before it carries on (3 by default). The Layout setting for it is hidden because the timeout has no effect on macOS 27 |

Values outside the valid range are clamped to the nearest boundary.

#### Enum Settings

| Key            | Type | Valid Values | Description |
| -------------- | ---- | ------------ | ----------- |
| `rehideStrategy` | String/Int | `smart` (0), `timed` (1), `focusedApp`/`focused_app` (2) | Hide again when I click elsewhere (`smart`), After N seconds (`timed`) or When I switch apps (`focusedApp`) (smart by default) |
| `settingsAppearance` | String/Int | `system` (3), `light` (0), `dark` (1), `black` (2) | How Settings and onboarding look. `system` follows macOS. Black is dark on pure black, for OLED displays |

The older `blackSettingsBackground` Boolean still works. `true` chooses Black. `false` changes Black back to System and leaves the other appearances as they are.

#### Per-Display Settings

These settings affect specific displays. For writes, the **Scope** column applies when `display` is omitted or empty. Set `display=<UUID>` to target a connected display or a disconnected display with a saved configuration. Writes with a malformed or unknown UUID have no effect. A read for an unknown display returns an error in the callback.

| Key                      | Type | Scope | Description |
| ------------------------ | ---- | ----- | ----------- |
| `useThawBar`              | Bool | Active display only | Enable/disable Rebrab Bar on the display with the active menu bar |
| `useThawBarForAlwaysHidden` | Bool | All displays without Rebrab Bar | Open only the always-hidden section in the Rebrab Bar, leaving hidden items to expand inline |
| `thawBarLocation`         | String | All displays with Rebrab Bar enabled | Choose `dynamic` (Pointer or Rebrab icon), `mousePointer` (Under the pointer), `thawIcon` or `iceIcon` (Under the Rebrab icon), `leftAligned` (Left edge), `rightAligned` (Right edge) or `centered` (Center of display). Numbers 0 to 5 work too |
| `alwaysShowHiddenItems`  | Bool | All displays without Rebrab Bar | Show hidden items inline when Rebrab Bar is disabled |
| `thawBarLayout`           | String | All displays with Rebrab Bar enabled | Choose `horizontal` (`0`), `vertical` (`1`), or `grid` (`2`) |
| `gridColumns`            | Int | All displays with Rebrab Bar enabled | Maximum items per row in grid layout (2 to 10) |
| `thawBarItemScale`       | Double | All displays with Rebrab Bar enabled | Item scale from 0.6 to 1. At 1, icons match the menu bar’s size |
| `thawBarContents`         | String | All displays with Rebrab Bar enabled | Choose `hidden` (Hidden's items, the default) or `hiddenAndVisible` (Hidden's items, then a divider and the Visible items a click on the menu bar reaches now). A forced open on a display whose Bar is off lists Hidden only |
| `itemSpacingOffset`      | Double | Active display only | Menu bar item spacing for the display, from -16 to 16 points, rounded to a whole point. Applied when the display has the active menu bar. A link can't ask first, so while **When spacing changes** is set to **Ask before restarting menu bar apps**, the value is saved and each app picks it up when it next starts |

Use [`get?key=displays`](#getting-settings-read-operations) to find connected display UUIDs. Copy the exact `uuid` returned by Rebrab. When you read one display setting without a UUID, Rebrab uses the active display or its global fallback.

### Command-line tool

Build `rebrabctl` from the [ThawCtl package](../packages/ThawCtl) at the root
of the [Rebrab source tree](https://github.com/amanthanvi/rebrab). The following
commands make the local build available in this Terminal session.

```sh
swift build --package-path packages/ThawCtl --product rebrabctl
export PATH="$PWD/packages/ThawCtl/.build/debug:$PATH"
rebrabctl --help
```

Start Rebrab and turn on **Settings → Privacy → Apps that change settings → Let
apps change settings** for requests that need approval. Run `rebrabctl authorize`
once and check the sender before choosing **Allow**. Any program you run can
invoke an approved command-line tool. Rebuilding a tool can require fresh approval.

| Command | Behavior |
| --- | --- |
| `search`, `open-settings`, `toggle-hidden`, `toggle-always-hidden`, `toggle-application-menus`, `toggle-zen-mode`, `toggle-layout-editor` | Can launch Rebrab. `search` takes no arguments |
| `authorize` | Request settings approval for this tool |
| `set <key>=<value>` or `toggle-setting <key>` | Change a setting. Add `--display <uuid>` for one display |
| `toggle-thawbar` | Change and save the Bar setting for the active display |
| `reveal-item --item-id <id>` or `reveal-item --bundle <bundle-id>` | Show one item temporarily without clicking. A bundle must identify one item |
| `dump-items` | Request a fresh approval to write a [diagnostic report](#diagnostics) |
| `restore-per-app-hides --build <bundle-id>` | Maintenance request to restore Per-app hides and quit a running build. Rebrab requires a matching team signature and trusted sender identifier. A local ad hoc build of the tool cannot do this |

The CLI has no callback handler. Use [an app callback](#getting-settings-read-operations)
for `get` or launcher operations. For item and profile lists from a script, use
[AppleScript](APPLESCRIPT.md#find-an-item).

Commands that need approval target a running signed build, preferring Rebrab
over Rebrab Dev. The tool stays alive for about three seconds after delivery
so Rebrab can identify the sender. If the app is busy for longer than that, it
may ignore the request. Run the tool as the logged-in user.

| Exit code | Meaning |
| --- | --- |
| `0` | Help was displayed or macOS accepted the URL. Check the actual result in Rebrab. A `sent` message can precede a refusal |
| `1` | Delivery failed, timed out or the explicitly requested maintenance build was absent |
| `64` | Unknown command or invalid arguments, including `get` |
| `69` | A command needed a running signed build and found none |
| `70` | The tool couldn’t construct the URL |
| `77` | The tool refused to run as root |

### Settings URL Format

Send requests that need approval from a running app or `rebrabctl`.
Rebrab can’t approve `/usr/bin/open` as a sender. These are the two write forms.

```text
rebrab://set?key=<setting>&value=<value>[&display=<uuid>]
rebrab://toggle?key=<boolean-setting>[&display=<uuid>]
```

Use `set` for a predictable result. For example, to place Rebrab Bar in the
center of one display and see app icons beside previews in Layout, replace the
display UUID and run these commands separately after approval.

```sh
rebrabctl set useThawBar=true --display 37D8832A-2D66-02CA-B9F7-8F30A301B230
rebrabctl set thawBarLocation=centered --display 37D8832A-2D66-02CA-B9F7-8F30A301B230
rebrabctl set showAppIconsInLayout=true
```

Check the display’s Bar location and **Settings → Layout → Overflow and previews**.
The badges appear beside live previews when those previews are available.
To toggle the same preference, run `rebrabctl toggle-setting showAppIconsInLayout`.

For a timed reveal that hides again after ten seconds, set all three preferences.

```sh
rebrabctl set autoRehide=true
rebrabctl set rehideStrategy=timed
rebrabctl set rehideInterval=10
```

### Authorizing an App

A running app can request approval before making a change.

```swift
import AppKit

NSWorkspace.shared.open(URL(string: "rebrab://authorize")!)
```

An approved app receives no further prompt for ordinary settings requests.
For a new sender, review the app name, bundle identifier and signing details.
Rebrab ties the approval to its signing team or, for code without a team,
that exact build. It shows the path for an unsigned tool and warns if the
identity differs from an earlier approval.

- Return or Esc denies a request. **Allow** requires a click and stays disabled
  for the first second. The dialog can stay open after the sender exits.
- Rebrab asks once at a time, with at least three seconds between dialogs.
  Denial blocks that sender for one minute. Repeated refusals increase the
  delay between prompts from three seconds to ten, thirty, sixty and finally
  five minutes. An approval or an approval list edit resets the increasing delay.
- Requests from a different or unverifiable login session can’t raise a dialog.
  Rebrab checks requests for malformed parameters before asking.
- Shells, script interpreters, Script Editor, Automator and `/usr/bin/open`
  can’t be approved as URL senders. Approving Shortcuts as a URL sender allows
  every shortcut you run to use that approval. The
  [Shortcuts actions](SHORTCUTS.md#shortcuts-and-spotlight) use separate rules.

**Only approve senders whose callers you trust.** Settings approval covers
layout, reveal and profile requests too. Programs running with your user’s
file access can change preferences, including the approval list and reveal
lock. Menu Bar Access to read names or press items is held in memory separately.

Menu Bar Access ends when Rebrab quits, your Mac locks or sleeps, you switch
users, enable a reveal lock, edit the approval list, disable the feature, reset
settings or choose **End Menu Bar Access Now**. A pending Menu Bar Access
dialog closes when its grant is cleared. See
[Privacy controls](PERMISSIONS.md#who-may-change-settings-through-a-link)
for revocation and recovery.

### Getting Settings (Read Operations)

Send `rebrab://get` with a `key` and a `callback` URL to receive JSON.
`broadcast=true` sends only an acknowledgement, with the app version included
for `key=version`. Anyone can listen to a broadcast.

Use the RebrabCtl companion app (built with `bash packages/ThawCtl/build.sh`)
or a running app you approve. Register a custom scheme in its signed
`Info.plist` and keep the requesting app running until the reply arrives.
Replace `myapp` with that scheme. Send one request at a time and use a fresh
`requestId` when matching replies.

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

To request a version broadcast from Terminal, use `broadcast=true`. This needs no sender identification. The response goes to listeners and won’t print in Terminal.

```bash
open "rebrab://get?key=version&broadcast=true&requestId=abc123"
```

#### Response shapes

An abbreviated `key=all` callback includes global settings and connected displays keyed by UUID.

```json
{
  "requestId": "abc123",
  "status": "success",
  "data": {
    "appVersion": {"value": "1.2.0", "build": "6"},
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
        "thawBarContents": "hidden",
        "itemSpacingOffset": 0,
        "alwaysShowHiddenItems": false
      }
    }
  }
}
```

A single setting includes its type and value.

```json
{
  "requestId": "uuid",
  "status": "success",
  "key": "autoRehide",
  "data": {"value": true, "type": "boolean"}
}
```

`key=displays` returns an array of connected displays.

```json
{
  "requestId": "uuid",
  "status": "success",
  "data": {
    "displays": [
      {
        "uuid": "37D8832A-2D66-02CA-B9F7-8F30A301B230",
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
        "thawBarContents": "hidden",
        "itemSpacingOffset": 0,
        "alwaysShowHiddenItems": false
      }
    ]
  }
}
```

An ordinary broadcast carries only an acknowledgement.

```json
{
  "requestId": "abc123",
  "status": "ack",
  "message": "Use callback URL to receive full settings data"
}
```

A version broadcast adds the version and build.

```json
{
  "appVersion": {"build": "6", "value": "1.2.0"},
  "message": "Use callback URL to receive full settings data",
  "requestId": "abc123",
  "status": "ack"
}
```

An unknown display can produce this error.

```json
{
  "requestId": "uuid",
  "status": "error",
  "error": "Display not found",
  "details": "UUID: INVALID-UUID"
}
```

#### Response mechanisms

Rebrab opens `myapp://rebrab-response?data=<url-encoded-json>` in the
background. Register your own custom scheme. Read the `data` query item with
`URLComponents` and decode its value as JSON. Treat the response as untrusted
input. Match a fresh request ID and, for launcher operations, the exact operation
you’re waiting for. Ignore unsolicited or duplicate replies. Never execute a
command supplied in a callback.

Rebrab checks the sender’s signature and refuses its own URL schemes as
callbacks. If a sender declares the custom scheme, the reply goes to the running
copy that made the request. If it quits, the reply is dropped. For an ordinary
settings callback using another scheme, a registered handler must match the
sender’s signature. The public version callback always requires a declared
custom scheme and a live requesting app.

Use `broadcast=true` to receive an acknowledgement on
`DistributedNotificationCenter` under
`com.amanthanvi.rebrab.settingsURIGetResponse`. An acknowledgement contains
no settings data. `key=version` also includes the app version and build.
Check a change through a separate `get` callback. An acknowledgement can’t
confirm the new value.

```swift
NSWorkspace.shared.open(URL(string: "rebrab://get?key=all&broadcast=true&requestId=abc123")!)
```

#### Testing from Terminal (Debug builds only)

Use [`rebrabctl`](#command-line-tool) for approval requests. Debug builds
recognize a manual `bundleId` only when sender identification fails. This
provides no code signature, saved approval or way to override an identified
sender. Release builds ignore the parameter.

### Launcher Operations

The six operations below share the `callback`, `broadcast` and `requestId`
parameters of `rebrab://get`. External apps need **Let apps change settings**.
Listing and clicking items have separate [Menu Bar Access](#security-model)
prompts. Profiles, appearance and moves use the settings approval list.
A missing reply destination on a list request or missing `item-id` on an
activation can prevent any prompt or reply. See [Zen Mode](#during-zen-mode)
for restrictions during screen sharing.

Rebrab can verify its own modules and the partner ID `com.thaw.floe` as
built-in senders only with Rebrab’s own signing team. Verified built-in
senders can use these operations without the switch or an approval dialog.

| URL | Parameters | Description |
| --- | ---------- | ----------- |
| `rebrab://list-items` | `callback` or `broadcast` | Menu bar items that can be activated |
| `rebrab://activate-item` | `item-id` | Reveals an item if needed and clicks it. A click can change a setting immediately |
| `rebrab://list-profiles` | `callback` or `broadcast` | Saved profiles and which one is active |
| `rebrab://apply-profile` | `profile-id` | Applies a saved profile and waits for its layout |
| [`rebrab://get-appearance`](#get-appearance) | `callback` or `broadcast` | Reads the appearance for the current color scheme |
| `rebrab://move-item` | `item-id` (repeatable), `section`, optional `after-id` | Moves items into a section as a drop in Layout does |

Send these from the app that handles the callback. Replace the example identifiers with values from the list calls. Send each request separately.

```swift
NSWorkspace.shared.open(URL(string: "rebrab://list-items?callback=myapp://rebrab-response&requestId=1")!)
NSWorkspace.shared.open(URL(string: "rebrab://activate-item?item-id=com.example.app%3AItem-0&callback=myapp://rebrab-response&requestId=2")!)
NSWorkspace.shared.open(URL(string: "rebrab://list-profiles?callback=myapp://rebrab-response&requestId=3")!)
NSWorkspace.shared.open(URL(string: "rebrab://apply-profile?profile-id=1B4E28BA-2FA1-11D2-883F-0016D3CCA427&callback=myapp://rebrab-response&requestId=4")!)
```

Use the exact `id` returned by `list-items` for `item-id` and by `list-profiles`
for `profile-id`. Percent-encode the value once. The actions work without a
reply destination. The lists and appearance query require one.

A reply adds `operation` to the `rebrab://get` response. When present, `data`
includes a `version` (currently `1`). Allow for new fields. Only a callback
receives the full reply. A broadcast carries an acknowledgement.

#### List items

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

`section` is `visible`, `hidden` or `alwaysHidden`. Rebrab omits `bundleId`
when the owner is unknown. Items follow Layout order, and an item moving
between sections appears once. While Always Hidden is off, items assigned to
it appear in Hidden. The list excludes locked items, even when an individual
item is temporarily visible, and controls without an action. Item names and
identifiers can contain private information.

#### Activate an item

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
| `completed` | `success` | The press or click was delivered. `reactionObserved` says whether the app was then seen opening a menu or window. A `false` value can still mean the item acted. Avoid repeating the click automatically |
| `itemUnavailable` | `error` | No actionable item has that identifier, for example because its app quit |
| `permissionMissing` | `error` | Rebrab lacks Accessibility permission |
| `identityUnverified` | `error` | Rebrab couldn’t verify the intended item. Refresh the list and inspect the target before retrying |
| `activationFailed` | `error` | The item is present but did not respond to any activation method |
| `zenModeOn` | `error` | Zen Mode is on and the item isn't on show in the menu bar, so nothing was pressed (see During Zen Mode) |

#### List profiles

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

#### Apply a profile

```json
{
  "requestId": "4",
  "operation": "apply-profile",
  "status": "success",
  "data": {"version": 1, "profileId": "1B4E28BA-2FA1-11D2-883F-0016D3CCA427", "outcome": "applied", "settingsApplied": true, "retryPending": false}
}
```

Applying a profile can change saved settings and run approved profile scripts.
Inspect `status` and `data.outcome` together. A layout failure can occur after
the settings have changed. `settingsApplied` tells you whether they did.

| Status | Outcomes |
| --- | --- |
| `success` | `applied` when the layout applied or the profile requested none |
| `unverified` | `layoutUnverified` when Rebrab couldn’t verify the arrangement. Read `details` |
| `error` | `layoutRefused`, `layoutFailed`, `interrupted`, `superseded`, `profileUnavailable`, `applyFailed` or `profilesOff` |

When Rebrab is quitting it may return `host_quitting` without a payload.
A normal request counts as a manual switch. Only the verified Triggers
module can use `profile-episode=<UUID>` to identify one automatic switch and
avoid reapplying the same episode. Its reply includes `data.profileEpisode`.
If Rebrab couldn’t read the bar for a backup, `retryPending` can be true.
For that module only, a second reply with the same `requestId` reports the
retry result or `superseded` when Rebrab dropped the retry.

#### Error responses

`error` gives a stable code and `details` explains the problem. An action that
reached an outcome can include `data`. Early errors such as `permissionMissing`
on a move can omit it. A malformed request can yield `invalidRequest` or be
discarded before prompting. Here’s an example of an unavailable item.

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

#### get-appearance

`rebrab://get-appearance?callback=<url>[&requestId=<id>]` returns the menu bar appearance resolved for the current color scheme, so a partner app can match it.

The reply describes the closest supported rendering. A material fill reports
as plain glass. Some glass finishes share a style. Dim and solid finishes
report `regular`, and edge and sheer finishes report `clear`.

```json
{"requestId":"5","operation":"get-appearance","status":"success",
 "data":{"version":1,"colorScheme":"dark","shape":"full","hasRoundedShape":true,"hasShadow":true,
  "border":{"color":{"red":0,"green":0,"blue":0,"alpha":1},"width":1,"style":"solid"},
  "tint":{"kind":"solid","opacity":0.2,"color":{"red":0,"green":0,"blue":0,"alpha":1}},
  "background":{"kind":"none","opacity":1}}}
```

- `shape` is `none`, `full`, `split` or `notch`.
- A fill's `kind` is `none`, `solid`, `gradient`, `glass`, `adaptive` or (tint only) `adaptiveGradient`. The adaptive kinds follow the wallpaper and carry no color. `color` is present for `solid` and for colored glass, `stops` (each with `color` and `location` from 0 to 1) and `angle` (in degrees, with 0 running top to bottom and 90 leading to trailing) for `gradient`, and `glassStyle` (`regular`, `clear`, `liquid`, `dynamic`) with `glassIsColored` for `glass`.
- Colors are sRGB components from 0 to 1.
- When enabled, `border` includes a `style` of `solid`, `dashed` or `dotted`.

Rebrab posts the distributed notification `com.amanthanvi.rebrab.appearanceDidChange` when the appearance changes. It carries no payload. Fetch the new values when notified. The values are for one color scheme, so also fetch again when the system switches between light and dark.

#### Move items

```text
rebrab://move-item?item-id=<id>[&item-id=<id>...]&section=<visible|hidden|alwaysHidden>[&after-id=<id>]
```

```swift
NSWorkspace.shared.open(URL(string: "rebrab://move-item?item-id=com.example.app%3AItem-0&section=hidden&callback=myapp://rebrab-response&requestId=5")!)
NSWorkspace.shared.open(URL(string: "rebrab://move-item?item-id=com.example.a%3AItem-0&item-id=com.example.b%3AItem-0&section=visible&after-id=com.example.c%3AItem-0")!)
```

`item-id` is an `id` from `list-items`, percent-encoded. Repeat it to move several items in one call in the given order. `section` is matched without regard to case. Without `after-id`, the items go to the right end of the section. With `after-id`, they go directly to the right of that item as the Layout pane shows the section. `after-id` must already be in the target section and must not be one of the moved items.

Rebrab checks every item before it moves any. If one is unknown, is one of Rebrab's own control items, belongs to a group whose other members aren't listed too, or can't go to that section, the whole call is refused and `details` names that item. Groups move as a whole, as in Layout, so list every member to move one. `alwaysHidden` is refused while that section is turned off. The items then move in one pass, the same way a drop in Layout does, so the bar is laid out once. Rebrab counts the move as a user edit, so automatic layout passes waiting at the time give way to it.

```json
{
  "requestId": "5",
  "operation": "move-item",
  "status": "success",
  "data": {"version": 1, "itemIds": ["com.example.app:Item-0"], "section": "hidden", "outcome": "moved"}
}
```

If you supplied `after-id`, the reply includes `afterId`. An outcome of
`moved` means Rebrab recorded the order and started applying it. The menu bar
can take a moment to catch up. `unchanged` means the items were already in
place. Check these codes if the move failed.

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

Moving an item out of a locked section can require Touch ID or a password.
This authorizes only that move. As with every [callback](#response-mechanisms),
verify the pending request ID and operation before accepting the result.

### Showing One Item

`rebrab://reveal-item` shows one hidden item without opening its section. Pass exactly one of `item-id` (an `id` from `list-items`) or `bundle` (an app with a single item). The item hides again on its own after a short delay, the same way an item opened from the Rebrab Bar does.

With `hold=true` (only the literal `true` counts), the item stays shown until the same app sends `rebrab://release-item` with the same `item-id` or `bundle`. A bundle in `release-item` is matched against the items that app holds. Several apps can hold one item. The last release ends the hold. Clicking the item, or Rebrab showing it for another reason, leaves it shown while it is held. Holds end when Rebrab or the holding app quits. Removing the app in Privacy, turning off **Let apps change settings** or Reset All Settings ends its holds too. A hold shows the item as a reveal of its own, so its end leaves a reveal made by a click, Search or an icon change to run out on its own timer. The [Triggers module](#how-zen-mode-pauses-triggers) also uses this route, with extra checks.

During Zen Mode a request without `hold=true` is turned away at once, with no dialog or
callback. The log says `reason=zen-active`. A hold from an approved external app stays
registered but shows nothing. If the hold is still active when Zen ends, the item can return.

Both URLs use the settings switch and approval list. Neither sends a callback.

For a one-time reveal from the shell, substitute your item ID here.

```bash
rebrabctl reveal-item --item-id "com.example.app:Item-0"
```

To hold the reveal, send this from an approved app.

```swift
NSWorkspace.shared.open(URL(string: "rebrab://reveal-item?item-id=com.example.app%3AItem-0&hold=true")!)
```

Send the matching release from the same app.

```swift
NSWorkspace.shared.open(URL(string: "rebrab://release-item?item-id=com.example.app%3AItem-0")!)
```

### Keeping the Hidden Section Open

`rebrab://reveal-section?section=hidden` shows the hidden section. With `hold=true` (only the literal `true` counts) it stays open until the same app sends `rebrab://release-section?section=hidden`, and the automatic rehide leaves it alone meanwhile. Several apps can hold it. The final release ends the hold. Only `hidden` is accepted for now.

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

To hold the section open, send this from an approved app.

```swift
NSWorkspace.shared.open(URL(string: "rebrab://reveal-section?section=hidden&hold=true")!)
```

Send the matching release from the same app.

```swift
NSWorkspace.shared.open(URL(string: "rebrab://release-section?section=hidden")!)
```

### Following the Active Profile

Use `rebrab://list-profiles` or [List Menu Bar Profiles](SHORTCUTS.md#the-list-actions)
to find out which profile is active. Rebrab does not broadcast profile switches,
active-profile changes or quit notices through `DistributedNotificationCenter`.

Rebrab’s bundled Scripts, Triggers and Widgets modules exchange host events over
an authenticated local socket. Both sides verify the process and signing team.
Only modules inside the signed app bundle can use that channel. A module
launched by Rebrab normally quits when the host exits. If the app bundle was
overwritten while running, the signature check can fail. Restart Rebrab from
the new bundle to reconnect its modules.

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

- Older rules can show items when an app is running or frontmost, the Mac
  uses battery or external power, the battery is charging, or Wi-Fi is on
  but disconnected. A power-source rule ignores the saved percentage slider.
  Checking disconnection needs no network name or location grant. Rebrab
  skips rules filtered to a named network and rules that run scripts.
- Newer rules can combine up to 50 conditions using **all** or **any**.
  They support those same checks and a battery level above or below a threshold
  from 1% to 99%.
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

The Triggers module needs the active desktop on each display. An approved
sender can request reports with `rebrab://watch-spaces` and stop them with
`rebrab://unwatch-spaces`. The usual settings switch and approval rules apply.
Removing the sender, switching off access or resetting settings ends its watch.
A module also stops watching when it quits.

While a sender is watching, Rebrab posts
`com.amanthanvi.rebrab.module.spaces.report` on `DistributedNotificationCenter`
for the release build. It sends an initial report and updates when desktops
change, appear or disappear. The user info contains two strings, `version`
(currently `1`) and `report`. The latter contains JSON with display UUIDs,
display names, desktop numbers and the current desktop number on each display.
It omits Space IDs, labels and app names. Consumers should treat unknown
versions as unavailable.

Space IDs change at login. Match a desktop by display UUID and desktop number
while the ordering stays the same. When displays share Spaces, Rebrab uses
the main display’s UUID.

Other processes in the same login session can read or forge a distributed
notification. A false report can affect a Space trigger until the next real
report on a desktop change, wake or new request. Consider that risk before
using a Space condition to switch profiles or run actions.

### Now Playing for the Widgets module

Only the verified Widgets module signed by Rebrab’s team can send
`rebrab://watch-now-playing?fields=title,artist,playing` or
`rebrab://unwatch-now-playing`. Rebrab refuses other senders without prompting.
Supply one or more of `title`, `artist` and `playing`. Missing, empty and unknown
fields are refused. A second watch from the same process replaces its fields.
Each process’s watch ends when it exits.

Rebrab writes a binary property list to
`~/Library/Caches/<Rebrab bundle ID>/nowPlaying.plist` while a watch is active.
It sends no notification or callback.

- `version` describes the file format. `state` is `off`, `idle` or `track`.
- `off` includes `reason`, one of `moduleOff`, `suiteOff` or `keptOffAfterCrash`.
- `track` includes the requested fields. The file calls `playing` `isPlaying`.
- `host` identifies the launching process by ID and start time.

The file updates immediately on the first request, field changes and module
start or stop. Track changes update at most once per second. Rebrab removes
the file when the last watcher leaves, at quit or on the next launch after a
crash. Other programs running as the same user can modify the file. Widgets
checks its ownership and permissions, cleans the text and uses it for display
only.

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

Manage authorized apps in **Settings → Privacy → Apps that change settings**.

- Each allowed app is listed with its icon and name, with the switch on or off
- **Remove** revokes an app's access, with the switch on or off, and ends its reveal holds and Spaces watches. **Remove again**, for an app whose row went from the list before Rebrab confirmed, ends whatever access the app still had, or says nothing was left
- **Choose App…** adds an app before it asks, while **Let apps change settings** is on in the app
- **Add Rebrab (Test)** adds the running build itself (Debug builds only), on the same terms
- **End Menu Bar Access Now** ends the grants you gave apps and Shortcuts to press or read menu bar items, leaving the list and the switch as they are

### Error Handling

If a settings change has no effect, check the privacy switch, sender approval,
key spelling and display UUID. Boolean values accept `true`, `false`, `1`, `0`,
`yes` or `no`. Rebrab can discard an invalid or unauthorized request without
sending a reply. Allow a timeout in your client, then check the current state
before repeating a toggle, click or profile switch.

## Notes

- All `rebrab://` URLs work even when Rebrab is not in the foreground
- The app may activate itself depending on the action
- URL handling is case-insensitive for the host portion
- Invalid URLs are logged but silently ignored
- Settings changes via URI trigger the same UI updates as manual changes
