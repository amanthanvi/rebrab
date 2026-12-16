# Make your app work with Rebrab

On macOS 27.2 and later, macOS draws the menu bar in one window. Rebrab reads
Accessibility information to recognize your app’s items across launches. A stable
identity keeps each item in the right section and keeps shortcuts aimed at it.

## In short

1. Give each item a permanent, unique `autosaveName` and Accessibility identifier.
2. Give the button a short, descriptive label. Publish changing readings separately.
3. Keep the item alive and use `isVisible` to hide or show it.
4. Keep your main thread free to answer Accessibility requests.
5. Test the installed app from `/Applications`, with just one menu bar manager running.

To control Rebrab from your app, see [automation](#automate-rebrab).

## How Rebrab tells items apart

Rebrab normally pairs your app’s bundle identifier with a stable Accessibility
identifier. It can also inspect the status button beneath the item. If a name is
missing or transient, Rebrab may fall back to displayed text or position.
A changing title can look like a new item. Two items with the same name can
exchange identities when you move them.

AppKit uses `autosaveName` to remember the item’s position. Use the same persistent
string for both names. See [MenuBarItemAXProvider](../Thaw/Items/Interaction/MenuBarItemAXProvider.swift)
for how Rebrab reads them.

## Give every item a fixed name

This example creates a CPU meter. Keep a strong reference to the meter for as long
as the app runs. Configure the item as soon as you create it.

```swift
import AppKit

@MainActor
final class CPUMeter {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

    init() {
        let identifier = "org.example.meter.cpu"
        item.autosaveName = identifier
        item.button?.setAccessibilityIdentifier(identifier)
        item.button?.setAccessibilityLabel("CPU temperature")
        item.button?.image = NSImage(systemSymbolName: "cpu", accessibilityDescription: nil)
    }

    func setVisible(_ visible: Bool) {
        item.isVisible = visible
    }

    func update(image: NSImage, reading: String) {
        guard let button = item.button else { return }
        button.title = ""
        button.imagePosition = .imageOnly
        button.image = image
        button.setAccessibilityValue(reading)
    }
}
```

Give a GPU meter its own name, such as `org.example.meter.gpu`. Preserve these
names across launches, reordering, language changes and app updates. Leave the
status item window’s title alone. Changing an autosave name can leave a second
entry in the saved order.

## Keep live values out of the title

Draw a reading into an image and call `update(image:reading:)` with that image and
a spoken equivalent such as `"62 °C"`. Keep the label stable. A meeting title,
temperature or unread count in the button’s title can become its Accessibility
title. Keep sensitive data out of identifiers. Other apps can receive item names
and identifiers through approved automation.

## Answer Accessibility requests quickly

Rebrab limits how long it waits for each app. Move expensive work off the main
thread, especially at launch. If you update a reading asynchronously, deliver the
finished result to AppKit on the main actor. Check that your menu still opens
when a refresh is under way.

## Let each item be hidden on its own

Both Standard and Per-app hiding operate on apps. One item in Visible can keep
[the app’s other items](../FREQUENT_ISSUES.md#several-items-from-one-app) visible too.
Separate identifiers let Rebrab recognize the items, but macOS still controls
their visibility together.

If two items need independent visibility, test a helper app for one of them.

1. Give the helper its own bundle ID, such as `org.example.meter.gpuhelper`, and
   set `LSUIElement` to true in its `Info.plist`.
2. Embed the helper in `Contents/Library/LoginItems/`. Sign the helper under its
   own identifier before signing the containing app.
3. Create the helper’s item inside the helper process. Check its bundle ID and
   ensure only one copy runs. If you register a login item with
   `SMAppService.loginItem(identifier:)`, respect the user’s login item choice.
4. Check that Rebrab sees different owners. Per-app hiding also needs a separate
   entry for the helper in **System Settings → Menu Bar**.

## Other things that cost an item its place

- Leave AppKit’s saved positions and Control Center’s preferences alone. Let the
  person using the Mac choose the order.
- Use `LSUIElement` for a menu bar agent. Switching to `.accessory` before the
  run loop starts can leave status items with zero height.
- Test a copy installed in `/Applications`. Standard hiding can remove menu bar
  items belonging to apps launched from build folders.
- Expect a relaunch after a spacing change. If your app also restarts its helper,
  make sure a second launch doesn’t create a second status item.

## Automate Rebrab

Use [links](URI_SCHEMES.md) for actions and settings, the
[AppleScript dictionary](APPLESCRIPT.md) for one-time requests with direct replies,
or [Shortcuts](SHORTCUTS.md) to let people choose items and profiles themselves.

An app can open Search without requesting permission to change settings.

```swift
import AppKit

@MainActor
func openRebrabSearch() -> Bool {
    guard let url = URL(string: "rebrab://search") else { return false }
    return NSWorkspace.shared.open(url)
}
```

This link toggles Search. The return value says whether macOS accepted the URL.
If your app needs to identify one menu bar item, use
[`list-items`](URI_SCHEMES.md#launcher-operations) and pass the exact returned
`id` to the next operation. Treat it as opaque. Even with stable names, an ID
you construct from your bundle ID and autosave name can select the wrong item.

## Check it

1. Open **Settings → Layout** in Rebrab. Check that each item appears once.
2. Arrange the items, change their readings and toggle their visibility.
3. Quit your app and reopen it. Check the names, sections and order again.
4. In [Search](SHORTCUTS.md#search-by-keyboard), select each item and use
   **⇧Return** to reveal it without a click. Test clicks only on items you can
   operate safely. If Rebrab can’t verify a target, check for duplicate names,
   missing identifiers and stale helper processes.

If the issue persists, [open an issue](https://github.com/amanthanvi/rebrab/issues/new/choose)
with your app’s bundle ID, its autosave names and steps to reproduce it. Omit
private item values, screenshots and full menu bar dumps.

This guide builds on Thaw’s advice for app developers and the Barometer team’s
experience with helper apps.
