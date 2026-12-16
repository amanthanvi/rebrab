# Rebrab changelog

These notes ship in **What’s New**. See [Thaw’s history](https://github.com/thaw-app/Thaw/releases)
for releases before the fork.

## [1.2.0]

**macOS 27.2 or later · Apple silicon · Build 6**

You can now make room on a crowded display, move spacers between sections and open a tray of tools from the notch. On a display without a notch, the tray opens from a floating capsule.

### Menu bar

- **Keep your layout across displays.** Rebrab checks how much space each screen has. Choose where the Rebrab Bar opens and where a hidden item appears while you use it.
- **Arrange items and spacers.** Drag a spacer into any section. Click it in the menu bar to change its size, color or label. Group items, undo a move and choose a look for each display or Space.
- **Choose which Apple items to manage.** In Layout, Standard can manage Time Machine, Siri and Weather. Per-app also supports Spotlight, VPN and the Input menu. Each method requires separate consent. Rebrab leaves ambiguous items alone.
- **Clear the bar for a presentation.** Zen Mode can hide eligible Visible items without editing your layout. Per-app users can opt into Standard hiding during Zen. Set a Toggle Zen Mode shortcut to hide Rebrab’s own icon, too.
- **Keep locked items out of view.** In Standard, opening or closing Notification Center can show hidden items for several seconds. You can now disable that behavior in Privacy. The clock and its shortcut may then stop opening Notification Center while items are hidden.

### Notch and search

- **Pick the tools you need.** In Settings → Notch, turn on the tray and choose music, audio output, devices, system controls, weather, calendar, files or coding agent activity. Each tool starts off.
- **Find a past copy.** Exclude sensitive apps before you enable recording. Search text, images and files in Clipboard History, then paste into the previous app, copy, pin or delete an entry.
- **Drop a file on the notch.** Shelf also accepts drops on the floating capsule. Open Files to drag a file out or send it with AirDrop.
- **Get a heads-up about rain.** Weather can send forecast alerts to Notification Center. The optional alerts omit your location.
- **Run a rule from Quick Search.** Match an icon against a saved image or show your VPN when you join a network outside your usual list.
- **Quiet the notch during a Focus.** In System Settings → Focus, add Rebrab’s filter to allow only urgent activities. You can also switch profiles.
- **Show an item without opening its menu.** Use Show Menu Bar Item in Shortcuts. On an unlocked Mac you can also list items and profiles. AppleScript can list items, open a menu or apply a profile after approval.
- **Give a widget a one-click action.** Right-click for the full menu. Widgets can also show weather, graphics usage or the current track.

### Settings and updates

- **Match your desk.** Link a profile to the exact set of monitors you connect, even when your main display stays the same.
- **Bring your setup with you.** Export settings and profiles together. Review imported layouts, spacers and rules before applying them. Execution approvals stay on this Mac. Back up settings locally or sync selected layout and visibility settings through a folder you choose.
- **Check for a new release.** Open About to check GitHub. Automatic checks are optional. Rebrab can verify the download before you replace the app in Finder.
- **Use your preferred language.** This release expands German, Spanish, French, Japanese, Brazilian Portuguese and Simplified Chinese across the app, its helpers and Shortcuts.

## [1.1.0]

**macOS 27.2 or later · Apple silicon · Build 5**

You can now open the Rebrab Bar at your pointer, choose a startup profile and review more of your Bartender setup before applying it.

### Menu bar and profiles

- **Bring the Bar to your pointer.** Assign “Show or hide Rebrab Bar at the pointer” in Shortcuts. Press it again to close the row. Your usual reveal settings stay the same.
- **Choose a startup profile.** In Profiles, choose the layout to use when no Focus, Space or display selects one. Leave it at None to keep the existing behavior.
- **Pause triggers in Zen Mode.** Trigger holds end, script conditions stop sampling and new trigger actions wait for fresh readings after Zen. A switch already in progress can finish. Manual shortcuts, Focus and independent scripts still work.

### Moving from another app

- **Review profiles after setup.** Choose Review Profiles to see imported layouts. First-run import leaves automatic associations and profile shortcuts unassigned. Set them in Profiles once you’ve checked the layout.
- **Import more Bartender rules.** App and battery level conditions can show items or switch profiles. Combined conditions stay together. Older rules can also show items while your Mac runs on battery or Wi-Fi is on but disconnected. Every draft starts off. Rebrab skips scripts and reports rules it cannot match.
- **Keep your shortcuts.** Rebrab recognizes Bartender 7’s pointer shortcut and reports conflicts with existing bindings. If you imported rules before, check for older separate rules before enabling a combined one.

### Fixes and limits

- **Clicks at the top edge** now reach the clock on displays with an inset clock frame.
- **Switching managers** still requires quitting the other manager first. macOS controls visibility by app, so icons from one app can hide together.
- **Updates are manual.** For a new version, open Releases on GitHub from About.

## [1.0.0]

**macOS 27.2 or later · Apple silicon · Build 2**

Rebrab’s first release gives you three places for menu bar items. Keep daily tools in Visible, bring Hidden back with a click or a shortcut, and use Always Hidden for the rest.

### Get started

- **Open Settings from the menu bar icon.** Simple Mode puts the sections and the most common controls on one page. Switch to the full settings window for Layout, profiles and shortcuts.
- **Find an item by typing its name.** Search can open a hidden item. Use the Rebrab Bar when there is no space beside the notch.
- **Keep a layout for each task.** Save profiles and switch between them. Import layouts from Bartender, Ice and SaneBar, or use a layout backup to undo a change.
- **Restore your original layout before uninstalling.** Choose Restore Original Layout and Quit from the icon’s menu. If a change cannot be restored, Rebrab stays open and explains what went wrong.

### Privacy and control

- **You choose what to grant.** Full menu bar control needs Accessibility. Layout access lets Rebrab change the order. Screen Recording is optional and provides pictures of menu bar items.
- **No account or telemetry.** Release notes are included in the app. For a newer version, open the releases page from About.
- **Automation requires approval.** Apps that read or press other apps’ menu bar items need separate permission. Bundled modules receive profile events through an authenticated local connection.

### Known limitations

- **macOS hides items by app.** Two items from the same app can appear together. Standard hiding can also conceal system indicators and apps outside Applications.
- **The reveal lock is a privacy screen.** macOS can briefly expose hidden items, including when Notification Center opens. Avoid relying on it to keep sensitive information off a shared screen.
- **Updates are manual.** The experimental notch modules are available in development builds only.
