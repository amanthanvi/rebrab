# Reset or uninstall

If you want to undo Rebrab’s menu bar changes and remove the app, go straight to
[Uninstall](#uninstall). For a problem with a single item, start with a repair.

To open Settings, right-click Rebrab’s icon and choose **Settings…**. If you see just one page,
click **All Settings**. If the icon is gone, use [these steps](../FREQUENT_ISSUES.md#rebrabs-own-icon-is-missing).

## Repair tools

Open **Settings → Troubleshooting → Repair**. Start with the narrowest repair that
addresses the problem. Keep a copy of any settings you want before making changes.

| Problem | Tool | What it does |
|---|---|---|
| A missing item | Restore Missing Items… | Opens visibility recovery and stops normal hiding. Review app and Apple item switches. Your layout stays. |
| A stuck menu bar | Restart Menu Bar… | Restarts the menu bar and relaunches Rebrab with your layout. |
| Items that won’t stay put | Rebuild Saved Layout… | Backs up the current layout and writes the saved one again. Overflowed items and Apple items stay in place. Requires readable menu bar order. |
| A stuck permission | Reset Permissions… | Tries to restore Per-app changes, disconnects sync, clears Accessibility, Screen Recording and the two file picks, then quits. See [exceptions and Full Disk Access](PERMISSIONS.md#menu-bar-layout-access). |

### Restore a backup

- **Settings backups → Back Up Now** saves selected preferences on this Mac. Choose
  **Restore Previous Settings…** or expand **Earlier backups** and choose **Restore…**.
  Rebrab keeps the newest ten backups and saves one before a settings reset, profile
  import or settings restore. They cover menu bar behavior, visibility, appearance,
  Search, the Rebrab Bar and display preferences. Spacing changes take effect when
  affected apps relaunch.
- **Layout backups → Restore Previous Layout…** restores item order and sections.
  Choose **Restore…** beside an older entry for a different date. Rebrab saves the
  current layout first. If the section is missing, check Menu Bar Layout Access.
  A failed profile switch can attempt one automatic layout repair. Check the result
  before retrying. Settings changes and scripts may already have taken effect.
- **Profiles → Sync between Macs → Restore Previous Settings…** restores the visibility
  settings and matching profiles from before a [sync](FILE_LOCATIONS.md#sync-between-macs).
  Added profiles stay. Automatic sharing turns off.

A settings backup cannot recover permissions, approvals, network choices, sync setup,
scripts, shortcuts or custom images. [Export saved profiles](FILE_LOCATIONS.md#move-your-settings-to-another-mac)
separately. Keep the [recovery journal](FILE_LOCATIONS.md#recovery-state-file-grants-and-backups)
to restore the Mac’s original order and visibility switches.

## Reset the layout

Use this when items sit in the wrong section and dragging them doesn't fix it.

1. Right-click Rebrab's icon in the menu bar and choose **Settings…**.
2. Choose **Layout → Options**.
3. Click **Reset Layout…** and pick a section for all movable items except Rebrab’s own icon.

## Reset everything

**Settings → Troubleshooting → Reset → Reset Rebrab…** resets preferences, clears
shortcuts and saved app approvals, disconnects sync and turns off automatic update
checks, widget web access, the notch and its network access. It also clears the welcome
state, dismissed tips and cached item pictures. [Repair](#restore-a-backup) can restore
only the preferences included in a settings backup.

The layout, groups, folders, saved profiles, shared files and macOS permissions remain.
You can switch off Scripts, Triggers, Widgets or Profiles under **Settings → Modules**.
Module data such as Weather places, Shelf files, encrypted Clipboard History and its
recording choice can remain. Installed agent hooks can still run. To erase copies and
end recording, use **Revoke Access…** in [Clipboard History](PERMISSIONS.md#clipboard-history).
To stop installed hooks, [remove them separately](#remove-agent-hooks).

### If Layout cannot read saved data

Reset leaves unreadable layouts, groups and folders intact. **Set Aside…** in the
affected part of Layout saves a checked copy under
`~/Library/Application Support/Rebrab/<app ID>/SetAside/` before keeping what Layout
can show. Rebrab has no automatic restore for these copies. Keep them for recovery.

Until an unreadable layout is set aside, Rebrab won’t overwrite it. If setting groups
aside leaves none, saved profiles retain their own groups across restarts until you
edit the groups or apply a profile with others. Undoing that change preserves them
again. Reset keeps the `MenuBarItemGroupManager.setAsideLeftNone` preference.

## Remove agent hooks

**Remove hooks before moving or deleting Rebrab.** Disabling Agents or quitting
Rebrab stops the listener. Codex or Claude Code can still invoke the helper at its
installed path.

1. Open **Settings → Notch → Agents**. If necessary, choose **Manage agent hooks…**.
   These controls are available even when Agents is off.
2. Check the file path for each agent. Use **Choose folder…** if the original
   configuration is elsewhere. Choose **Remove hooks…** or **Review hooks…**
   and check the preview. Confirm **Remove hooks** for each installation.
   Rebrab removes matching groups and deletes the private backup after checking
   the result. A file it created may be removed if empty.
3. If Rebrab finds no hooks, check the original folder before choosing **Forget
   installation** or **Delete leftover backup**. These leave the displayed
   configuration unchanged. A [leftover backup](FILE_LOCATIONS.md#clipboard-and-agents)
   can contain secrets. Delete it only when you no longer need it.
4. If entries were modified or the app is already gone, preserve the current
   configuration and any backups. Review the agent’s `hooks.json` (Codex) or
   `settings.json` (Claude Code) locally. Remove only the groups that invoke
   `Contents/Helpers/rebrab-agent-hook` for the intended build. Preserve unrelated
   settings and any later edits. Check Codex’s `/hooks` or the agent’s configuration
   after reloading it.

## Uninstall

1. [Export profiles](FILE_LOCATIONS.md#move-your-settings-to-another-mac) and save any
   Shelf copies you need elsewhere. Choose **Disconnect** in **Profiles → Sync between
   Macs** if connected. Shared files remain in your selected folder.
2. [Remove agent hooks](#remove-agent-hooks). To discard clipboard history and pins,
   choose **Settings → Notch → Clipboard History → Revoke Access…** and confirm.
   If the module is off, use **Clear History…** without switching it on. Clearing
   alone preserves the recording choice for a later installation.
3. In **Settings → Displays**, undo changes to spacing or automatic hiding. If a
   widget hid desktop icons, show them again. Turn off **Launch at Login** in
   **Settings → General**.
4. Quit other menu bar managers. Before withdrawing access, right-click Rebrab’s
   icon and choose **Restore Original Layout and Quit…**, or use the same command
   in **Settings → Layout → Options**. Confirm **Restore and Quit**. It tries to
   restore Per-app changes, individual Apple switches and the order saved before the
   first move. This can undo later manual rearrangements. If the command is disabled
   and there are no changes to restore, choose **Quit Rebrab**.
5. Check **System Settings → Menu Bar → Allow in Menu Bar**, any Apple switches
   you managed and **Keyboard → Text Input** for the Input menu. If restoration
   failed, **keep the app and its [recovery files](FILE_LOCATIONS.md#recovery-state-file-grants-and-backups)**.
   Restore [file access](PERMISSIONS.md#menu-bar-layout-access), temporarily turn off
   macOS menu bar auto-hide if the bar is unreadable and try again. If Rebrab is
   already gone, re-enable missing items in System Settings.
6. Once Rebrab has quit and the restore is complete, [revoke permissions](#revoke-permissions)
   as needed and drag Rebrab from Applications to the Trash.

## Remove what is left

This is optional. Quit every build of Rebrab and back up anything you want to keep first.
In Finder, choose **Go → Go to Folder…** (⇧⌘G), open each parent folder and move the entries
you no longer need to the Trash. Some may be absent.

**Keep the shared folders if you use another build.** Every build uses
`~/Library/Application Support/Rebrab/` for profiles and the recovery journal, and
`~/Library/Logs/Rebrab/` for file logs. The support folder also holds backups, set-aside data,
sync recovery points, Shelf copies, Clipboard History and agent hook backups. Losing the journal
can prevent Rebrab from undoing earlier menu bar changes.

| Folder | Entries for the release build |
|---|---|
| `~/Library/Preferences/` | `com.amanthanvi.rebrab.plist` and preferences beginning with `com.amanthanvi.rebrab.module.` or `com.amanthanvi.rebrab.extra.` |
| `~/Library/Application Support/` | `com.amanthanvi.rebrab` and the shared `Rebrab` folder described above |
| `~/Library/Caches/` | `com.amanthanvi.rebrab` |
| `~/Library/Logs/` | The shared `Rebrab` folder |
| `~/Library/Group Containers/` | `3SW53F7NYJ.com.amanthanvi.rebrab` |

For Rebrab Dev or Rebrab Test, use the [corresponding bundle identifier](FILE_LOCATIONS.md#files-and-folders).
Keep macOS’s own menu bar and Control Center files intact. Check your chosen sync folder,
exported profiles, diagnostics and downloaded disk images separately.

If you used Clipboard History, first [clear the history](PERMISSIONS.md#clipboard-history).
For a complete removal, after quitting and discarding this build’s clipboard data,
check Keychain Access for `com.amanthanvi.rebrab.clipboard`, accounts `settings`
and `history`. Deleting the keys makes any remaining encrypted data unreadable.

If you used [Bluetooth triggers](PERMISSIONS.md#bluetooth), a key can remain in your login
keychain. In Keychain Access, the release build’s service is
`com.amanthanvi.rebrab.module.triggers.bluetooth-address-key`, account `key`. Removing it means
you’ll need to select the devices again if you restore saved triggers.

## Revoke permissions

Open **System Settings → Privacy & Security** and review the Rebrab entries under
Accessibility, Screen Recording, Full Disk Access and any [optional permissions](PERMISSIONS.md)
you granted. Check Automation, Bluetooth, Calendars, Focus, Input Monitoring, Local
Network, Location Services and Paste from Other Apps, including separate module entries.
Check **System Settings → Notifications** for notification access.

To reset a specific grant for the release app from Terminal, run the matching line while
Rebrab is still installed and closed.

```sh
tccutil reset Accessibility com.amanthanvi.rebrab
tccutil reset ScreenCapture com.amanthanvi.rebrab
tccutil reset AppleEvents com.amanthanvi.rebrab
tccutil reset BluetoothAlways com.amanthanvi.rebrab
tccutil reset ListenEvent com.amanthanvi.rebrab
tccutil reset Calendar com.amanthanvi.rebrab
```

## Restore default spacing after uninstall

If Rebrab is already gone and you want the macOS defaults, the following commands clear
**all custom spacing values for this Mac**, including ones you set with other tools.
Log out and back in for the change to take effect.

```sh
defaults -currentHost delete -globalDomain NSStatusItemSpacing
defaults -currentHost delete -globalDomain NSStatusItemSelectionPadding
```
