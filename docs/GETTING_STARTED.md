# Getting started

Rebrab needs an Apple silicon Mac running macOS 27.2 or later. Check **Apple menu → About This Mac**
for your chip and macOS version.

## 1. Install

1. Look for `Rebrab-1.2.0.dmg` under **Assets** in the
   [1.2.0 release](https://github.com/amanthanvi/rebrab/releases/tag/v1.2.0). [Verify the download](VERIFYING_RELEASES.md)
   before opening it. You can also [build from source](DEVELOPMENT.md#setup).
2. Open the disk image, drag **Rebrab** into **Applications**, then eject the disk image.
   Always run Rebrab from Applications. Standard hiding can hide Rebrab’s own icon if you run it
   from somewhere else.
3. Quit other menu bar managers and open **Applications → Rebrab**. Rebrab pauses menu bar
   control while Bartender or Thaw is running.

## 2. Choose what to allow

If Rebrab finds settings from another menu bar app, choose **Import…** to review them or
**Not Now** to skip. Setup saves imported profiles without applying them. It leaves their
display, Space and profile-switching shortcut assignments empty. You can
[review the import later](#using-imported-profiles).

On the **Allow access** screen, grant **Accessibility** in System Settings, then return to
Rebrab. It needs this permission to see, hide and show menu bar items.

- **Menu Bar Layout Access** lets Rebrab change item order. Choose `com.apple.MenuBar.plist`
  in the file picker to grant access to just that file. You can skip this and still hide items.
- **Screen Recording** is optional and can be enabled later. It adds pictures of the actual
  menu bar items and color sampling. Without it, Rebrab uses app icons.

Click **Continue**. On the last page, choose whether to launch at login, then click
**Open Settings**. Choose **Organize Menu Bar…** to review items in Layout. If setup
added profiles and Profiles is available, **Review Profiles** opens that page in All
Settings. You can review permissions later in **Settings → Privacy**.
[Permissions](PERMISSIONS.md) explains the other grants, including the separate file used for
Per-app hiding.

## 3. Hide one item

1. In Settings, click **All Settings** if you see a single page. You can reopen Settings by
   right-clicking Rebrab’s menu bar icon and choosing **Settings…**.
2. Choose **Layout** and drag an app’s icon from **Visible** to **Hidden**. Start with an app
   that has just one icon. [Items from one app](../FREQUENT_ISSUES.md#several-items-from-one-app)
   can share visibility.
3. Click Rebrab’s menu bar icon to see your hidden items in the Rebrab Bar below it. Click the
   icon again to hide them.

To undo the change, drag the icon back to **Visible** in Layout. You can also set a
[shortcut](SHORTCUTS.md) to show and hide items from the keyboard.

## Add a spacer

In **Layout**, drag **Add Spacer** into a section. Click the spacer in the menu bar
to adjust its width, color or label. Right-click for **Edit Spacer…** or **Remove Spacer**.
If you often click empty space, turn on **Require Option-click to edit menu bar spacers**
under **Layout → Spacers**. You can still edit a hidden spacer from Layout.

## Choose where hidden items appear

Setup asks where hidden items should appear. After an update, Rebrab asks once if the Bar
is off everywhere. To change it later, open **Settings → Rebrab Bar** and choose a display.

- **Rebrab Bar on:** hidden items open below the menu bar, under Rebrab’s icon. **Location**
  has other places. This works best with a notch or a full menu bar.
- **Rebrab Bar off:** hidden items open next to your other icons. macOS puts any that don’t
  fit behind its » button, and can bring Live Activities back while they show.

Rebrab doesn’t switch between the two by itself. You can also open the Bar at the pointer
with its [own shortcut](SHORTCUTS.md#set-a-keyboard-shortcut).

To show hidden items without a click, turn on **Hover** in **Settings → Visibility**. Rest the
pointer on Rebrab’s icon. **Hover over** can include empty menu bar space.

## Make room on a small display

In **Layout**, you can let Standard hiding temporarily move eligible single-icon apps
out of the way on a single display. While that’s on, hidden items open in the Rebrab Bar.
With several displays, each keeps its own macOS overflow. If you can’t reach an item behind the notch, try **Make room when opening
overflow items** or click the macOS overflow button.

## Use the notch or floating capsule

Open **Settings → Notch**, turn on **Use the notch** and pick a module. Start with
**Shelf**. Drop a local file onto the notch or the floating capsule. You can also
hold it there to open the tray, then choose a drop target in Files. You can assign
[shortcuts for the tray, Files
and Clipboard](SHORTCUTS.md#notch-shortcuts).

You can also choose **Now Playing**, **Audio Output**, **HUDs and AirPods**,
**Weather**, **Calendar**, **Clipboard History** and **Agents**. Nothing records your
clipboard just because you opened the tray. Read the [module permissions](PERMISSIONS.md#notch-suite)
before enabling recording, calendar access or agent hooks. Music controls work
without online cover searches.

## Using imported profiles

In **Settings → Profiles**, select a profile to review its changes. Click **Apply** beside
its name to use it now. Under **What switches to this profile**, you can assign a display,
Space or shortcut. **Use current displays** matches the exact set of connected monitors.
A Focus filter takes precedence, then a Space, an exact display combination and the display
with the menu bar. Shortcuts for individual actions and items can still come with the
profile and take effect when you apply it. To use it when Rebrab opens, choose it as the
[startup profile](SHORTCUTS.md#startup-profile).

To import later, choose **Import from Another App…** on the same page. Check the preview.
See [Switching from Bartender](SWITCHING_FROM_BARTENDER.md) for the controls and import limits.
A Bartender 7 preset can take a display or display combination from an existing profile.
Review those conflicts, shortcuts and the overflow setting before you import. Rebrab
skips unsupported rules and scripts. You can also [move Rebrab settings and profiles
between Macs](FILE_LOCATIONS.md#move-your-settings-to-another-mac).

Rebrab adds supported Bartender triggers **switched off**. Open **Triggers** to review
them. If the module is off, turn it on in **Settings → Modules** to see the drafts.
An older battery power rule applies at any charge level. A disconnected Wi-Fi rule
applies only while Wi-Fi is on.
[Import limits](URI_SCHEMES.md#trigger-drafts-from-an-import) explain which rules carry over.

## If something looks wrong

- **An item disappeared.** Check **Hidden** and **Always Hidden** in Layout, then check
  **System Settings → Menu Bar → Allow in Menu Bar** for the app. If it’s still missing, try
  **Settings → Troubleshooting → Repair → Restore Missing Items…**.
- **Rebrab’s own icon is missing.** Open Settings with `open "rebrab://open-settings"` in
  Terminal and [check the icon settings](../FREQUENT_ISSUES.md#rebrabs-own-icon-is-missing).
- **You want the previous layout back.** In **Settings → Layout → Options**, choose
  **Restore Original Layout and Quit…** if available. Quit other menu bar managers first. Restoring the original order can undo later manual rearrangements.

See [Frequent issues](../FREQUENT_ISSUES.md) for macOS limitations,
[Versions](VERSIONS.md) for updates and [Reset or uninstall](RESET_AND_UNINSTALL.md)
for recovery and removal.
