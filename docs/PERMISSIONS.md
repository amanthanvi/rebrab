# Permissions

## What Rebrab asks for

| Permission | Do you need it? | What Rebrab does with it |
|---|---|---|
| Accessibility | Yes | Sees and arranges menu bar items. Without it, nothing can be hidden. |
| Menu Bar Layout Access | Only to reorder items | Reads and changes the one file where macOS 27 keeps the menu bar's order. Without it, Rebrab still hides and shows items, but can't move them. |
| Control Center App List | For Per-app hiding | Changes the same app switches as System Settings → Menu Bar. Standard hiding works without it. |
| Screen Recording | No | Draws live previews of items and samples the menu bar's colors for its tint. |
| Location | Only for some triggers | The Triggers module reads the name of the Wi-Fi network and where the Mac is, for triggers on those. Asked when you save such a trigger. |
| Focus status | Only for Focus triggers | The Triggers module reads whether some Focus is on. macOS never says which. Asked when you save such a trigger. |
| Bluetooth | Only for Bluetooth device triggers | The Triggers module lists your paired Bluetooth devices and sees which are connected. Asked when you press **Allow Bluetooth Access** in the trigger editor or save such a trigger. |

On first launch, **Accessibility is the only required grant**. You can skip Menu Bar Layout Access
and grant it later. Rebrab doesn’t ask for Screen Recording during setup. If Accessibility is
missing on a later launch, the recovery screen also lists optional grants.

## Grant or check a permission

1. Right-click Rebrab's icon in the menu bar and choose **Settings…**.
2. If you see a single page, click **All Settings**. Choose **Privacy**.
3. Grant the one that is missing.

## Accessibility

Rebrab needs it to move items between sections. Hiding, revealing and rearranging all depend on it.

The **Reveal the menu bar** hotkey also uses it: when macOS auto-hides the menu bar, Rebrab moves the pointer up to the top edge and against it so the bar slides down, and it moves the pointer only if Accessibility is on and only while the bar is hidden on the display the pointer is on. The item outline (hovering a tile in Layout, or a result in Search, lights the real item on the menu bar) reads MenuBarAgent's own bar through Accessibility and the order table through the table grant, to be sure the item is drawn on the bar and where; without either it shows no outline rather than a wrong one. The **Hide the menu bar** choice in **Settings → Displays → Spaces** changes macOS's own Automatically hide and show the menu bar setting, the one System Settings changes, and needs no permission. The setting stays as you set it when Rebrab quits, and Reset All Settings, Restore and Quit and an uninstall leave it alone.

### If Accessibility is turned off while Rebrab runs

Rebrab filters some input itself: a Clock click while items are hidden (so Notification Center still opens), the Notification Center keyboard shortcut, and the second click of a show-on-click double-click. Those filters are event taps, which only an app trusted for Accessibility may keep. When Accessibility is turned off, Rebrab takes them out as soon as it notices: when macOS announces a change to the Accessibility list, when macOS disables one of the taps, or at the latest at its next 10-second check. It makes none while Accessibility is off, and makes them fresh when it's back. A Clock click already in progress keeps its tap until the click ends, at most 2 seconds. The HUDs' volume and brightness key tap goes the same way. Mouse-only listening (show on hover, tooltips) isn't affected. Reading whether Accessibility is on never asks for it.

Rebrab checks Accessibility every 10 seconds while the displays are awake, when macOS announces a change to the
Accessibility list, and whenever Rebrab or its Settings window comes to the front. While it's off:

- Layout says so above the bars, with **Open Privacy Settings…** and **Open System Settings**, and Rebrab's menu shows
  **Accessibility is off** with **Open Privacy Settings…**. Privacy says a permission was turned off while Rebrab was
  running.
- Shortcuts' item actions (Open Menu Bar Item, List Menu Bar Items and the hidden items list) and the `list-items`,
  `move-item` and `activate-item` links answer that Accessibility is off, instead of acting on the items Rebrab saw
  before.
- A profile, a layout backup or a swap isn't saved from the menu bar, because Rebrab can't see it. An automatic profile
  save waits and is made once Rebrab has read the bar again.

When it's back, Rebrab reads the menu bar again at once. If some apps still won't let Rebrab read their items about
20 seconds later, Layout offers **Relaunch Rebrab**, which asks them again. Rebrab never relaunches by itself.

### Menu Bar Access for Shortcuts

**List Menu Bar Items** uses Rebrab’s Accessibility access to read item names, which may
contain private information such as a meeting title. **Allow** grants access to every
shortcut during the session, including shortcuts launched by another app using the
`shortcuts` command. Rebrab keeps that approval in memory, separately from link approvals.

- **When Rebrab asks.** If there’s no active approval, you can grant access at your unlocked
  Mac. The request expires after a minute. Allowing it lets the same shortcut continue if
  Rebrab is ready and still has Accessibility.
- **When the request fails.** Rebrab won’t prompt while another approval dialog is open,
  for a minute after a denial or during the pause between prompts. That pause grows from
  a few seconds to five minutes after consecutive refusals or unanswered requests.
  Zen Mode blocks new approvals and closes any pending prompt. Existing approvals still work.
- **When approval ends.** Quitting Rebrab, locking the Mac, switching users, sleeping the
  Mac or displays, enabling a reveal lock, editing approved apps, resetting all settings
  or turning off **Let apps change settings** ends access and cancels a pending prompt.
  You can also choose **Settings → Privacy → End Menu Bar Access Now**. A shortcut can
  still request access while **Let apps change settings** is off, and turning it back on
  keeps that approval.

[ADR 0017](adr/0017-accept-a-same-user-writable-approval-list-gate-the-menu-bar-deputy-in-memory.md)
explains this design.

### If Accessibility stays off

If Rebrab still asks for Accessibility after you switch it on, remove it from the list with −, then add the app again with + and switch it on: the old entry can belong to another copy of the same build.

To reset it and be asked again, run this in Terminal:

```sh
tccutil reset Accessibility com.amanthanvi.rebrab
```

Then open Rebrab and grant it when the prompt appears. For a different build, use its [bundle identifier](FILE_LOCATIONS.md#files-and-folders).

## Menu Bar Layout Access

Choose `com.apple.MenuBar.plist` in the file picker to let Rebrab read and update the menu bar
order. Picking the file grants access to that file alone. Each build keeps its own grant.
Rebrab can then move items without moving your pointer, and list items in overflow by name.

If you dismiss the picker, you can choose the file again or use **Full Disk Access**. Full Disk
Access is a broader macOS permission. Choosing the specific file is enough for ordering.

**Control Center App List** is a separate grant. For Per-app hiding, choose
`group.com.apple.controlcenter.plist`. It also lets Layout list apps whose items are switched
off in **System Settings → Menu Bar**. Rebrab accepts Full Disk Access for this file as well.

Each time Rebrab changes Control Center's app list (Per-app hiding, switching hiding methods, restoring at launch or on quit, `--restore-per-app-hides`, or the recovery screen), it first saves a copy of the list as it was. If that copy can't be saved, Rebrab still switches apps back on (and says so in recovery), but switches nothing off. The copies are in `~/Library/Application Support/Rebrab/<bundle identifier>/ControlCenterBackups`, readable only by you, and Rebrab keeps the newest 10. If a change goes wrong, you can see there which apps were switched on before.

**Settings → Troubleshooting → Repair → Reset Permissions…** stands down menu bar control, drains in-flight moves, switches active Per-app hides back on (when this build holds Control Center access), revokes both picked-file bookmarks (`com.apple.MenuBar.plist` and `group.com.apple.controlcenter.plist`), and clears Accessibility and Screen Recording for this build. Saved layouts, profiles, other builds' grants, Full Disk Access, and unrelated bookmarks stay untouched. If Full Disk Access is enabled, turn it off in **System Settings → Privacy & Security → Full Disk Access**. If Control Center access is already missing while Per-app hides remain, Reset Permissions still clears the grants, saves a notice listing the apps left to restore (and shows it at the next launch until dismissed), and includes it if a system permission reset fails.

## Screen Recording

You can refuse this one. Hiding, revealing and moving items in the menu bar work without it.

With it, when you open a hidden item from the Rebrab Bar, Rebrab takes a new picture of the item once its menu closes, so macOS shows its screen recording indicator for a moment.

Rebrab shows hidden items on the menu bar to take their pictures only when you press **Capture Hidden Items** in Layout, whichever hiding method you use. Until then, an item without a picture shows as its app's icon.

Without it:

- The Rebrab Bar, search and Layout draw each item as its app's icon instead of a live preview.
- Tooltips, and the tint sampled from the menu bar's colors, are off.
- Rebrab takes no picture at all: every capture asks for a ticket that isn't given without the permission, so opening Search, the Rebrab Bar or Layout never raises the Screen Recording request. Rebrab reads the permission with a preflight check that never asks.

A widget's **Another item’s image** step shows only the pictures Rebrab already took for Layout, read from Rebrab's image cache file. It takes no picture itself and never asks for Screen Recording. Rebrab itself says whether the pictures can be shown: when it finds Screen Recording missing or revoked (at launch, and whenever the permission changes), it deletes its image cache file and marks the pictures as not valid, and the step shows a placeholder. When app icons are turned on it only marks them as not valid: the file is Rebrab's own cache, which it still uses for Search and other lists. Otherwise the step shows the last picture Rebrab saved, however old: Rebrab saves one only when a capture changes something, and captures only while Layout, Search or the Rebrab Bar is open or a hidden item changes. A file in a format this build doesn't know also shows nothing.

### If Screen Recording is turned off while Rebrab runs

Rebrab checks Screen Recording every 10 seconds while it's on, and whenever Rebrab or its Settings window comes to the
front. It takes the permission as gone only when two checks a second apart agree, or when macOS refuses a capture
because the permission was turned off. Then Rebrab stops every capture at once, deletes its image cache file as above,
and draws app icons. Layout's notice then opens System Settings rather than asking again, since macOS doesn't ask twice.
When the permission is back, Layout offers **Relaunch Rebrab** in case captures still fail until then.

### macOS keeps asking after you said yes

1. Open **System Settings → Privacy & Security → Screen Recording**.
2. Remove Rebrab from the list.
3. Add it again.

## Location, Focus status and Bluetooth

These belong to the Triggers module, not to Rebrab itself, and each is asked for only when you save a trigger that cannot work without it. Bluetooth can also be asked for earlier, by the button in the editor, because choosing a device means listing your paired ones. The trigger shows the state of each permission it needs. Until it is allowed the trigger waits and does nothing: it doesn't guess. If you decline, nothing else changes, and you can allow it later in **System Settings → Privacy & Security**.

Reading a Wi-Fi network's name needs Location because macOS treats the name as location data. A trigger on "not connected to Wi-Fi" needs nothing. Focus status says only that some Focus is on, never which, so a Focus trigger can't tell Work from Sleep.

### Bluetooth

A Bluetooth device trigger watches one paired device. macOS lets an app list paired devices and see which are connected only after you allow Bluetooth.

- **What is asked, and when.** The Triggers module asks once. The prompt appears when you press **Allow Bluetooth Access** in the trigger editor, or when you save an enabled trigger that uses a Bluetooth device and access hasn't been decided. While every trigger is switched off nothing is asked: switching them on asks for what the enabled ones need. Opening the editor, **Right now** and **Test Run** never ask: without access they read "Can't tell yet" and the editor shows the button. Rebrab itself asks for nothing at launch.
- **Why.** To list your paired devices and to see each connect and disconnect. Rebrab never scans for new devices, connects to one, or reads what a device sends.
- **What it keeps.** The name you chose, a keyed hash (HMAC-SHA256) of the device's Bluetooth address to tell devices apart, and an ID for the key that made the hash. The key is 32 random bytes the module makes the first time it needs one and keeps as a generic password in your login keychain, under a service named for the module. The module asks the keychain not to show a dialog; if it would need to, because your login keychain is locked or the key was made by a differently signed build, the key is treated as unavailable and Bluetooth readings stay "Can't tell yet". The editor then says so and asks you to unlock the login keychain and press **Refresh Devices** first, and offers **Reset Bluetooth Key** for when that doesn't help. A reset deletes the key and makes a new one, after which saved Bluetooth triggers ask you to choose their device again. If the key is missing for another reason, the editor says it can't read its key. The keychain's answer is remembered until a wake, **Refresh Devices** or a reset, so a locked keychain isn't asked again at every Bluetooth event, and nothing reads the key before Bluetooth access is granted. None of this has been confirmed on a real Mac yet. No other app can read an address from the trigger file. If the keychain item is lost, the module makes a new key, no saved hash matches it, and each Bluetooth trigger reads "Can't tell yet" until you choose its device again, which the editor asks for. Only the name is shown. Addresses are not written to logs, and Recent Activity shows the trigger's own name or "A trigger", never the condition.
- **Whose permission it is.** Observed live on macOS 27.2 (2026-11-24): the Triggers module makes the request, but macOS checks it against Rebrab's own app identity (`Sub:` Rebrab's bundle ID in tccd's log), so the prompt reads **"Allow “Rebrab.app” to use Bluetooth?"** ("Rebrab Dev.app" for the development build) and the switch appears as **Rebrab** under **System Settings → Privacy & Security → Bluetooth**. Without a usage description in Rebrab's own Info.plist, macOS denied the request without a prompt (tccd `auth_reason` 8), so both Rebrab's Info.plist and the module's carry the same `NSBluetoothAlwaysUsageDescription`. The module is not sandboxed and needs no Bluetooth entitlement.
- **How it watches.** IOBluetooth tells the module when any paired device connects, and when a connected one disconnects, so nothing polls. Some Low Energy devices may connect without a notice, so the connections are read again when the Mac wakes, and each device found then is watched for its disconnect. An app coming to the front reads only whether access changed, and each connect or disconnect checks that access is still there. A script run by a script trigger inherits the module's access, as with Location and Focus.
- **To revoke.** Turn **Rebrab** off under **System Settings → Privacy & Security → Bluetooth**, or run `tccutil reset BluetoothAlways <Rebrab's bundle ID>`. Triggers that use it wait and do nothing until it is allowed again.

The other Triggers conditions (Time Machine, screen width, screen sharing or mirroring, camera or microphone in use, VPN, sound output, Low Power Mode and heat) need no permission, and neither does the one about which desktop (Space) a display shows. Rebrab reads that in the app, through macOS calls that need no permission, and tells the module. The camera and microphone ones read only that a device is running, so macOS shows no prompt and no indicator for them.

Focus status may also read as off on some Macs even while a Focus is on. Apple's developer forums tie the reading to the Communication Notifications capability, which is a restricted entitlement: a Developer ID build that carries it without a provisioning profile is killed at launch (checked on this Mac), so the Triggers module does not claim it. Whether macOS withholds the reading without it on macOS 27 has not been verified here, because reading it needs the permission this project doesn't grant during testing. A Focus trigger that never fires is the sign.

## Notch suite

The release build offers no notch modules. The following details describe **Debug builds**.
Now Playing, Audio Output, HUDs and AirPods, Weather, Calendar and Shelf are implemented.
Clipboard History and Agents are placeholders. Media controls, widgets, scripts and triggers
outside the notch suite can still request the permissions listed for those features.

The notch suite's modules ask for these. Nothing is asked for while the suite or a module is off: each permission is asked for only when you switch on a module that needs it, at the first moment the module uses it. **Settings → Privacy → Notch suite** shows where each one stands and which modules ask for it. Reading that status never asks.

HUDs and AirPods asks for nothing on its own. It reads Accessibility and Input Monitoring without asking, and takes the volume and brightness keys only while both are allowed; otherwise the keys go to macOS. It asks for Bluetooth only when you switch on **AirPods and Beats** or **Other Bluetooth devices** in its settings, or press the **Allow…** button that shows beside "Waiting for Bluetooth access." while macOS hasn't been asked yet, and touches no Bluetooth device before then. The two switches and the button share one request: while it waits for macOS the button hides, and it asks only with Rebrab in front and macOS still not asked. If the request ends without a decision, the button comes back. Asking for Bluetooth is all the module may ever ask for: Input Monitoring is only read. The Mac's battery banners need no permission.

| Permission | What asks for it | When it is asked | How to revoke it |
|---|---|---|---|
| Automation | Now Playing, and also, with the suite on or off, the media controls under a Music or Spotify menu bar item and your own scripts and triggers | The first time one of them sends a command to that app. macOS asks once for each app. | **System Settings → Privacy & Security → Automation**, then turn off the app under Rebrab |
| Input Monitoring | HUDs and AirPods, to see the volume and brightness keys | Never by HUDs and AirPods itself: it reads the status, and without it the keys go to macOS. Whether macOS asks for it when the key tap is first made, on a Mac that hasn't decided, is still to be checked. | **System Settings → Privacy & Security → Input Monitoring** |
| Bluetooth | HUDs and AirPods, to see when AirPods, Beats or another Bluetooth device connects or disconnects | Only when you switch on **AirPods and Beats** or **Other Bluetooth devices** in its settings, or press **Allow…** under them while macOS hasn't been asked | **System Settings → Privacy & Security → Bluetooth** |
| Location | Weather | Only when you choose **Use my location** in Weather's settings. Switching Weather on, and searching for a city, ask for nothing. | **System Settings → Privacy & Security → Location Services** |
| Calendars | Calendar, to show your next events and their Join links | When you switch on Calendar. It asks for full access, because write-only access returns no events. | **System Settings → Privacy & Security → Calendars** |
| Screen Recording | The menu bar under the notch | Never. The notch page never asks; it shows pictures only if Screen Recording was already granted. It is the same permission as in [Screen Recording](#screen-recording). | **System Settings → Privacy & Security → Screen Recording** |

Weather needs no permission for a searched city, which is the default. Only if you choose **Use my location** does it ask macOS for Location (When In Use), once, and it reads one position, rounds it to 2 decimal places and stores nothing finer. It uses no other location service and no reverse geocoding: the place is called "My location" and carries the date it was read, since it is a snapshot that isn't followed. If you turn Rebrab off in Location Services afterwards, Weather stops fetching for that place at once (it reads the permission without asking), says so on its page at the next read and offers to allow it again or to search for a city.

Rebrab's main app bundle carries its own Location entitlement and Weather-specific usage text. The Triggers module bundle has a separate Location entitlement and its own usage text. See [NETWORK.md](NETWORK.md#weather) for Weather's network calls.

Calendar asks for full access by itself only the first time you switch it on, and reads events only after you grant it. Rebrab then keeps a note that the module was switched on, so a later start (at launch, say) that finds the answer still undecided asks nothing: the tray and Settings show a waiting state with an **Ask for access** button. After a decline or write-only access its page says so and offers **Open System Settings**, and on a Mac where a profile prevents access it says that instead, since System Settings can't change it. Rebrab re-reads the access (which never prompts) at each boundary, when the Mac wakes, when its clock or time zone changes, when it comes to the front and when its pages show, so a change in System Settings is followed: a revocation clears what is shown as soon as Rebrab next reads the access (at one of those moments), not the instant it is made. Rebrab only reads events: it never creates, changes or deletes one. It reads each event's notes and location only to find a Join link, and your own reply to an invitation only to leave out an event you declined; it keeps none of the text. A Join link is opened only if it is an https link, with no credentials and on the default https port (443), to a Zoom, Google Meet, Microsoft Teams, Webex, GoTo, Whereby, Jitsi, Discord (an event or channel link on discord.com, or a discord.gg invite) or FaceTime address, and nothing else Calendar shows is ever opened. It follows macOS's change notifications, reads again six hours after the last read, and sets one timer, for the next meeting start or end or warning, so it doesn't poll.

Now Playing reads what is playing through a helper, the MediaRemote adapter, which Rebrab starts in `/usr/bin/perl` while the module is on. macOS treats Rebrab as the adapter's responsible process, so the adapter runs under Rebrab's privacy permissions and asks for nothing of its own; it doesn't appear as a separate app in System Settings. Before each start Rebrab checks that the adapter is signed by Rebrab's own team and that `/usr/bin/perl` is Apple's, and it runs the adapter so that perl loads its own modules only from the system's protected `/System/Library/Perl/5.34`: never from `/Library/Perl`, `/Network/Library/Perl`, the `PrependToPath` and `AppendToPath` files there, `PERL5LIB` or `PERL5OPT`, or a path that climbs out of `/System` through `..`. It starts perl with a fixed, minimal environment and refuses to start it with any other.

A widget's **Now playing** step shows the title, the artist or whether it is playing. It needs no permission of its own. Rebrab Widgets asks Rebrab for it, and only Rebrab Widgets (checked by its bundle ID and Rebrab's team, with no dialog) can ask. While a widget uses the step, Rebrab writes only the fields that widgets use to `~/Library/Caches/com.amanthanvi.rebrab/nowPlaying.plist` (see [FILE_LOCATIONS.md](FILE_LOCATIONS.md)), a file only you can read and write in a folder only you can open, and deletes it when no widget uses the step and when Rebrab quits. Any other process of yours can read that file, and can read what is playing itself, since the adapter above asks for nothing of its own and any process of yours can run the same adapter. A title can come from a web page, a private window included, so a widget shows it as plain text and never acts on it.

To reset a grant for Rebrab Dev, quit the app and run the matching line in Terminal. Reopen it to review access.

```sh
tccutil reset AppleEvents com.amanthanvi.rebrab.dev
tccutil reset ListenEvent com.amanthanvi.rebrab.dev
tccutil reset BluetoothAlways com.amanthanvi.rebrab.dev
tccutil reset Calendar com.amanthanvi.rebrab.dev
tccutil reset ScreenCapture com.amanthanvi.rebrab.dev
```

For a different build, use its [bundle identifier](FILE_LOCATIONS.md#files-and-folders). Location has no `tccutil` service: turn Rebrab off and on in Location Services instead.

## Widgets

Rebrab Widgets is its own app. Whether macOS keeps its permissions apart from Rebrab's is **not verified**: the Triggers module was seen attributed to Rebrab on macOS 27.2 (see Bluetooth above), so a prompt or a switch for a widget action may read **Rebrab** instead, in System Settings and in the prompt. Rebrab's own Info.plist carries the matching Apple events text for that reason. It asks for nothing when it starts. A widget's actions ask only when you choose them:

| Permission | What asks for it | When it is asked | How to revoke it |
|---|---|---|---|
| Automation (Finder) | The **Empty the Trash** action, after it has asked you to confirm | The first time you choose it. If you say no, nothing is sent and the action says so. | **System Settings → Privacy & Security → Automation** |
| Automation (System Events) | The **Switch Light or Dark** action | The first time you choose it. If System Events isn't running, Rebrab Widgets starts it hidden first, so the question isn't inside the request's five seconds. | **System Settings → Privacy & Security → Automation** |
| Accessibility | The **Perform a keyboard shortcut** action, which posts keyboard events to whatever app is in front | Never as a prompt: the action checks, sends nothing without it and says to turn it on | **System Settings → Privacy & Security → Accessibility** |

The other actions need no permission: open a URL, a file or app, the Trash, the screen saver (the **Lock the screen** action starts it, and it locks the Mac if your lock settings ask for a password at once), mute, the system beep, and a program you chose. **Hide or show desktop icons** changes a Finder setting and restarts Finder; it keeps the value the setting had (its type too) and puts it back when you show the icons, or when you delete the last widget that can show them again. It waits for the old Finder to quit, forces it after about two seconds, and says so if it can't restart Finder. **A program you choose runs with the permissions Rebrab Widgets holds**, because it is started by the module: its Automation and Accessibility grants apply to it, so it can do what the actions above are guarded against, such as emptying the Trash, without the confirmation. Choose only programs you trust. A **Run a script** action runs with no arguments for up to 10 seconds and is stopped when that time is up or when the module quits; deleting or hiding the widget doesn't stop it. A program a **Script output** step runs, with no arguments and at most once every interval, together with everything it started, is stopped when the widget is deleted or hidden, when it passes its time limit and when the module quits. If the module crashes, a program still running keeps running until it ends by itself. A program is run only if it is owned by you or root, only its owner can change it, and its folder is owned by you or root and can't be changed by others (a sticky folder such as `/tmp` is accepted, since others can't replace what isn't theirs there).

The **Perform a keyboard shortcut** action also needs Accessibility to be granted, and posts nothing while Rebrab Widgets is the front app. It finds each letter or number on the keyboard layout in use, read the way the layout types it with ⌘ held (so ⌘O on Dvorak – QWERTY ⌘ is the key that types O in its QWERTY ⌘ layer), looking at the plain layer first and then the ⇧ layer, and posts nothing if the layout has no such key. On AZERTY, whose ⌘ layer types symbols on the digit row, ⌘1 is the key that types 1 with ⇧ and is posted without ⇧. A ⌃ shortcut on a layout with no Latin letters (Russian, Greek, Hebrew) uses the key whose ⌃ layer types that letter. Return, Tab and Space are never taken for a letter. On Dvorak – QWERTY ⌘, whose ⌃ layer is QWERTY, ⌃O is posted on the key that types O on the plain Dvorak layer (the one a QWERTY keyboard calls S): a menu or app that matches the plain character sees ⌃O, but a terminal reads the key through the ⌃ layer and gets ⌃S (XOFF). Tifinagh – AZERTY (⌘ is AZERTY, ⌃ is QWERTY) and Hebrew – PC (⌃ swaps A and S) disagree the same way, and so do several layouts whose ⌃ layer doesn't follow their plain layer: the QWERTZ layouts of Polish, Croatian, Slovenian and Albanian, Czech and Slovak – QWERTY and Italian swap Y and Z (or W and Z) under ⌃; Finnish and Estonian ⌃J types Return; Igbo and Yoruba ⌃6 types Tab. In every such case Rebrab posts the key a person would press for that character on the plain layer, so the app gets exactly what that press would give it. The plain layer is kept because menus are the common target. Without ⌘, a shortcut's key is the one that types the character plainly, else the one that types it with ⌘ (so ⌃1 on 390 Hangul and ⌃0 on Arabic are the digit keys), else a ⇧ or ⌃ key whose ⌘ layer doesn't type another letter or digit. A ⌃ or ⌥ shortcut without ⌘ or ⇧ whose key types the character only with ⇧ isn't posted: on AZERTY and other layouts whose digit row types symbols, the key for 9 types ç without ⇧, so ⌃9 posted as written would be ⌃ç (a terminal reads that as ^\\, SIGQUIT, just as a physical ⌃ press on that key does). The action refuses it, posts nothing and says to write ⌃⇧9 (`ctrl+shift+9`), which finds the same key and posts it with ⇧. ⌘ shortcuts are left as before, and a key that types the character in the plain layer, in the ⌘ layer or (for ⌃) in the ⌃ layer needs no ⇧. Of the 264 keyboard layouts installed on macOS 27.2.1 this affects ⌃ digits on four (French and ABC – AZERTY: 0, 6 and 9; French – PC: 0; Lithuanian: every digit) and ⌥ digits on twelve (those four and Belgian, Czech, Czech – QWERTY, French – Numerical, Italian, Kabyle – AZERTY, Slovak and Slovak – QWERTY).

**Web requests.** A Web page step reaches an address you typed, and only after you turn on **Let widgets make web requests**. An address on your own network or a `.local` name is allowed, because you typed it, so macOS may ask whether Rebrab Widgets can find devices on your local network (or, if macOS attributes the module to Rebrab as it did Triggers, Rebrab; Rebrab's own Info.plist carries the matching text, `NSLocalNetworkUsageDescription`, for that reason); it asks the first time and you can change it in **System Settings → Privacy & Security → Local Network**. This Mac itself (`localhost`, `127.0.0.1`, `::1`) and link-local addresses are refused.

## Optional modules

### Automatic scripts

Programs you choose can use the module’s permissions. Choose only files you trust.
After Scripts, Triggers or Widgets restarts, or if the file changes, choose the file again
before it can run automatically. Saving a path or importing a profile doesn’t grant permission.

- In **Scripts**, click **Change…**. An imported or disabled script stays off when
  reselected. To enable it, choose **Run this script** from its **…** menu.
- In **Triggers**, click **Choose Script** and save the trigger. Scripts and Triggers
  accept executable files and `.scpt` or `.applescript` files. A `.scptd` bundle is a
  directory and won’t work.
- For a widget’s **Script output** step, use **Choose Program** and save the widget.
  This approval applies to automatic runs. A menu action you click remains a separate choice.

Automatic runs require a regular file no larger than 32 MiB.

Zen Mode pauses trigger conditions, including scripts used to check them. It also asks
Scripts to cancel work started by triggers. A program may already have made changes.
Other scripts can still run. See [Zen Mode and screen sharing](../FREQUENT_ISSUES.md#zen-mode-and-screen-sharing).

### Module launch and communication

Rebrab launches optional modules (`Scripts`, `Triggers`, and `Widgets`) only from inside its own app bundle (`Contents/Library/Modules/`), rejecting symlinks or bundles outside that folder. Before launching a module, Rebrab re-reads its manifest from disk and strictly validates its anchored signing team against Rebrab's own team; after LaunchServices returns a process, Rebrab validates the running process's live signature, kernel executable path, bundle identifier, and team before tracking it. Because LaunchServices opens a bundle by path after the last disk check, an installation whose bundle path is writable by the same user retains a narrow execution window before post-launch refusal and cleanup.

**Known launch and reopen limits.**
- **Pending LaunchServices launch:** While a module's LaunchServices launch request has not yet called back, Rebrab keeps that module's slot reserved so two copies can never be started at once. Callers stop waiting after 15 seconds and Settings shows **Still starting…**. If macOS LaunchServices never completes that request, that module stays blocked until Rebrab relaunches.
- **Reopening a running module's window:** Rebrab reopens a running module's window with a bounded, non-interactive `kAEReopenApplication` (`'rapp'`) Apple Event addressed by PID rather than spawning a second copy, and checks that the kernel `(pid, startTime)` matches the tracked instance both immediately before and immediately after sending. Because macOS's public Apple Event target API (`typeKernelProcessID`) addresses a live PID rather than an audit token or start time, delivery cannot prove incarnation identity inside the narrow window between those two kernel checks; if the post-send check fails, Rebrab logs the mismatch, refreshes the row, and does not activate or spawn a replacement.

Rebrab sends profile changes, the current selection and quit notices to enabled modules
over a local Unix socket (`~/Library/Application Support/<bundle identifier>/Run/e-<pid>.sock`,
mode `0600` in a verified `0700` folder). Both sides check the kernel audit token
(`LOCAL_PEERTOKEN`) and signing team without asking for a new privacy grant. If Rebrab
cannot verify the folder or bind the socket, it sends no events. macOS attributes each
module’s own privacy prompts separately from this check. See [Bluetooth](#bluetooth).

Triggers also uses this connection to follow Zen Mode and confirm which items it can
keep visible. It stops checking conditions when the connection closes. When it reconnects,
it waits for Rebrab and takes fresh readings. A new connection cannot restore a profile
on behalf of an earlier one. See [how Zen Mode pauses Triggers](URI_SCHEMES.md#how-zen-mode-pauses-triggers).

## Apps that control Rebrab

An app that changes Rebrab's settings through `rebrab://` links has to be authorized first, and only while **Settings → Privacy → Apps that change settings → Let apps change settings** is on. The first time, Rebrab shows a dialog with the app's name and what it wants. See [URL schemes](URI_SCHEMES.md).

If items still do not move after Accessibility is granted, see [Frequent issues](../FREQUENT_ISSUES.md).

## Who may change settings through a link

Settings and menu bar changes through `rebrab://` links, or `rebrabctl`, need the switch in Settings › Privacy › "Let apps change settings", and an app you approved. The first time an app asks, a dialog asks you, with Deny as its default. How it is limited, and what its text may contain, is in [URI Schemes](URI_SCHEMES.md#authorizing-an-app).

The dialog protects against a program that only sends a `rebrab://` link. A program running as you can add itself to the list of approved apps by writing Rebrab's preferences, with no dialog. That gives it the settings, reveal, layout and profile routes, and it can turn the reveal lock off, since the lock is a preference too. Pressing other apps' menu bar items (which opens a menu, or does what a click on the item does, such as turning something on or off) and reading their names and text need your approval in a separate dialog that says which it is: once per Rebrab launch for `activate-item` and `list-items` (the approval ends when Rebrab quits, when your Mac locks, sleeps or switches to another user, or when you turn off "Let apps change settings", choose End Menu Bar Access Now, add or remove an approved app in Privacy, or reset all settings), and every time for `proxy-press` and `dump-items`. Rebrab's own modules, signed by its team, aren't asked. While Zen Mode is on, this dialog never comes up: a request that would raise it is turned away, and pressing opens only an item already on show. No route chooses a command in a menu or types. A dump is saved in `~/Library/Logs/Rebrab`, where every program you run can read it. Settings › Privacy shows how each approved app is identified (its signing team, or that exact build) and marks a row that doesn't match the app installed under its identifier: remove any you didn't approve, and leave the switch off unless you use it. [ADR 0017](adr/0017-accept-a-same-user-writable-approval-list-gate-the-menu-bar-deputy-in-memory.md) records this decision.

Only the running app changes the switch and the list. Privacy asks it to, and shows the switch only as the app reports it: before that it shows no value. Turning **Let apps change settings** off ends the grants you gave through Menu Bar Access, and so does **End Menu Bar Access Now**, which leaves the switch and the list as they are. Adding or removing an approved app ends them too, and Reset All Settings ends them before it resets anything. Each ends Menu Bar Access before it writes anything, and Settings confirms it only after reading back what the app now admits by.

An approval dialog that is up when one of these happens is withdrawn, and its answer, Allow or Deny, counts for nothing; this includes List Menu Bar Items' question for Shortcuts. Turning the switch off and Reset withdraw every app's settings dialog; End leaves those alone; removing an app withdraws only a dialog that would approve that app again. An Allow that was saved still runs its request only if the switch is on and, for a reveal hold, a section hold or a Spaces watch, if the saved approval admits the app. Adding an app needs the switch on in the app.

Removing an app, turning the switch off and Reset also end what approved apps keep going through `rebrab://` links: item and hidden-section reveal holds and Spaces watches. Remove ends those of every app whose identifier Rebrab treats as the removed row's, the way approvals are matched; turning the switch off and Reset end every approved app's. Rebrab's own modules keep theirs, and End leaves them all alone. They end before anything is written, and Settings confirms the change only after reading back that none is left. A hold's reveal is put away only where the hold made it: a section you opened yourself, Always Hidden, the Rebrab Bar, any unlock and items another app or a click still shows stay as they are. If a removal couldn't be confirmed and the row has gone from the list since, **Remove again** goes through only while something registered under that identifier is still active. A row Rebrab can't send back, a malformed or very long identifier, has no retry: turning off "Let apps change settings", or quitting the app, releases what it holds.

If Settings can’t confirm a change, it says which one and offers to try it again: refresh to see where it stands, which never repeats the change. When Troubleshooting can't confirm a reset, it says so instead of saying the settings were reset. Ordinary requests already admitted, reveal holds, watches and actions already handed to macOS follow their existing lifetimes.
