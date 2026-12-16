# Where Rebrab keeps its files

Use settings export for a one-time move or [Sync between Macs](#sync-between-macs)
for selected settings and saved layouts. Keep raw preferences, recovery files and
module data private. They can identify apps, devices, files and locations.

## Move your settings to another Mac

1. Open **Settings → Troubleshooting → Repair → Settings backups**. Choose
   **Export Settings…** and pick a new file. Check whether the current arrangement
   was included. If Rebrab couldn’t read it, save it as a profile and export again.
2. On the other Mac, open the same page and choose **Import Settings…**. Review
   the preferences, final profile names and any warning about existing folder sync.
   Choose **Import Settings** to confirm.
3. In **Profiles**, review a layout and choose **Apply**. Import adds inactive copies.
   A name already in use gets a numbered suffix. Your existing profiles stay intact.

The file is readable JSON. A meeting title or other private label can appear in an
item identifier, even for a locked section. The file can hold up to 100 profiles
including the current layout, and up to 16 MiB. It carries selected preferences for
gestures, timing, Search, appearance and the Bar, along with profile layouts, pins
and spacers. Permissions, network access, scripts, shortcuts, automatic hiding,
groups, custom names and images, module state, sync and display bindings stay local.

**Undo Import…** in the same session can remove untouched copies and restore
the previous preferences. If you edit or activate a copy, or leave the session,
check the imported profiles individually. A [settings backup](RESET_AND_UNINSTALL.md#repair-tools)
is taken before import. An interruption can leave some of the new profiles in place.

### Transfer complete saved profiles

Use **Export Profiles…** to include more of a saved profile, such as its appearance,
shortcuts and notch arrangement. Save the current setup as a profile first.

1. On the first Mac, right-click Rebrab's icon in the menu bar and choose **Settings…**. If
   Settings shows a single page, click **All Settings**.
2. Choose **Profiles**. If it’s missing, enable it in **Modules** first. To keep your current
   settings, type a name and click **Save Current**.
3. Click **Export Profiles…**. To save one profile, use **Export…** in that profile's menu.
4. On the other Mac, open the same page, click **Import Profiles…** and pick the file.
5. Click **Apply** on the profile you want.

Choose [automatic scripts](PERMISSIONS.md#automatic-scripts) again on the new Mac.
An imported profile can retain display and Space links. A Space from another Mac
never matches. Exports may name items even in locked sections. Share them carefully.

## Sync between Macs

1. Under **Settings → Profiles → Sync between Macs**, click **Choose Folder…** on
   each Mac. Choose the same private, downloaded folder in iCloud Drive or another
   file provider. Selecting a folder starts a comparison. **Sync Now** checks again.
2. Review the differences. **Share This Mac’s Version** writes a new revision.
   **Use Shared Version** backs up local sync data, applies visibility preferences and
   updates saved profiles with matching names, including case. It adds new profiles
   and keeps local-only profiles. It activates no profile.
3. Optionally turn on **Share local changes automatically**. With Profiles enabled
   and Rebrab running, it checks every two minutes. Once both sides agree, local edits
   can publish automatically while the shared revision is unchanged. Review incoming
   edits and conflicts in Profiles. Pending decisions pause automatic checks.

The folder holds readable `Rebrab Sync <UUID> <sequence>.json` files with revision
IDs and dates, visibility gestures and timing, profile names, item identifiers,
sections, order, pins, Always Hidden state and spacers. Identifiers may contain
private labels such as meeting names, including those in locked sections. Anyone
with folder access can read these files. Only use a folder whose writers you trust.
Scripts, permissions, shortcuts, custom item names, groups, display settings and
profile bindings stay local. Your provider handles transfers and retention.

**Disconnect** forgets the folder on this Mac. Shared history remains, including
older revisions. Disconnect all participants before deleting an unwanted sync
history. For a partial change, use **Restore Previous Settings…** in **Profiles**.
It saves the current state, restores visibility and matching profiles and turns off
automatic sharing. Added profiles stay. [Repair](RESET_AND_UNINSTALL.md#repair-tools)
has separate backups for other preferences and the live layout.

## Files and folders

| Build | Bundle identifier |
|---|---|
| Rebrab | `com.amanthanvi.rebrab` |
| Rebrab Dev, including `devrun.sh` | `com.amanthanvi.rebrab.dev` |
| Rebrab Test, unsigned | `com.amanthanvi.rebrab-test` |

The paths below use the released app's identifier. The other builds use their own identifier in
the same places. Where builds share a file, the table says so.

### Settings and profiles

| Path | What it holds |
|---|---|
| `~/Library/Preferences/com.amanthanvi.rebrab.plist` | App and notch preferences, including approved apps, network switches, update state, folder bookmarks, selected Weather places and Shelf references. See [The preferences file](#the-preferences-file). |
| `~/Library/Preferences/com.amanthanvi.rebrab.module.automation.plist`, `….module.triggers.plist`, `….module.widgets.plist` | Optional module settings. These can include script paths, trigger conditions, widget URLs and Weather coordinates. |
| `~/Library/Application Support/Rebrab/Profiles/` | One JSON file per profile and `profiles.json` with the list and display and Space links. All builds share this folder. |

If you use [Bluetooth triggers](PERMISSIONS.md#bluetooth), the Triggers module also keeps a random
key in your login keychain. Its service name is `com.amanthanvi.rebrab.module.triggers.bluetooth-address-key`
for the release build. That key lets Rebrab recognize a device without storing its address in
the trigger. Choose devices again on a new Mac.

### Clipboard and Agents

| Path | What it holds |
|---|---|
| `~/Library/Application Support/Rebrab/Clipboard/com.amanthanvi.rebrab/` | Encrypted copies, search indexes and pins in `history.sqlite` and its SQLite side files. `settings.bin` holds encrypted choices. Pending markers help finish interrupted changes. Rebrab requests exclusion from backups. |
| `~/Library/Application Support/Rebrab/AgentHooks/com.amanthanvi.rebrab/Backups/` | Original agent configuration files, potentially including secrets. An empty backup marks a newly created file. Successful hook removal deletes the corresponding backup. |
| `~/.codex/hooks.json` and `~/.claude/settings.json` | Default hook locations. A selected folder or custom agent home can change these. Check the paths in **Settings → Notch → Agents**. |
| `com.amanthanvi.rebrab/agent.sock` in the per-user macOS temporary folder | Local [agent status](PERMISSIONS.md#agents) socket. Session information stays in memory. |

[Clipboard History](PERMISSIONS.md#clipboard-history) uses separate, non-synchronizing
login keychain entries under service `com.amanthanvi.rebrab.clipboard`, accounts
`history` and `settings`. Clearing history deletes the history key before removing
the database. Deleting either key manually can make saved data unreadable.
[Remove agent hooks](RESET_AND_UNINSTALL.md#remove-agent-hooks) before removing
the app or backups.

### Files Rebrab rebuilds or keeps for itself

Leave these files alone while Rebrab is running. Keep them out of dotfiles.

| Path | What it holds |
|---|---|
| `~/Library/Caches/com.amanthanvi.rebrab/imageCache.plist` | Pictures of menu bar items, so they show at once after a restart |
| `~/Library/Caches/com.amanthanvi.rebrab/nowPlaying.plist` | Only the title, artist or playback state requested by active widgets. It exists only while such a widget is on, is deleted when none is and when Rebrab quits, and Rebrab deletes any left by a crash at its next launch. Mode 0600, in a folder that is 0700. |
| `~/Library/Application Support/com.amanthanvi.rebrab/Tips/` | Which tips you have seen |
| `~/Library/Application Support/com.amanthanvi.rebrab/StandIns/` | What Rebrab's helper items show, and which of them to hide |
| `~/Library/Application Support/com.amanthanvi.rebrab/Run/` | Per-host authenticated local socket (`e-<pid>.sock`, mode 0600 in a 0700 folder) for pushing profile switches and host-quitting notices to bundled modules. Falls back to the per-user Darwin temporary directory if the primary path exceeds 103 UTF-8 bytes. |
| `~/Library/Application Support/Rebrab/com.amanthanvi.rebrab/identity.json` | Learned labels that help Rebrab identify multiple items from the same app |
| `~/Library/Group Containers/3SW53F7NYJ.com.amanthanvi.rebrab/` | Whether Rebrab's Control Center controls show as on |

### Recovery state, file grants and backups

Keep these files on this Mac and out of dotfiles. Deleting them loses the saved recovery
record, file picks or backup copies.

| Path | What it holds |
|---|---|
| `~/Library/Application Support/Rebrab/journal.json` | The original menu bar order and outstanding Per-app changes, including individual Apple switches. **Restore Original Layout and Quit** and visibility recovery rely on it. All builds share it. |
| `~/Library/Application Support/Rebrab/com.amanthanvi.rebrab/grants.plist` | Bookmarks for the files you picked for Menu Bar Layout Access and Control Center access. If you delete it, pick the files again unless Rebrab has Full Disk Access. |
| `~/Library/Application Support/Rebrab/Profiles/Sync Recovery/` | Local snapshots of visibility and matching profile data from before a sync or its restore. The Profiles pane offers the latest saved restore point for this build. |
| `~/Library/Application Support/Rebrab/com.amanthanvi.rebrab/SettingsBackups/` | Ten newest settings backups, including manual backups and snapshots before settings resets, profile imports and settings restores. |
| `~/Library/Application Support/Rebrab/com.amanthanvi.rebrab/LayoutBackups/` | User-saved and automatic layout backups. Rebrab normally keeps the newest ten of each kind. |
| `~/Library/Application Support/Rebrab/com.amanthanvi.rebrab/ControlCenterBackups/` | Up to ten safety copies of Control Center's app list. Rebrab attempts a copy before changing the list for Per-app hiding or restoring it. |
| `~/Library/Application Support/Rebrab/com.amanthanvi.rebrab/SetAside/` | [Copies of unreadable data](RESET_AND_UNINSTALL.md#reset-everything). Rebrab keeps all manual copies of layouts, groups and folder pictures, and the newest three automatic copies of missing hidden items. |

Rebrab tries to save a layout backup before applying a profile, importing profiles, resetting or
restoring a layout, and rebuilding the saved layout. To see the backups, choose **Show Backups in
Finder** under **Layout backups** in **Settings → Troubleshooting → Repair**.

### Process locks

Keep these files in place while Rebrab or its tools are running.

| Path | What it does |
|---|---|
| `~/Library/Application Support/Rebrab/Thaw.instance.lock` | Stops two copies of Rebrab running at once. Rebrab and Rebrab Dev share it. Rebrab Test uses `Thaw.test.instance.lock`. |
| `~/Library/Application Support/Rebrab/mechanism.lock` | Coordinates writes to the menu bar order table, the Control Center list and the recovery journal across Rebrab builds and tools. |

### Files that are yours

| Path | What it holds | Sync it? |
|---|---|---|
| `~/Library/Application Support/Rebrab/Shelf/com.amanthanvi.rebrab/` | Copies of files supplied as promises, such as a photo dragged from Photos. Files dropped from disk stay in place. Save any promised copies you need elsewhere before removing or letting them expire. | No |
| The location you choose in Software Update | A verified disk image saved by **Download and Verify…**. You can eject and delete it after installing the update. | No |

### Logs and diagnostics

Detailed logs and sample pictures can include app names, menu bar text and other private information.
**Export…** can include sample pictures in the diagnostics archive. Review the contents locally
and share only redacted excerpts. Keep these files out of dotfiles.

| Path | What it holds |
|---|---|
| `~/Library/Logs/Rebrab/thaw_<date>.log` | The detailed file log. Release follows **Settings → Troubleshooting → Diagnostics → Detailed logging**. Debug enables it at launch. |
| `~/Library/Logs/Rebrab/item-dump-<time>.json` | A list of menu bar items written by `rebrab://dump-items` (external senders need approval each time). **Settings → Troubleshooting → Diagnostics → Files for a bug report → Item list → Save…** writes directly to the chosen file without leaving a copy in `Logs/`. **Export** leaves item dumps out of the diagnostics archive. Rebrab keeps at most 5 dumps for at most 2 days (or the log retention if shorter), pruned on write, log rotation and launch. A reveal lock prevents either route from writing the dump. The file contains positions, names and text, and any program running as you can read it. |
| `ThawCaptureDiagnostics-<number>` in your temporary folder | Sample item pictures, saved while detailed logging is on |
| `rebrab-link/<number>-<UUID>` in your temporary folder | A temporary copy of an imported profiles file. Rebrab removes it after reading it. A crash can leave a copy until the next launch or macOS cleanup. |

### Helpers

Rebrab ships small helper apps inside its own bundle. Two of them keep a setting of their own.

| Path | What it holds | Sync it? |
|---|---|---|
| `~/Library/Preferences/com.amanthanvi.rebrab.extra.focus.plist` | Access you granted to the Focus folder, so Rebrab's Focus item can show which Focus is on | No |
| `~/Library/Preferences/com.amanthanvi.rebrab.extra.timemachine.plist` | The Time Machine helper's **Show Only While Backing Up** setting, if the helper was used. Layout omits the Time Machine stand-in on macOS 27. | Yes |

Rebrab stores no settings for its other helpers, the screen capture service or the Now Playing
adapter. `rebrabctl`, a tool for developers that is not part of the app, stores none either.

## The preferences file

Avoid copying the whole preferences file or committing it to a dotfiles repository.
A running copy can overwrite edits. For individual settings, quit Rebrab first and
exclude sensitive or machine-specific entries. Examples include the following.

| Keys | Why they stay on this Mac |
|---|---|
| `SettingsURI*`, `WidgetsNetworkAccess`, `NotchNetworkModules`, `RebrabUpdate*` | Approved applications, identities and network choices |
| `ProfileSyncV1`, `ProfileSyncRecoveryV1` | The chosen folder bookmark, accepted sync state and local recovery reference |
| `Notch.*`, `NotchEnabledModules`, `NotchSuiteEnabled` | Module choices, local file references, location, agent setup and pending recording changes |
| `MenuBarLayoutTableBookmark`, `NativeAppHidingAppListBookmark`, `NativeVisibilityRecoveryFileBookmark` | Legacy file grants. New picks go in `grants.plist`. |
| `DisplayIceBarConfigurations`, `KnownDisplays`, `MenuBarSearchSavedPosition` | Local display IDs and Search position |
| `UnresponsiveMenuBarItems`, `CannotCompleteMenuBarItems`, `StrandedMenuBarItems`, `MenuBarFailureLedgerVersion` | Learned behavior on this Mac |
| Keys starting with `SU`, if present | Legacy updater preferences |

Grant macOS permissions again on the new Mac.

macOS 27 keeps the menu bar order in its own file. Rebrab records each item’s section.

## Settings that belong to macOS

Rebrab changes a few settings that macOS owns. They belong to this Mac, so keep them out of
dotfiles.

- **Menu bar spacing** uses `NSStatusItemSpacing` and `NSStatusItemSelectionPadding`
  for this Mac (`defaults -currentHost`). Set it in **Settings → Displays**.
- **Automatically hide and show the menu bar** persists after Rebrab quits. Change
  it in **Settings → Displays → Spaces**.
- **Menu bar order** uses the file selected for Menu Bar Layout Access.
- **Control Center’s app list** is changed by Per-app hiding. The [optional Apple
  item controls](PERMISSIONS.md#menu-bar-layout-access) also change individual
  switches in Control Center and the separate Input menu preference.
- **Desktop icons** can be hidden by a widget through a Finder preference. Show
  them again before removing the widget.

Before removing these files, [restore your original menu bar and quit](RESET_AND_UNINSTALL.md#uninstall).
