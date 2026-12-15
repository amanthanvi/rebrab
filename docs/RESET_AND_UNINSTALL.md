# Reset or uninstall

If you want to undo Rebrab’s menu bar changes and remove the app, go straight to
[Uninstall](#uninstall). For a problem with a single item, start with a repair.

To open Settings, right-click Rebrab’s icon and choose **Settings…**. If you see just one page,
click **All Settings**. If the icon is gone, use [these steps](../FREQUENT_ISSUES.md#rebrabs-own-icon-is-missing).

## Repair tools

Open **Settings → Troubleshooting → Repair**. Each tool asks for confirmation.

| Problem | Tool | What it does |
|---|---|---|
| An app's item is gone | Restore Missing Items… | Brings items back without resetting your layout. Normal hiding stops while the recovery window is open. |
| The menu bar is stuck, for example on top of full-screen apps | Restart Menu Bar… | Restarts the menu bar. Your layout is kept, and Rebrab relaunches afterwards. |
| Items won't stay where your layout puts them | Rebuild Saved Layout… | Writes your saved layout to the menu bar again. What the bar shows is backed up first, and Layout backups can put it back. Shown only while Rebrab can read the bar's order. |
| A permission is stuck | Reset Permissions… | Tries to undo Per-app hides, clears Accessibility, Screen Recording and the two file grants, then quits. See [Permissions](PERMISSIONS.md#menu-bar-layout-access) for exceptions and how to revoke Full Disk Access. |

## Reset the layout

Use this when items sit in the wrong section and dragging them doesn't fix it.

1. Right-click Rebrab's icon in the menu bar and choose **Settings…**.
2. Choose **Layout → Options**.
3. Click **Reset Layout…** and pick a section for all movable items except Rebrab’s own icon.

## Reset everything

**Settings → Troubleshooting → Reset → Reset Rebrab…** resets the app’s preferences, including
shortcuts, widget web access and the list of apps allowed to change settings. It clears the
welcome state, dismissed tips and cached item pictures. **You can’t undo this reset.**

Your menu bar layout and saved profiles stay. In development builds, the reset also turns off
network access for notch modules but keeps module data such as Weather’s saved places and
Shelf files.

Item groups and folders stay too, even when Rebrab can't read them. If **Layout** says it can't read your saved groups or
folders, use its **Set Aside…** instead. Set Aside copies what can't be read into
`~/Library/Application Support/Rebrab/<app ID>/SetAside/` first, then keeps what Layout shows. Rebrab never reads a copy
back. When that leaves no groups, profiles keep their own groups until you change the groups or apply a profile with
other groups, even across restarts (`MenuBarItemGroupManager.setAsideLeftNone`). Undoing that change, back to no groups,
keeps them again. Reset All Settings leaves that key, as
it leaves the groups.

Your saved layout stays as well, even when Rebrab can't read it, for example after a newer version saved it. Until it's set
aside, Rebrab changes no layout and saves nothing over it. If **Layout** says it can't read your layout, its own
**Set Aside…** copies the saved layout to the same `SetAside` folder first, then keeps the layout the bar shows. Rebrab
never reads that copy back either.

## Uninstall

1. If you want to keep your setup, [export your profiles](FILE_LOCATIONS.md#move-your-settings-to-another-mac).
2. In **Settings → Displays**, undo any changes you made to menu bar spacing or automatic hiding.
   These macOS settings remain after Rebrab quits. If you hid desktop icons with a widget, show
   them again before removing it.
3. Turn off **Launch at Login** in **Settings → General**.
4. Quit other menu bar managers. Right-click Rebrab’s icon and choose **Restore Original Layout and Quit…**, or use
   the same command in **Settings → Layout → Options**. Confirm the restore. Rebrab undoes its Per-app visibility changes and restores the order it saved before its first move. This can undo later manual rearrangements. Check **System Settings → Menu Bar → Allow in Menu Bar** before removing Rebrab.
   If the command is disabled and there are no changes to restore, choose **Quit Rebrab**
   from the icon’s menu.
5. If Rebrab reports a restore failure, keep the app and its [recovery files](FILE_LOCATIONS.md#recovery-state-file-grants-and-backups).
   Check **Settings → Privacy**, restore the relevant [file permissions](PERMISSIONS.md#menu-bar-layout-access)
   and try again. If the app is already gone, turn missing apps back on in
   **System Settings → Menu Bar → Allow in Menu Bar**.
6. Once Rebrab has quit, drag it from Applications to the Trash.

## Remove what is left

This is optional. Quit every build of Rebrab and back up anything you want to keep first.
In Finder, choose **Go → Go to Folder…** (⇧⌘G), open each parent folder and move the entries
you no longer need to the Trash. Some may be absent.

**Keep the shared folders if you use another build.** Every build uses
`~/Library/Application Support/Rebrab/` for profiles and the recovery journal, and
`~/Library/Logs/Rebrab/` for file logs. The support folder also contains layout backups,
set-aside data and any files copied into the Shelf by development builds. Losing the journal
can prevent Rebrab from undoing earlier menu bar changes.

| Folder | Entries for the release build |
|---|---|
| `~/Library/Preferences/` | `com.amanthanvi.rebrab.plist` and preferences beginning with `com.amanthanvi.rebrab.module.` or `com.amanthanvi.rebrab.extra.` |
| `~/Library/Application Support/` | `com.amanthanvi.rebrab` and the shared `Rebrab` folder described above |
| `~/Library/Caches/` | `com.amanthanvi.rebrab` |
| `~/Library/Logs/` | The shared `Rebrab` folder |
| `~/Library/Group Containers/` | `3SW53F7NYJ.com.amanthanvi.rebrab` |

For Rebrab Dev or Rebrab Test, use the [corresponding bundle identifier](FILE_LOCATIONS.md#files-and-folders).
Keep macOS’s own menu bar and Control Center files intact.

If you used [Bluetooth triggers](PERMISSIONS.md#bluetooth), a key can remain in your login
keychain. In Keychain Access, the release build’s service is
`com.amanthanvi.rebrab.module.triggers.bluetooth-address-key`, account `key`. Removing it means
you’ll need to select the devices again if you restore saved triggers.

## Revoke permissions

Open **System Settings → Privacy & Security** and review the Rebrab entries under
Accessibility, Screen Recording, Full Disk Access and any [optional permissions](PERMISSIONS.md)
you granted, such as Automation, Bluetooth or Location Services. Check for separate module
entries as well.

To reset a specific grant for the release app from Terminal, run the matching line while
Rebrab is still installed and closed.

```sh
tccutil reset Accessibility com.amanthanvi.rebrab
tccutil reset ScreenCapture com.amanthanvi.rebrab
tccutil reset AppleEvents com.amanthanvi.rebrab
tccutil reset BluetoothAlways com.amanthanvi.rebrab
```

## Restore default spacing after uninstall

If Rebrab is already gone and you want the macOS defaults, the following commands clear
**all custom spacing values for this Mac**, including ones you set with other tools.
Log out and back in for the change to take effect.

```sh
defaults -currentHost delete -globalDomain NSStatusItemSpacing
defaults -currentHost delete -globalDomain NSStatusItemSelectionPadding
```
