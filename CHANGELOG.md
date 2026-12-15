# Rebrab changelog

These notes ship in **What’s New**. See [Thaw’s history](https://github.com/thaw-app/Thaw/releases)
for releases before the fork.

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
