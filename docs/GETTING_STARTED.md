# Getting started

Rebrab needs an Apple silicon Mac running macOS 27.2 or later. Check **Apple menu → About This Mac**
for your chip and macOS version.

## 1. Install

1. Look for `Rebrab-1.0.0.dmg` under **Assets** in the
   [1.0.0 release](https://github.com/amanthanvi/rebrab-macos/releases/tag/v1.0.0). [Verify the download](VERIFYING_RELEASES.md)
   before opening it. You can also [build from source](DEVELOPMENT.md#setup).
2. Open the disk image, drag **Rebrab** into **Applications**, then eject the disk image.
   Always run Rebrab from Applications. Standard hiding can hide Rebrab’s own icon if you run it
   from somewhere else.
3. Quit other menu bar managers and open **Applications → Rebrab**. Rebrab pauses menu bar
   control while Bartender or Thaw is running.

## 2. Choose what to allow

If Rebrab finds settings from another menu bar app, choose **Import…** to review them or
**Not Now** to skip. Imported profiles wait in **Settings → Profiles** until you apply one.

On the **Allow access** screen, grant **Accessibility** in System Settings, then return to
Rebrab. It needs this permission to see, hide and show menu bar items.

- **Menu Bar Layout Access** lets Rebrab change item order. Choose `com.apple.MenuBar.plist`
  in the file picker to grant access to just that file. You can skip this and still hide items.
- **Screen Recording** is optional and can be enabled later. It adds pictures of the actual
  menu bar items and color sampling. Without it, Rebrab uses app icons.

Click **Continue**. On the last page, choose whether to launch at login, then click
**Open Settings**. You can review these permissions later in **Settings → Privacy**.
[Permissions](PERMISSIONS.md) explains the other grants, including the separate file used for
Per-app hiding.

## 3. Hide one item

1. In Settings, click **All Settings** if you see a single page. You can reopen Settings by
   right-clicking Rebrab’s menu bar icon and choosing **Settings…**.
2. Choose **Layout** and drag an app’s icon from **Visible** to **Hidden**. Start with an app
   that has just one icon. [Items from one app](../FREQUENT_ISSUES.md#several-items-from-one-app)
   can share visibility.
3. Click Rebrab’s menu bar icon to see your hidden items. Click it again to hide them.

To undo the change, drag the icon back to **Visible** in Layout. You can also set a
[shortcut](SHORTCUTS.md) to show and hide items from the keyboard.

## If something looks wrong

- **An item disappeared.** Check **Hidden** and **Always Hidden** in Layout, then check
  **System Settings → Menu Bar → Allow in Menu Bar** for the app. If it’s still missing, try
  **Settings → Troubleshooting → Repair → Restore Missing Items…**.
- **Rebrab’s own icon is missing.** Open Settings with `open "rebrab://open-settings"` in
  Terminal and [check the icon settings](../FREQUENT_ISSUES.md#rebrabs-own-icon-is-missing).
- **You want the previous layout back.** In **Settings → Layout → Options**, choose
  **Restore Original Layout and Quit…** if available. Quit other menu bar managers first. Restoring the original order can undo later manual rearrangements.

See [Frequent issues](../FREQUENT_ISSUES.md) for macOS limitations,
[Versions](VERSIONS.md) for manual updates and [Reset or uninstall](RESET_AND_UNINSTALL.md)
for recovery and removal.
