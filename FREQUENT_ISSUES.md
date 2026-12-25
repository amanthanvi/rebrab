# Frequent issues <!-- omit in toc -->

Rebrab requires **macOS 27.2 or later on Apple silicon**. Start with
[Getting started](docs/GETTING_STARTED.md) for installation and permissions. For a security or
privacy vulnerability, follow the [private reporting instructions](SECURITY.md).

- [Rebrab isn’t hiding or moving items](#rebrab-isnt-hiding-or-moving-items)
- [Zen Mode and screen sharing](#zen-mode-and-screen-sharing)
- [Known macOS 27 limitations](#known-macos-27-limitations)
  - [Several items from one app](#several-items-from-one-app)
  - [Apple's own items](#apples-own-items)
  - [Moving Apple's items](#moving-apples-items)
  - [The Per-app hiding method](#the-per-app-hiding-method)
  - [Clock and Control Center](#clock-and-control-center)
  - [Items pinned from Control Center](#items-pinned-from-control-center)
  - [Apps running outside `/Applications`](#apps-running-outside-applications)
  - [Items macOS keeps on the bar](#items-macos-keeps-on-the-bar)
  - [Items managers can't see or bring back](#items-managers-cant-see-or-bring-back)
  - [Apps that need their own update](#apps-that-need-their-own-update)
  - [Items that show changing text](#items-that-show-changing-text)
  - [Uneven spacing](#uneven-spacing)
  - [App icons instead of previews](#app-icons-instead-of-previews)
  - [Siri and voice](#siri-and-voice)
- [Little Snitch](#little-snitch)
- [Rebrab's own icon is missing](#rebrabs-own-icon-is-missing)
- [Before you file a bug](#before-you-file-a-bug)

## Rebrab isn't hiding or moving items

1. Quit other menu bar managers. Rebrab pauses control while Bartender or Thaw is running.
2. Right-click Rebrab’s menu bar icon and choose **Settings…**. Click **All Settings** if you
   see a single page. In **Privacy**, check that Accessibility is on.
3. If you can hide items but can’t change their order, grant
   [Menu Bar Layout Access](docs/PERMISSIONS.md#menu-bar-layout-access). Screen Recording
   is optional.
4. If Layout’s item rows are missing, check whether macOS is set to hide the menu bar
   automatically. Temporarily turn that off in **System Settings → Menu Bar** to arrange items.
5. If a click misses while you’re using screen magnification, try zooming out in
   **System Settings → Accessibility → Zoom**. Rebrab leaves your zoom preferences alone.

If apps are missing after an interrupted session, check **System Settings → Menu Bar → Allow
in Menu Bar** or try [Restore Missing Items](docs/RESET_AND_UNINSTALL.md#repair-tools).
Keep the [recovery journal](docs/FILE_LOCATIONS.md#recovery-state-file-grants-and-backups)
until the restore is complete.

## Zen Mode and screen sharing

The **Sharing the screen** option in **Settings → Visibility → Zen Mode** detects mirrored
displays and macOS Screen Sharing only. For a third-party call or screen recording, turn on
Zen Mode yourself and check what’s visible before you share.

In Standard mode, Zen temporarily hides eligible items in Visible. With Per-app
hiding, you can opt into **Use Standard hiding during Zen Mode**. This leaves your
Per-app switches alone. You can keep the clock and Control Center visible. A clock
click can have no effect while Zen keeps the system restriction active.

Choose **Leave Zen Mode** in Rebrab’s menu or press your **Toggle Zen Mode**
shortcut. **Hide Rebrab’s icon in Zen Mode** takes effect only while that shortcut
is available.

**Zen Mode pauses the Triggers module.** It releases items and sections held open by
triggers, stops checking conditions and blocks new trigger-driven profile switches.
When Zen Mode ends, Triggers checks conditions again. Timed reveals keep their original
deadlines. Profile changes requested in the Triggers window while paused or disconnected
are skipped and won’t run later.

Use **End Override** to switch back while Triggers is connected and Zen Mode is off.
If you quit just the Triggers app, it tries to restore the previous profile when the rule
allows it. Quitting Rebrab, disabling the module in **Settings → Modules**, or losing the
connection can leave the trigger’s profile in place. Choose another in **Settings → Profiles**.

**Check what’s still visible.** A profile switch already underway can finish, and a
script may already have acted. Your own profile changes can still run scripts. An open
item menu can stay visible, and you can still reveal items with Rebrab’s icon or a
keyboard shortcut. A macOS Focus alone doesn’t pause triggers. For sensitive content,
consider sharing a single app window.

## Known macOS 27 limitations

**Settings → Layout → Options** lists several of these under **Known macOS 27 limitations**.

### Several items from one app

Some apps' menu bar items can't be hidden independently with the current macOS 27 mechanism. An
item in Hidden can stay visible while another item from the same app is in Visible. To hide them,
put all of that app's items in the same section.

### Apple's own items

Standard hiding can also hide Focus, AirDrop, Now Playing, Fast User Switching and Live
Activities whenever anything is hidden. To keep Apple’s own items visible, use Per-app hiding
with its optional Apple switches off. Standard can also manage the original Time Machine,
Siri and Weather items with [separate consent](docs/PERMISSIONS.md#menu-bar-layout-access).
For supported items, **Replace Control Center items** in **Layout → Apple’s Items** provides
replacement icons you can move and hide.

### Moving Apple's items

macOS 27 draws them itself, so Rebrab has to ask macOS to move them instead of moving them
directly. Some refuse to move, and some return to Visible on their own.

### The Per-app hiding method

Per-app hiding changes the switches in **System Settings → Menu Bar**. It needs
[Control Center App List access](docs/PERMISSIONS.md#menu-bar-layout-access) and can only
hide apps listed there. **Manage Apple items in Per-app** separately controls Siri,
Spotlight, Time Machine, Weather, VPN and the Input menu. If two items are indistinguishable,
Rebrab leaves them alone. Use **System Settings → Menu Bar** for those items.

### Clock and Control Center

macOS keeps these at the right end of the menu bar, and Rebrab leaves them where macOS puts them.
Other items can’t move to their right. With Standard hiding, Rebrab checks for clock clicks
across the full height of the menu bar. Opening or closing Notification Center can expose
hidden items for several seconds, including locked ones. To prevent this, turn off
**Settings → Privacy → Allow Notification Center while hiding items**. The clock and
keyboard shortcut may then have no effect while Standard is hiding items. You can also
use Per-app hiding without the optional Zen restriction.

### Items pinned from Control Center

Home and other items pinned from Control Center leave the menu bar while Hidden is closed, if you
use the Standard hiding method. Layout marks them.

### Apps running outside `/Applications`

With the Standard hiding method, the items of an app started from another folder, such as a build
folder or a folder in your home directory, are hidden whenever anything is hidden, and showing
hidden items can't bring them back. To keep such an app's items, move it to `/Applications` and
open it again.

### Items macOS keeps on the bar

The Game Mode indicator stays on the menu bar whichever section you put it in.

### Items managers can't see or bring back

- **Shortcuts and Focus.** macOS 27 can hide the Shortcuts item at launch, and the Focus icon may
  not be visible to Rebrab at all.
- **Live Activities.** macOS manages these. Rebrab can't move them or bring one back on demand, and
  Standard hiding keeps them off the bar while anything is hidden. On macOS 27.3 or later you can
  choose which apps show them on this Mac. Apple explains [how to turn them off](https://support.apple.com/120684).
- **CrossOver and Wine tray icons.** Windows apps in CrossOver and Wine report no app identity, and
  hiding depends on one, so Rebrab can't move or hide their items.
- **Items switched off in System Settings.** macOS 27 has its own switch for each app's menu bar
  items, in **System Settings → Menu Bar → Allow in Menu Bar**. Rebrab can't control an item
  switched off there.

### Apps that need their own update

An app built for the older menu bar can sit in the wrong place, refuse to hide, or show no icon.
Check for a macOS 27 update to that app, then quit and reopen it.
**Settings → Troubleshooting → Repair → Checklist** can flag an absent f.lux or
iStat Menus icon. You can ignore the suggestion if you disabled the icon on purpose.

### Items that show changing text

A temperature, a clock or a transfer rate can land next to where you put it rather than exactly
there. macOS places these from memory, not from Rebrab's layout.

### Uneven spacing

Each app adds its own padding around its items, so the same spacing setting can still leave uneven
gaps. Applying spacing in **Settings → Displays** can also restart menu bar apps so they pick up the
new value.

### App icons instead of previews

When Rebrab has no usable capture of an item, including when Screen Recording is off, it shows the
app's icon instead. That's on purpose. If an item disappears completely, report it.

### Siri and voice

On macOS 27, Siri may fail to run a menu bar app’s actions by voice.
Try [Shortcuts or Spotlight](docs/SHORTCUTS.md#shortcuts-and-spotlight) instead.

## Little Snitch

Rebrab can't see Little Snitch's menu bar icon until Little Snitch allows GUI scripting. In
Little Snitch's settings, under **Security**, turn on **Allow GUI Scripting access to Little
Snitch**.

While Little Snitch is running and its icon is missing, **Settings → Layout** shows a reminder with
a button that opens Little Snitch.

## Rebrab's own icon is missing

Launch Rebrab from **Applications**. If the bar is full, temporarily turn off an unused
item in **System Settings → Menu Bar** to make room. Check both icon settings.

1. **System Settings → Menu Bar → Allow in Menu Bar → Rebrab**.
2. **General → Show Rebrab icon** in Rebrab's settings.

To open Settings without the icon, run this in Terminal:

```sh
open "rebrab://open-settings"
```

If **Show Rebrab icon** is on and the icon is still missing, follow
[Before you file a bug](#before-you-file-a-bug). Say whether Settings opens, whether Layout shows
items, and whether hidden items can be shown.

## Before you file a bug

1. [Check your version](docs/VERSIONS.md) and search
   [open and closed issues](https://github.com/amanthanvi/rebrab/issues?q=is%3Aissue).
2. Note how to reproduce the problem, what you expected and what happened. Include your Rebrab
   and macOS versions. For menu bar issues include your hiding method, display count and
   whether a display has a notch.
3. Open the [bug report form](https://github.com/amanthanvi/rebrab/issues/new/choose).

**Logs are optional.** If they would help, enable **Settings → Troubleshooting → Diagnostics →
Detailed logging**, reproduce the problem, then turn logging off. Use **Show in Finder** under
**Files for a bug report**. Share only the relevant excerpt after removing names, paths,
sensitive text and other personal information. **Export…** can include sample menu bar images
in the archive. Review files locally and keep the original archive private.

See [Reset or uninstall](docs/RESET_AND_UNINSTALL.md) for repair and removal options.
