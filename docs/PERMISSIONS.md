# Permissions

## What Rebrab asks for

**Accessibility is the only required grant during setup.** You can skip file access
and add it later. Rebrab doesn’t ask for Screen Recording during setup.

| Permission | Used for |
|---|---|
| [Accessibility](#accessibility) | Reading and controlling menu bar items. Also used for pasting a saved copy and handling some keys. |
| [Menu Bar Layout Access](#menu-bar-layout-access) | Reading and updating the macOS order file. Hiding and showing items work without it. |
| [Control Center App List](#menu-bar-layout-access) | Per-app hiding or explicitly chosen Apple switches in Standard. Each method has its own control in Layout. |
| [Screen Recording](#screen-recording) | Item pictures, tooltips, color sampling and icon-change triggers. |
| Notifications | Optional shortcut feedback and weather forecasts you choose to send to Notification Center. |
| [Location](#location-focus-status-and-bluetooth) | Location and Wi-Fi name triggers, plus **Use my location** in notch Weather. |
| [Focus status](#location-focus-status-and-bluetooth) | Whether a Focus is active, for Triggers. |
| [Bluetooth](#bluetooth) | Paired-device triggers and optional device banners in HUDs and AirPods. |
| [Input Monitoring](#notch-suite) | Volume and brightness keys in HUDs and AirPods. |
| [Calendars](#notch-suite) | Upcoming events and Join links. |
| [Paste from Other Apps](#clipboard-history) | Reading new copies for Clipboard History. |
| [Automation](#apps-that-control-rebrab) | Sending commands between apps, including player controls, widget actions and AppleScript. |
| [Local Network](#widgets) | Widget requests to local addresses. |

## Grant or check a permission

Right-click Rebrab’s icon, choose **Settings…** and click **All Settings** if needed.
Open **Privacy** to review access. To revoke a macOS grant, look under **System Settings
→ Privacy & Security** for Rebrab and any separate module entries. For notifications,
use **System Settings → Notifications → Rebrab**. You can mute feedback in **Settings
→ General → Show notifications**. With feedback enabled, a shortcut may prompt for
permission the first time it needs to post a notification.

[Network switches](NETWORK.md), [automatic scripts](#automatic-scripts),
[agent hooks](#agents) and [apps that change settings](#who-may-change-settings-through-a-link)
have separate controls. **Reset Permissions…** covers only the grants listed
[below](#menu-bar-layout-access).

## Accessibility

Rebrab needs it to move items between sections. Hiding, revealing and rearranging all depend on it.

**Reveal the menu bar** moves the pointer to the top edge if macOS has hidden the
bar on that display. Hovering over a Layout tile or Search result can outline the item
on the bar. The outline needs both Accessibility and Menu Bar Layout Access to confirm
where macOS drew the item.

**Settings → Displays → Spaces → Hide the menu bar** changes macOS’s automatic hiding
preference. It needs no grant and stays as set after a reset, restore or uninstall.

### If Accessibility is turned off while Rebrab runs

Rebrab uses event taps to handle Clock clicks while items are hidden, the Notification
Center shortcut and the second click of a show-on-click double-click. It removes those
filters when it detects the loss of access or macOS disables a tap. A Clock click in
progress can keep its filter for up to two seconds. HUD volume and brightness key handling
also stops. Mouse-only listening for hover and tooltips can continue.

Rebrab checks every ten seconds while the displays are awake, when macOS announces
a change and when Rebrab or Settings comes to the front. While access is off, Layout
and the menu offer **Open Privacy Settings…**. Item actions in Shortcuts and the
`list-items`, `move-item` and `activate-item` links report missing access.

Rebrab cannot save a profile, layout backup or swap from the bar while it cannot
read it. Automatic profile saves wait for a fresh read. Rebrab reads the bar again
on regaining access. If some items remain unreadable after about 20 seconds, Layout
offers **Relaunch Rebrab**.

### Menu Bar Access for Shortcuts

Rebrab’s interactive Shortcuts actions require an unlocked Mac. This also applies
to buttons in a Shortcuts result. The [Focus filter](SHORTCUTS.md#focus) runs
separately when macOS changes Focus.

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

If Rebrab still asks after you allow it, remove the old entry with −, add the current
copy with + and switch it on. To reset the release app’s grant in Terminal, quit Rebrab
and run this command.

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

Before changing Control Center’s app list, Rebrab tries to save a copy. If it cannot
save one, it can still switch apps back on and refuses to switch more off. It keeps up to
ten [safety copies](FILE_LOCATIONS.md#recovery-state-file-grants-and-backups).

**Layout → Apple’s Items → Manage Apple items in Standard** is off by default.
This lets Rebrab change the switches for identified Time Machine, Siri and Weather
items you place in Hidden or Always Hidden. It needs Accessibility and Control
Center access. A temporary reveal restores the original switch while you use the item.
Returning the item to Visible or quitting normally asks Rebrab to restore the original.
A locked section can delay restoration after opt-out. Unlock it and move the item to
Visible. If macOS supplies an ambiguous name, use **Open Menu Bar Settings**.

**Layout → Apple’s Items → Manage Apple items in Per-app** is off by default. With
Per-app selected, Control Center access and Accessibility, you can let Rebrab change
the switches for Siri, Spotlight, Time Machine, Weather, VPN and the Input menu. The
Input menu uses its own macOS preference. Rebrab records originals in its shared journal.
Turning off this option or leaving Per-app asks Rebrab to restore those switches.
Quitting alone can leave changes in place. [Restore before uninstalling](RESET_AND_UNINSTALL.md#uninstall)
or returning to an older release that cannot read pending Apple item records.

**Settings → Troubleshooting → Repair → Reset Permissions…** stops menu bar control,
waits for in-flight moves and tries to undo Per-app changes, including Apple items.
It disconnects folder sync, clears this build’s two file picks and resets Accessibility
and Screen Recording. Saved layouts, profiles, other builds’ grants and unrelated
bookmarks remain. If Control Center access was already missing, the reset can leave
switches to restore. Keep the journal and follow the notice at the next launch. To
revoke Full Disk Access, turn it off in **System Settings → Privacy & Security → Full
Disk Access**.

## Screen Recording

Hiding, revealing and moving items work without this grant. Search, Layout and the
Rebrab Bar fall back to app icons. Tooltips and sampled tint are off. Opening these
views checks permission without prompting.

With permission, Rebrab can capture current items and refresh an item after its menu
closes. **Capture Hidden Items** in Layout temporarily reveals items to photograph
them. Turning off periodic refresh leaves explicit captures available. macOS may
show its recording indicator.

An enabled icon trigger or **Preview Icon Changes** can take a fresh crop of a visible
item about every five seconds even with Layout closed. This requires Accessibility,
Screen Recording and an awake, unlocked display. Sampling skips concealed and locked
items, opens no section and pauses in Zen Mode. The Triggers module receives a SHA-256
fingerprint of the normalized image. **Save Current Icon** stores that fingerprint in
the rule. End the preview and disable the rules or turn off Triggers to stop these reads.

A widget’s **Another item’s image** step reads Layout’s cached images. It makes no
capture itself and can show an old image. Rebrab invalidates the pictures for widgets
when app icons are selected. A missing grant also causes Rebrab to delete its image
cache, including at startup. An unavailable or incompatible picture shows a placeholder.

### If Screen Recording is turned off while Rebrab runs

Rebrab checks Screen Recording every 10 seconds while it's on, and whenever Rebrab or its Settings window comes to the
front. It takes the permission as gone only when two checks a second apart agree, or when macOS refuses a capture
because the permission was turned off. Then Rebrab stops every capture at once, deletes its image cache file as above,
and draws app icons. Layout’s notice then opens System Settings to restore access.
When the permission is back, Layout offers **Relaunch Rebrab** in case captures still fail until then.

### macOS keeps asking after you said yes

1. Open **System Settings → Privacy & Security → Screen Recording**.
2. Remove Rebrab from the list.
3. Add it again.

## Location, Focus status and Bluetooth

Triggers asks when you save or enable a rule that needs access. Without it, the rule
waits. The Bluetooth editor can also ask while you select a device. Weather and HUDs
have [their own controls](#notch-suite) for the same macOS permissions.

macOS treats the Wi-Fi network’s name as location data. Testing whether Wi-Fi is
disconnected needs no Location grant. Focus status tells Triggers only whether a Focus
is on. On some Macs, the reading may stay off even with a Focus active. The module
lacks Apple’s restricted Communication Notifications entitlement. The effect on this
reading on macOS 27 remains unverified.

### Bluetooth

A Bluetooth trigger watches a paired device. **Allow Bluetooth Access** in the editor
or enabling a rule that needs it can prompt. **Right now** and **Test Run** don’t ask.
The module checks paired connections and listens for changes. It rechecks after wake
because some Low Energy connections may give no notice. It never initiates a connection
or scans for new devices.

Triggers saves the selected name, a keyed hash (HMAC-SHA256) of the address and a
key identifier. A random 32-byte key stays in the [login keychain](FILE_LOCATIONS.md#settings-and-profiles).
The module requests it without a dialog only after Bluetooth access. If the key is
unavailable, the reading stays unknown. Unlock the keychain and choose **Refresh
Devices**. **Reset Bluetooth Key** replaces the key. After replacement or loss, select
each device again.

On macOS 27.2 the Triggers request was attributed to **Rebrab**. To revoke access,
turn off Rebrab under **System Settings → Privacy & Security → Bluetooth**. This can
also affect device banners. A program run by the module may share its grants.

Camera and microphone triggers read whether a device is in use. They capture no audio
or video. Space and display-width conditions use information the app provides locally.
[Icon triggers](#screen-recording) have separate requirements.

## Notch suite

**Settings → Notch → Use the notch** and its individual modules start off. Turn on
only the modules you want. **Settings → Privacy → Notch suite** shows permission
status and opens the relevant System Settings pages. Turning a module off stops it.
Its saved data, macOS grants and any installed hooks can remain. Profiles may
include a notch arrangement. Applying one cannot grant permissions or network access,
turn on **Use the notch**, or enable Clipboard History or Agents.

| Module | What it can access |
|---|---|
| Now Playing | Track information and playback controls. A playback command can ask for Automation once per player. [Missing cover lookup](NETWORK.md#missing-album-covers) needs separate network and player choices. |
| Audio Output | Audio devices, output selection and volume. No Microphone grant is needed. |
| HUDs and AirPods | Optional hardware key handling and Bluetooth device information. See [hardware controls](#hardware-controls). |
| Weather | City search and forecasts need [network access](NETWORK.md#weather). Only **Use my location** requests Location. |
| Calendar | Full calendar access to read upcoming events and find Join links. Write-only access returns no events. |
| [Clipboard History](#clipboard-history) | Recorded copies with separate consent and Paste from Other Apps. Pasting into another app also requires Accessibility. |
| Shelf | Bookmarks for files you drop. Files supplied by an app as a promise are copied into the [Shelf folder](FILE_LOCATIONS.md#files-that-are-yours). Share and AirDrop use macOS services. |
| [Agents](#agents) | Optional Codex and Claude Code hooks for local session status. |

The menu bar under the notch uses item pictures only with an existing Screen
Recording grant. It never requests that grant itself.

### Hardware controls

**HUDs and AirPods → Show hardware levels** uses existing Accessibility and Input
Monitoring access. Initially it listens for volume, mute and brightness keys while
macOS handles them. **Replace the macOS indicator** requires separate calibration
and approval for volume or built-in display brightness. Rebrab can then intercept
supported presses and change the level. Volume replacement requires sound feedback
to be off. The first brightness press after approval lets macOS handle the key
while Rebrab tests writing the current level. Approval lasts only for that module session
and ends if access is lost. **Keyboard backlight HUD** is read-only. Readings and
replacement depend on hardware and private macOS interfaces.

**AirPods and Beats** and **Other Bluetooth devices** can ask for Bluetooth when
enabled or when you press **Allow…**. Banners use connection changes and available
battery readings for matching devices. Mac power and battery banners need no Bluetooth
grant. Turn off the device switches or revoke Bluetooth under **Privacy & Security**.

### Weather and Calendar

Weather shows forecast alerts in the tray. To keep a copy in Notification Center,
allow **Notifications** in Rebrab’s **Privacy** pane, enable **Show notifications**
in **General** and turn on **Send forecast alerts to Notification Center** in Weather.
This last switch stays on this Mac and starts off. Weather never asks for permission
during a refresh. A notification combines the conditions and approximate times
for the selected place, in your Mac’s time zone. It omits city names and coordinates.
macOS can show these forecasts on the lock screen under your notification settings.
These forecasts cannot replace official warnings.

**Use my location** takes one reading and rounds it to two decimal places before
saving or sending it. Revoking Location Services stops forecasts for that reading
when Rebrab detects the change. You can choose a city instead. [Widget Weather](NETWORK.md#widgets)
uses coordinates you enter independently.

Calendar requests full access when you first enable it. If still undecided later,
use **Ask for access**. Rebrab reads events, skips declined invitations and checks
notes and locations for meeting links. It makes no calendar edits. **Join** opens
recognized meeting providers’ HTTPS links on the default port without embedded
credentials. The receiving app or website can see the meeting link. Turning off
Calendars in **Privacy & Security** clears the display on the next access check,
such as when you return to Rebrab, open the page or wake the Mac.

### Now Playing

The MediaRemote adapter runs under Rebrab’s privacy permissions. Before starting it,
Rebrab checks the adapter’s signing team and Apple’s signature on `/usr/bin/perl`.
It limits Perl’s module search to the protected system library and uses a fixed
environment. The adapter has no separate permission entry.

**Missing album covers** is optional. To search online you must enable network
access for Now Playing, enable lookup and choose each player. The artist and album
can identify private listening. Websites can set these fields. See
[what each service receives](NETWORK.md#missing-album-covers).

A widget’s **Now playing** step can request the title, artist or playback state.
Rebrab checks the Widgets module’s identity before sharing the requested fields via
a [temporary cache](FILE_LOCATIONS.md#files-rebrab-rebuilds-or-keeps-for-itself).
Other software running as you can read that file. A title can identify a private
browser tab. The widget treats it as plain text.

### Clipboard History

1. In **Settings → Notch**, turn on **Use the notch** and **Clipboard History**.
   Add apps to exclude before your first recording. Choose **Enable Recording…**,
   review the disclosure and choose **Allow and Record**. Importing a profile
   cannot provide this consent.
2. Under **System Settings → Privacy & Security → Paste from Other Apps**, allow
   Rebrab. **Request Access** can read and discard the current text once and open
   that settings page. Automatic reads require the always-allow setting.
3. Copy some non-sensitive text after granting access. The first check after startup,
   unlock or a new grant establishes a baseline. Rebrab checks for changes about
   every two seconds and when apps activate, only in an unlocked console session.
   Rapid copies may leave only the last one.

Plain text is the default. Rich formatting, images with on-device text recognition
and file links each have a separate switch. File links store bookmarks to the
originals. **Filters can miss passwords and tokens.** Exclusions use the app in
front or recently active as a clue to the writer. The actual writer can be different
or unknown. Excluding an app or disabling a format affects future copies.
A retained entry can include the app identifier, copy time, file names or text
recognized in an image. Dragging an entry can send a copy to another app. Deletion
after a successful drag is optional and starts off.

Choose **Show History** or **Open Clipboard History** to view copies. In Quick
Search, choose **Search Clipboard History**, enter a query and press Return.
You can find text, images and files, including recognized words in saved images.
Only one view shows results at a time. Closing the search discards the query.
[Clipboard shortcuts](SHORTCUTS.md#search-clipboard-history) let you copy,
paste, pin or delete an entry. Pressing Return again can paste the selection.

**Paste** temporarily changes the general clipboard and sends ⌘V to the
previous app after checking its identity, focus and Accessibility. Restoration is
best effort. A clipboard change, interrupted paste or delayed reader can leave the
item exposed or paste the wrong content. Use Copy and check the destination for
sensitive text.

By default, up to 100 unpinned copies stay for a day. Expiry runs when Rebrab next
processes history. Pins stay until removed, up to 50 pins and 128 MiB. The total
item budget is 256 MiB. [History and preferences](FILE_LOCATIONS.md#clipboard-and-agents)
are encrypted separately on this Mac.

| Control | Effect |
|---|---|
| Turn off Clipboard History or the notch | Suspends capture. Turning it back on can resume previously approved recording. |
| **Stop Recording** | Ends consent to record and keeps encrypted history. Recording needs a fresh confirmation. |
| **Clear History…** | Deletes saved items and pins, including while the module is off. The recording choice stays. |
| **Revoke Access…** | Stops recording and clears items and pins. To withdraw macOS access too, change Paste from Other Apps in System Settings. |

If the app reports an interruption, unlock the Mac and follow **Retry Loading Privacy
Settings**, **Retry Stop** or **Clear History…** as directed. Check exclusions before
enabling recording again. Removing saved history leaves the system clipboard
and copies already shared with other apps alone.

### Agents

**Settings → Notch → Agents** can install hooks separately for Codex and Claude Code.
Check the configuration path, use **Choose folder…** if needed and choose
**Review hooks…**. Read the proposed changes before choosing **Install hooks**. A private
[backup](FILE_LOCATIONS.md#clipboard-and-agents) can contain secrets from the original
configuration. Use a stable app location. The hook invokes a helper inside the app.

- Codex runs hooks through your login shell. Review them in `/hooks`. It can report
  permission requests and completed or interrupted turns. **Show when Codex is
  working** adds a shell invocation per model request. Rebrab leaves Codex’s TOML,
  trust settings and permission decisions alone. Existing trust records can stay.
  If the configuration disables hooks or defines handlers inline, Rebrab declines
  installation.
- Claude Code 2.1.139 or later can report starts, submissions, requests for input or
  permission, completion, failure and session end in trusted folders.

The helper can receive sensitive event data on standard input. It forwards only
status fields, counts and hashed session and turn identifiers over a local socket.
Session state stays in memory. Last-signal times, settings, installation state and
folder bookmarks can persist. Another process running as you can imitate a signal.
An alert can outlast the request. Check the agent itself before acting.

**Turning off Agents stops monitoring. Installed hooks can still run.**
[Remove the hooks](RESET_AND_UNINSTALL.md#remove-agent-hooks) before moving or deleting
Rebrab.

## Widgets

Rebrab Widgets runs as a separate app. macOS may attribute a request to Rebrab,
as observed with [Triggers](#bluetooth). Check both names under **System Settings
→ Privacy & Security**.

| Action | Permission or effect |
|---|---|
| **Empty the Trash** | Asks for confirmation, then uses Automation for Finder. Emptying the Trash permanently deletes its contents. |
| **Switch Light or Dark** | Uses Automation for System Events and can start it hidden. |
| **Perform a keyboard shortcut** | Checks Accessibility and sends keys to the front app. It refuses while Widgets is in front. |
| **Lock the screen now** | Asks for confirmation and requests an immediate lock. If unavailable, use **Apple menu → Lock Screen**. |
| **Start the screen saver** | Uses your existing password delay. The screen may remain unlocked. |
| **Hide or show desktop icons** | Changes a Finder preference and restarts Finder. Rebrab tries to restore the original value when showing icons again or deleting the last widget that can show them. |
| **Web page** and **Weather** | Both need **Let widgets make web requests**. Local addresses may prompt for Local Network. See [network access](NETWORK.md#widgets). |

Shortcuts follow the active keyboard layout. A key can have different characters on
its plain, Command and Control layers. A terminal can interpret the result differently
from a menu. For example, on Dvorak – QWERTY ⌘, ⌃O can send ⌃S in a terminal.
Rebrab refuses ambiguous Control or Option combinations that need Shift for the
requested character. On AZERTY try `ctrl+shift+9` for a digit that requires Shift.
Check the active app and layout before sending a shortcut.

**Run a script** launches your chosen program without arguments. It can inherit
Widgets’ grants and bypass safeguards such as the Trash confirmation. The action
can run for up to ten seconds, including after you hide or delete the widget.
**Script output** runs automatically and stops its program when the widget is
hidden or deleted. The module stops its programs on normal quit. A crash can leave
them running. Choose [trusted programs](#automatic-scripts) only.

## Optional modules

Turn off Scripts, Triggers or Widgets in **Settings → Modules**. These apps are
bundled with Rebrab. Their preferences stay on disk. Before turning off Profiles,
[disconnect folder sync](FILE_LOCATIONS.md#sync-between-macs) if you want to forget
the folder. Manage individual notch modules under **Settings → Notch**.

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

Scripts, Triggers and Widgets run as apps from `Contents/Library/Modules/` inside
Rebrab. Rebrab rejects links and bundles outside that folder. It checks the manifest
and signing team before launch, then checks the running signature, executable path,
bundle ID and team. If an app path is writable by the same user, a replacement could
run between those checks. A stalled launch shows **Still starting…** after 15 seconds.
The module stays reserved until macOS responds or you relaunch Rebrab.

To reopen a module’s window, Rebrab sends a non-interactive Apple event to its
process ID and checks the process start time immediately before and after. A process
ID could still be reused between those checks. A mismatch prevents activation.

The apps receive profile changes, current selection and quit notices over an
[authenticated local socket](FILE_LOCATIONS.md#files-rebrab-rebuilds-or-keeps-for-itself).
Both ends check the kernel audit token and signing team. Rebrab sends no events if
it cannot verify the directory or bind the socket. macOS decides whose name appears
on privacy prompts separately.

Triggers uses this connection for Zen Mode, visible items, display width,
[icon fingerprints](#screen-recording) and the list of automations available in
Search. **Run Now** in Triggers or **Run Automation** in Search starts the saved
actions even if the condition is false. Triggers stops checking conditions on
disconnect and takes fresh readings after reconnecting.
A new connection cannot restore a profile for an earlier one. See [how Zen Mode
pauses Triggers](URI_SCHEMES.md#how-zen-mode-pauses-triggers).

## Apps that control Rebrab

macOS can ask whether a script host such as Script Editor may control Rebrab. Review
the caller under **System Settings → Privacy & Security → Automation**. Rebrab has
additional approvals for [AppleScript](APPLESCRIPT.md), [Shortcuts](#menu-bar-access-for-shortcuts)
and [URL schemes](URI_SCHEMES.md).

**Settings → Privacy → Apps that change settings → Let apps change settings** allows
AppleScript to request a prefilled Search, item reads, reveals or presses and profile
operations. **Every such command asks for one-time approval** at the unlocked Mac.
A saved link approval cannot authorize it. Section commands, opening Settings and an
empty Search work with this switch off. Reveal locks and Zen Mode still apply.

## Who may change settings through a link

External apps using settings routes through `rebrab://` or `rebrabctl` need **Let
apps change settings** and [caller approval](URI_SCHEMES.md#authorizing-an-app).
**Deny** is the default. Review the listed signing team or exact build in Privacy,
including any mismatch with the installed app. Approving a launcher can let other
programs invoke its approved actions.

A program running as you could edit the preferences to approve itself or disable
reveal lock. Ordinary approval covers settings, reveal, layout and profile routes.
[ADR 0017](adr/0017-accept-a-same-user-writable-approval-list-gate-the-menu-bar-deputy-in-memory.md)
explains the separate in-memory protection for item data and clicks.

| Request | Additional approval |
|---|---|
| `list-items` or `activate-item` | Menu Bar Access for the requesting app and operation, at most for this Rebrab session |
| `proxy-press` or `dump-items` | A separate prompt every time. A [dump](FILE_LOCATIONS.md#logs-and-diagnostics) may expose item text to other programs running as you. |

Rebrab’s own recognized modules are exempt from these prompts. Pressing an item
can change state in another app. No route chooses a menu command or types. Zen Mode
refuses requests needing a new Menu Bar Access prompt and limits presses to items
already visible.

**End Menu Bar Access Now** clears temporary grants and withdraws pending Menu Bar
Access prompts, including Shortcuts and AppleScript requests. The settings switch,
approved apps, pending settings approvals, reveal holds and Spaces watches stay.
Quitting, locking or sleeping the Mac, switching users, enabling a reveal lock,
editing approved apps, turning off the switch or resetting also end temporary access.

- Removing an app cancels its pending settings approval and ends item and section
  holds and Spaces watches for matching identifiers.
- Turning off the switch or resetting cancels all external settings approvals in
  progress and releases those holds and watches for all approved apps. Bundled
  modules keep their own. Reset also forgets the list.
- Releasing a hold hides only what that hold revealed. Manual reveals, other holds,
  Always Hidden, the Rebrab Bar and unlocks have their own lifetimes. An action
  already sent to macOS can finish.

Privacy waits for confirmation from the running app. Refresh to check an uncertain
result without repeating the change. **Remove again** can release an active
registration after its row has disappeared. If an identifier cannot be retried,
turn off **Let apps change settings** or quit Rebrab.
