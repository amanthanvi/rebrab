# Switching from Bartender

You can try Rebrab without uninstalling Bartender. Quit Bartender first and
keep its settings until you’ve checked the new layout. Run one menu bar manager
at a time, including at login.

## Bring over a layout

1. [Install Rebrab](GETTING_STARTED.md#1-install) in Applications. Choose
   **Import…** during setup, or **Settings → Profiles → Import from Another App…**
   later. Select the Bartender 6 or 7 settings you want to review.
2. Check the preview. Look for missing apps, several icons with the same owner,
   unfamiliar shortcuts and presets that would claim a display assignment.
   Rebrab can read supported placements, groups, spacers, shortcuts and timing
   settings. The preview lists settings it cannot use.
3. Choose **Review Profiles** after setup. First-run import leaves automatic
   assignments and profile-switching shortcuts empty. Review the item and action
   shortcuts too. These can take effect when you click **Apply**.
4. Open **Layout** and try one hidden item. Check its neighbors, then try a
   keyboard shortcut. When the layout feels right, assign a startup profile,
   a display or a Space.
5. Open **Triggers** to review imported rules. Enable the module in **Settings →
   Modules** if necessary. Supported rules arrive switched off. Review each
   condition and action before you turn it on.

A saved placement can refer to an app that is currently closed. Open that app
before deciding whether its placement needs fixing. Skip a preset in doubt and
return to the importer later. Scripts, widget actions, tray shortcuts and
privacy approvals need your attention in Rebrab.

## Find a familiar control

| What you used in Bartender | Where to look in Rebrab |
| --- | --- |
| Shown, Hidden and Always Hidden | Drag icons between **Visible**, **Hidden** and **Always Hidden** in Layout. Use the New Items marker to choose where newcomers go. |
| Bartender Bar | **Rebrab Bar** sets where hidden items appear on each display, and how the row looks. It doesn’t open by itself when macOS shows its overflow. Assign **Show or hide Rebrab Bar at the pointer** to open it at your cursor. |
| Quick Search | Assign **Search menu bar items**. Press Return to click, ⇧Return to show without clicking or ⌘Return to right-click. Search can also open apps, apply profiles and run eligible automations. |
| Groups and spacers | Use **Layout** to group icons or drag in a spacer. Click the spacer in the menu bar to [edit it](GETTING_STARTED.md#add-a-spacer). Rebrab can import the Option-click preference. |
| Presets | **Profiles** saves a layout. **Use current displays** links it to that exact combination of monitors. A Focus or Space can take priority. |
| Show an icon when it changes | In **Triggers**, choose a change from the last image or compare with a saved image. This needs Screen Recording. |
| Display, power and network rules | **Triggers** can check screen width, charging, battery and Wi-Fi. A disconnected Wi-Fi rule needs the radio on. An unreadable network name does not count as an unfamiliar network. |
| Widgets | In **Widgets**, set a primary action for one click. Right-click to keep access to the full menu. Only run scripts you trust. |
| Presentation shortcut | Assign **Toggle Zen Mode**. It can temporarily hide eligible Visible items and pause Triggers. In Per-app mode, opt into temporary Standard hiding for this behavior. |
| Top Shelf | **Settings → Notch** offers music, audio output, hardware indicators, weather, calendar, Clipboard History, Shelf and agent status. The floating capsule works without a notch. |
| Clipboard search | Enable [Clipboard History](PERMISSIONS.md#clipboard-history) separately. Choose **Search Clipboard History** in Quick Search, submit a query and select a result. ⌘Return copies. A fresh Return pastes into the previous app. |
| File shelf and AirDrop | Enable **Shelf** and drop a file on the notch or capsule. Open **Files** to retrieve it or send it with AirDrop. |
| Scripting | Use [Shortcuts](SHORTCUTS.md), [AppleScript](APPLESCRIPT.md) or [links and the command line](URI_SCHEMES.md). Review automation access before enabling a script. |

## Choose a hiding method

Start with **Standard**. Several icons from one app can hide together. Without
Screen Recording, Rebrab uses app icons. Grant **Menu Bar Layout Access** if you
want to change the order. Per-app hiding needs separate access to Control Center.

To manage Apple items, choose the switch for your current method in Layout.
Standard can manage Time Machine, Siri and Weather. Per-app also supports
Spotlight, VPN and the Input menu. Rebrab leaves an item alone if macOS does
not identify it reliably. Turning off a locked item’s setting may require
unlocking the section first. See [Permissions](PERMISSIONS.md).

With multiple displays, macOS can fold some icons on a narrow display while
they remain visible on a wider one. Use the Rebrab Bar to find them.
An app-wide hide can affect every display. In Standard, opening Notification
Center can expose hidden icons briefly. To prevent this, turn off the clock
workaround in Privacy. Share a single window when presenting sensitive content.

## Switch back

Quit other menu bar managers. Choose **Restore Original Layout and Quit…** in
Rebrab’s icon menu if offered. A plain quit can leave Per-app settings in place.
Restoring can undo manual changes made since the layout was saved. If a restore
fails, keep Rebrab and its recovery files and follow the
[recovery guide](RESET_AND_UNINSTALL.md). Open Bartender after Rebrab quits.
