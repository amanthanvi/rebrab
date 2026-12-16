# Rebrab changelog

These notes ship in **What’s New**. See [Thaw’s history](https://github.com/thaw-app/Thaw/releases)
for releases before the fork.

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
