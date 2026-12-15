# Make your app work with Rebrab

On macOS 27, macOS draws the menu bar in one window. Rebrab uses the information
your app publishes to recognize each item between launches and keep it in the right section.

This guide adapts Thaw’s advice for app developers. The examples come from
[an upstream discussion](https://github.com/orgs/thaw-app/discussions/1242)
and work on [Barometer](https://github.com/mackid1993/Barometer). The reports linked below
describe that history.

## In short

1. Give every item a fixed `autosaveName` and accessibility identifier, before it is first shown.
2. Keep changing text, such as a temperature, out of the button's title. Draw it into the image.
3. Make each item once, and hide it with `isVisible`.
4. Keep your main thread free to answer Accessibility requests.
5. If independent hiding matters, test a helper app with its own bundle identifier.
6. Test from `/Applications`, then check each item in **Rebrab → Settings → Layout**.

## How Rebrab tells items apart

Rebrab normally pairs your app’s bundle identifier with a stable Accessibility identifier.
If the identifier is missing or transient, Rebrab can fall back to displayed text. A changing
title can then look like a new item. Separately, macOS uses the item’s `autosaveName` to
remember its position. Use the same unique, persistent string for both names.

For the matching logic, see [MenuBarItemAXProvider](../Thaw/Items/Interaction/MenuBarItemAXProvider.swift).

## Give every item a fixed name

```swift
let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
// Name it before it is first shown, so it is never seen without one.
item.autosaveName = "com.example.app.cpu"
if let button = item.button {
    button.setAccessibilityIdentifier("com.example.app.cpu")
    button.setAccessibilityLabel("CPU")
}
item.isVisible = true
```

- **Name it before it is shown.** Set the autosave name, accessibility identifier and label before the item's first `isVisible`. A manager that sees an unnamed item can pair it with the wrong name.
- **One name per item, for good.** Give each item its own name and never reuse one for different content. A second item of the same kind gets `.2`, a third `.3`, and so on.
- **Don't rename an item that has shipped.** macOS keeps the position it saved under the old name, so after a rename your app has two entries for one item. That can make matching an item to its saved position ambiguous.
- **Make it once.** Keep each item for as long as the app runs, and hide it with `isVisible`. Removing an item and making it again, or using `.removalAllowed`, gives a manager a new item each time. An item that only shows some of the time, such as a music player, is the one this matters for most.
- **Leave the window's title alone.** Don't set the title of the status item's window.

## Keep live values out of the title

A button title such as a temperature or count can become the item’s accessibility title.
You can draw the text into an image and publish the reading as a separate accessibility value.
For a rendered `NSImage` named `reading`, set these properties on the button.

```swift
button.title = ""
button.imagePosition = .imageOnly
button.image = reading // the text, drawn into an image
button.setAccessibilityValue("62 °C")
```

<details>
<summary>Examples from upstream bug reports</summary>

### Apps whose names keep changing

Thaw has worked around a number of apps whose item names change all the time:

- **Dato** shows the date and a countdown to your next event, so its name keeps changing, whatever date format you pick ([#1175](https://github.com/thaw-app/Thaw/issues/1175)).
- **Amphetamine**'s one item switches between `Item-0`, `∞` and `𝗧`.
- **ThermalForge**, **MacThrottle**, **Macs Fan Control** and **iStat Menus** show live temperatures and readings.
- **Outlook** puts a countdown to your next meeting in front of its name.

A fixed name in your own app is the fix that lasts. Each app above needed a change in Thaw itself, and Thaw no longer adds workarounds for single apps.

For these apps, Thaw strips out the changing part of the name, or tells the items apart by where they sit. It learns to do the same for an app with a single item that renames itself, such as WeChat with its unread count.

Position only goes so far. When an app has several items, moving one can swap which is which.

### Items with no name

Set an autosave name and an accessibility identifier, as above, and your items never end up as one of these.

An item that publishes no name of its own gets a placeholder from macOS by its position: `Item-0`, `Item-1` and so on. Thaw can tell two of an app's unnamed items apart only by their order, so moving one can make them trade places in Layout, or trade sections.

It happened to Rectangle, whose item became `Item-0` when its old AppKit placeholder name could no longer be read. Little Snitch had it worst, below.

### What Little Snitch went through

Little Snitch's agent shows its item through Control Center, so Thaw saw it as `com.apple.controlcenter:Item-0`, with no name and no app behind it. Thaw had to work out which item was Little Snitch's by matching it indirectly. For months, people saw what looked like Thaw bugs:

1. It wasn't listed by name in Layout, and dragging it there didn't last ([#709](https://github.com/thaw-app/Thaw/issues/709), [#372](https://github.com/thaw-app/Thaw/issues/372)).
2. It went back to Hidden a few minutes after being moved, and in 2.0.0-beta.13 it wouldn't stay anywhere ([#651](https://github.com/thaw-app/Thaw/issues/651), [#575](https://github.com/thaw-app/Thaw/issues/575), [#643](https://github.com/thaw-app/Thaw/issues/643)).
3. Clicking it while hidden made Thaw's own icon chase the cursor ([#332](https://github.com/thaw-app/Thaw/issues/332)).
4. Its agent came back twice after the Mac woke from sleep ([#641](https://github.com/thaw-app/Thaw/issues/641)).
5. On macOS 27 it was missing from Thaw altogether, and clicking it opened Thaw's hidden items, until its GUI Scripting option was turned on ([#1179](https://github.com/thaw-app/Thaw/issues/1179), [#1220](https://github.com/thaw-app/Thaw/issues/1220)).

These cases illustrate why a stable name from your own app’s process helps.

</details>

## Answer Accessibility requests quickly

Rebrab asks apps about their menu bar items through Accessibility. Requests have a time
limit so that a single slow app can’t stall the whole menu bar. Keep long-running work off
the main thread, especially at launch. Otherwise your items may temporarily disappear from
Layout.

## Let each item be hidden on its own

Both of Rebrab’s hiding methods operate on apps. One item in Visible can keep
[the app’s other items](../FREQUENT_ISSUES.md#several-items-from-one-app) visible too.

The way round it is to show each item that should hide on its own from a separate app, with its own bundle identifier. Barometer tried this in [Barometer#4](https://github.com/mackid1993/Barometer/pull/4), with a small helper app inside the main one that shows a single item:

1. Build the helper as an app of its own, with its own bundle identifier, such as `com.example.app.gpu`. Set `LSUIElement` to true in its `Info.plist`, so it has no Dock icon.
2. Put it inside the main app, at `Contents/Library/LoginItems/`.
3. In the helper, check `Bundle.main.bundleIdentifier` before you touch `NSStatusBar`, and make its one item as described above.
4. Sign the helper first, under its own identifier, and then the main app, so the main app's signature covers a helper that is already signed.
5. Start the helper from the main app, for example with `SMAppService.loginItem(identifier:)`, and make sure only one copy of it runs.

Check that macOS identifies the helper separately. For Per-app hiding, it also needs an entry in **System Settings → Menu Bar**.

## Other things that cost an item its place

- **Don't edit saved positions.** Leave AppKit's visibility and position defaults, and Control Center's preferences, alone. An app that wrote to Control Center's preferences sent its own icon to Hidden in Thaw and other menu bar managers ([#605](https://github.com/thaw-app/Thaw/issues/605)).
- **Don't reorder items from code.** Leave where an item sits to macOS and the person using it.
- **Keep your own menu bar hiding off.** If your app can hide other menu bar items itself, turn that off while Rebrab is running, or ask people to use one or the other. Two apps arranging the same bar undo each other's work.
- **Let `LSUIElement` make it an agent.** Setting the `.accessory` activation policy before the run loop starts gives items no height on macOS 27, and no manager can place them.
- **Test from `/Applications`.** The same app launched from a build folder can get items with no height. Install it before you judge how it works with a manager.
- **Run one copy, and expect to be relaunched.** A second launch should hand over to the first one and quit. To apply new menu bar spacing, Rebrab can ask apps with menu bar items to quit and open them again, and an app that also restarts its own helper ends up with two icons.

## Check it

1. Open **Settings → Layout** in Rebrab and put each of your items in a section.
2. Quit your app and open it again.
3. If an item only shows some of the time, hide and show it a few times.
4. Check that each item is listed once, under its own name, in the section you put it in.

If it isn't and you've followed this page, [open an issue](https://github.com/amanthanvi/rebrab-macos/issues/new/choose) with your app's bundle identifier and the autosave names of its items.
