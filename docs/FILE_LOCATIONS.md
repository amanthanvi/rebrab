# Where Rebrab keeps its files

This page lists the files and folders Rebrab writes in your home folder. It also says which ones
you can copy to another Mac or keep in a dotfiles tool such as chezmoi.

## Move your settings to another Mac

Profiles are the supported way. A profile holds your layout, appearance, shortcuts and most
settings, and Rebrab can save profiles to a file and read them back. Export writes saved profiles
only, so save your current settings as a profile first.

1. On the first Mac, right-click Rebrab's icon in the menu bar and choose **Settings…**. If
   Settings shows a single page, click **All Settings**.
2. Choose **Profiles**. If it’s missing, enable it in **Modules** first. To keep your current
   settings, type a name and click **Save Current**.
3. Click **Export Profiles…**. To save one profile, use **Export…** in that profile's menu.
4. On the other Mac, open the same page, click **Import Profiles…** and pick the file.
5. Click **Apply** on the profile you want.

**After an import:**
- To allow [automatic scripts](PERMISSIONS.md#automatic-scripts), choose the files again on this Mac.
- A profile linked to a display or a Space on the first Mac keeps that link, but a Space from
  another Mac never matches.

## Files and folders

Rebrab comes in three builds, each under its own bundle identifier:
- `com.amanthanvi.rebrab`, the released app;
- `com.amanthanvi.rebrab.dev`, Rebrab Dev, including builds installed with `devrun.sh`;
- `com.amanthanvi.rebrab-test`, Rebrab Test, any unsigned build.

The paths below use the released app's identifier. The other builds use their own identifier in
the same places. Where builds share a file, the table says so.

### Settings and profiles

| Path | What it holds | Sync it? |
|---|---|---|
| `~/Library/Preferences/com.amanthanvi.rebrab.plist` | Your settings, including any notch preferences from development builds | Only with care. See [The preferences file](#the-preferences-file). |
| `~/Library/Preferences/com.amanthanvi.rebrab.module.automation.plist`, `….module.triggers.plist`, `….module.widgets.plist` | The settings of Rebrab's optional modules, including references to scripts | Only with care: scripts and triggers can name files on this Mac |
| `~/Library/Application Support/Rebrab/Profiles/` | One `.json` file per profile, and `profiles.json`, which lists them with their display and Space links. Every build uses this folder. | Yes. Quit Rebrab before you replace it. Export and import is safer. |

If you use [Bluetooth triggers](PERMISSIONS.md#bluetooth), the Triggers module also keeps a random
key in your login keychain. Its service name is `com.amanthanvi.rebrab.module.triggers.bluetooth-address-key`
for the release build. That key lets Rebrab recognize a device without storing its address in
the trigger. Choose devices again on a new Mac.

### Files Rebrab rebuilds or keeps for itself

You can delete these, and Rebrab makes them again. None of them belong in dotfiles.

| Path | What it holds |
|---|---|
| `~/Library/Caches/com.amanthanvi.rebrab/imageCache.plist` | Pictures of menu bar items, so they show at once after a restart |
| `~/Library/Caches/com.amanthanvi.rebrab/nowPlaying.plist` | What is playing, for a widget's Now playing step: the title, the artist or whether it is playing, only the ones a widget uses. It exists only while such a widget is on, is deleted when none is and when Rebrab quits, and Rebrab deletes any left by a crash at its next launch. Mode 0600, in a folder that is 0700. |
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
| `~/Library/Application Support/Rebrab/journal.json` | The original menu bar order and outstanding Per-app hiding changes. **Restore Original Layout and Quit** and visibility recovery rely on it. All builds share it. |
| `~/Library/Application Support/Rebrab/com.amanthanvi.rebrab/grants.plist` | Bookmarks for the files you picked for Menu Bar Layout Access and Control Center access. If you delete it, pick the files again unless Rebrab has Full Disk Access. |
| `~/Library/Application Support/Rebrab/com.amanthanvi.rebrab/LayoutBackups/` | User-saved and automatic layout backups. Rebrab normally keeps the newest ten of each kind. |
| `~/Library/Application Support/Rebrab/com.amanthanvi.rebrab/ControlCenterBackups/` | Up to ten safety copies of Control Center's app list. Rebrab attempts a copy before changing the list for Per-app hiding or restoring it. |
| `~/Library/Application Support/Rebrab/com.amanthanvi.rebrab/SetAside/` | Copies of saved data this version couldn't read, each made and checked before Rebrab saved anything in its place. **Set Aside…** in Layout makes one for item groups and folders, holding their saved values and every folder picture, and another for a saved layout this version can't read, holding it with the saved order it read at launch and its list of hidden items; these are all kept. Rebrab makes one by itself for its list of hidden items that aren't on the bar, and keeps the newest three of those. Rebrab never reads a copy back. A Set Aside that leaves no groups also saves `MenuBarItemGroupManager.setAsideLeftNone` in the preferences file, so profiles keep their own groups, across restarts too, until you change the groups. |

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
| `~/Library/Application Support/Rebrab/Shelf/com.amanthanvi.rebrab/` | Development builds only. The notch Shelf's copies of files that apps offered only as promises, such as photos dragged from Photos, one folder per drop. Files you dropped from disk stay where they were; the Shelf only links to them. | No |

### Logs and diagnostics

Detailed logs and sample pictures can include app names, menu bar text and other private information.
**Export…** can include sample pictures in the diagnostics archive. Review the contents locally
and share only redacted excerpts. Keep these files out of dotfiles.

| Path | What it holds |
|---|---|
| `~/Library/Logs/Rebrab/thaw_<date>.log` | The detailed file log. Release follows **Settings → Troubleshooting → Diagnostics → Detailed logging**. Debug enables it at launch. |
| `~/Library/Logs/Rebrab/item-dump-<time>.json` | A list of menu bar items written by `rebrab://dump-items` (external senders need approval each time). **Settings → Troubleshooting → Diagnostics → Files for a bug report → Item list → Save…** writes directly to the chosen file without leaving a copy in `Logs/`. **Export** leaves item dumps out of the diagnostics archive. Rebrab keeps at most 5 dumps for at most 2 days (or the log retention if shorter), pruned on write, log rotation and launch. A reveal lock prevents either route from writing the dump. The file contains positions, names and text, and any program running as you can read it. |
| `ThawCaptureDiagnostics-<number>` in your temporary folder | Sample item pictures, saved while detailed logging is on |
| `rebrab-link/<number>-<UUID>` in your temporary folder | A profiles file you import from Settings, for the moment between choosing it and Rebrab reading it. Rebrab removes it when it reads it, and the folder when Settings closes on its own. Quitting Rebrab with Settings open, or a crash, can leave the folder (and after a crash a copy of the file) until Rebrab next starts, which removes it; macOS may also clear it. |

### Helpers

Rebrab ships small helper apps inside its own bundle. Two of them keep a setting of their own.

| Path | What it holds | Sync it? |
|---|---|---|
| `~/Library/Preferences/com.amanthanvi.rebrab.extra.focus.plist` | Access you granted to the Focus folder, so Rebrab's Focus item can show which Focus is on | No |
| `~/Library/Preferences/com.amanthanvi.rebrab.extra.timemachine.plist` | The Time Machine helper's **Show Only While Backing Up** setting, if the helper was used. Layout omits the Time Machine stand-in on macOS 27. | Yes |

Rebrab stores no settings for its other helpers, the screen capture service or the Now Playing
adapter. `rebrabctl`, a tool for developers that is not part of the app, stores none either.

## The preferences file

Most of `com.amanthanvi.rebrab.plist` is safe on another Mac. Some keys only make sense on the Mac
that wrote them.

| Keys | Why they stay on this Mac |
|---|---|
| `MenuBarLayoutTableBookmark`, `NativeAppHidingAppListBookmark`, `NativeVisibilityRecoveryFileBookmark` | Old file-access keys that can remain in legacy or migrated preferences. Rebrab saves new file picks in `grants.plist`. |
| `DisplayIceBarConfigurations`, `KnownDisplays`, `MenuBarSearchSavedPosition` | Display settings and the saved Search panel position, which use this Mac's display IDs |
| `UnresponsiveMenuBarItems`, `CannotCompleteMenuBarItems`, `StrandedMenuBarItems`, `MenuBarFailureLedgerVersion` | What Rebrab learned about the items on this Mac |
| Keys that start with `Notch.shelf.` | The Shelf's list, which points at files on this Mac |
| Keys that start with `SU`, if present | Local updater preferences from other builds |

If you keep the file in dotfiles:

1. Quit Rebrab before you replace it. A running Rebrab writes its own copy back.
2. Leave out the keys above.
3. Expect to grant Accessibility and Menu Bar Layout Access again on the new Mac. Permissions
   aren't stored in this file.

macOS 27 keeps the order of menu bar items in its own file, not in Rebrab's. Rebrab's file says
which section each item belongs in.

## Settings that belong to macOS

Rebrab changes a few settings that macOS owns. They belong to this Mac, so keep them out of
dotfiles.

- **Menu bar spacing:** `NSStatusItemSpacing` and `NSStatusItemSelectionPadding`, saved for this
  Mac only (`defaults -currentHost`). Set in **Settings → Displays**.
- **Automatically hide and show the menu bar.** A change in **Settings → Displays → Spaces**
  stays in effect after Rebrab quits.
- **The menu bar's saved order.** Rebrab reads and updates it with Menu Bar Layout Access.
- **Control Center's list of apps allowed in the menu bar.** Rebrab changes it when **Settings →
  Layout → Hiding method** is set to Per-app.

Before removing these files, [restore your original menu bar and quit](RESET_AND_UNINSTALL.md#uninstall).
