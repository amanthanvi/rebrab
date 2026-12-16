# Getting started

Rebrab needs an Apple silicon Mac running macOS 27.2 or later. Check **Apple menu → About This Mac**
for your chip and macOS version.

## 1. Install

1. Look for `Rebrab-1.1.0.dmg` under **Assets** in the
   [1.1.0 release](https://github.com/amanthanvi/rebrab-macos/releases/tag/v1.1.0). [Verify the download](VERIFYING_RELEASES.md)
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
**Open Settings**. If setup added profiles and Profiles is available, **Review Profiles**
opens that page in All Settings. You can review permissions later in **Settings → Privacy**.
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

## Using imported profiles

In **Settings → Profiles**, select a profile to review its changes. Click **Apply** beside
its name to use it now. Under **What switches to this profile**, you can assign a display,
Space or shortcut. Shortcuts for individual actions and items can still come with the
profile and take effect when you apply it. To use it when Rebrab opens, choose it as the
[startup profile](SHORTCUTS.md#startup-profile).

To import later, choose **Import from Another App…** on the same page. Check the preview.
A Bartender 7 preset with one display assignment can take that display from an existing
profile when imported here. The preview flags conflicts for the Bar at the pointer shortcut
and for shortcuts that switch profiles.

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
[Versions](VERSIONS.md) for manual updates and [Reset or uninstall](RESET_AND_UNINSTALL.md)
for recovery and removal.
