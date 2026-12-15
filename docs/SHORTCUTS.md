# Shortcuts and automation

## Set a keyboard shortcut

Rebrab ships with no shortcuts set. You choose the keys.

1. Right-click Rebrab's icon in the menu bar and choose **Settings…**.
2. Choose **Shortcuts**.
3. Pick a tab, click an action and press the keys you want.

| Action | Tab |
|---|---|
| Show or hide hidden items | Visibility |
| Show or hide Always Hidden items, while that section is on | Visibility |
| Swap shown and hidden items | Visibility |
| Turn "Hide items again" on or off | Visibility |
| Toggle Zen Mode | Visibility |
| Hide or show app menus | Visibility |
| Reveal the menu bar | Visibility |
| Search menu bar items | Menu Bar Items |
| Open an item by letter | Menu Bar Items |
| Open one item's menu | Menu Bar Items, under Open menu bar items |
| Show Layout | Layout |
| Turn Rebrab Bar on or off | Rebrab Bar |
| Show or hide Rebrab Bar at the pointer | Rebrab Bar |
| Apply a profile | Profiles, one row per saved profile, while you have profiles |

**Show or hide Rebrab Bar at the pointer** opens Hidden with keyboard navigation on the
pointer’s display. It can replace an inline reveal. If Hidden is already open in the Bar,
the shortcut closes it. The reveal lock still applies. The shortcut can’t open the Bar
while **Always show hidden items** is in effect. Your display and placement settings stay
unchanged. A Bartender 7 profile can bring this shortcut over if the keys are free.

In Debug builds with the notch suite on, its own shortcuts are under **Settings → Notch → Shortcuts**. One opens
or closes the notch tray, and each running module adds its own.

A few keys are fixed, and work while Rebrab's own menu is open. **⌘,** opens Settings, **⌘Q**
quits and **⌥⌘Q** restarts.

In those builds, **Esc** closes a notch tray you opened with a click, a shortcut, a menu
or VoiceOver. A tray that opened because the pointer rested on the notch doesn't take the
keyboard, so Esc goes to the app in front. Move the pointer away or click elsewhere to close it.

## Shortcuts and Spotlight

Zen Mode pauses the Triggers module. You can still apply a profile from Shortcuts and run
its scripts. Before sharing your screen, check the [limits of Zen Mode](../FREQUENT_ISSUES.md#zen-mode-and-screen-sharing).

Open the Shortcuts app, add an action, and search for "Rebrab". The same actions turn up in
Spotlight.

| Action | What it does |
|---|---|
| Show Hidden Menu Bar Items | Shows a list of the hidden items. Each has a button to show it on its own when Rebrab can show one item at a time |
| Toggle Hidden Menu Bar Items | Shows or hides the Hidden section |
| Toggle Always Hidden Menu Bar Items | Shows or hides the Always Hidden section |
| Reveal Hidden Menu Bar Section, Hide Menu Bar Section | Buttons in Show Hidden Menu Bar Items' list, not in the action list: show or hide the Hidden section |
| Swap Shown and Hidden Items | Swaps what is in view with what is hidden |
| Toggle Zen Mode | Turns Zen Mode on or off |
| Toggle Application Menus | Shows or hides the app's menus |
| Open Menu Bar Item | Opens the menu of the item you choose, showing it first if it is hidden |
| Reveal Menu Bar Item | A button in Show Hidden Menu Bar Items' list, not in the action list: brings one item into view |
| List Menu Bar Items | Returns the menu bar's items, or one section's, in the order Layout shows them |
| Apply Menu Bar Profile | Switches to the profile you choose |
| List Menu Bar Profiles | Returns your saved profiles, and which one is active |
| Open Rebrab Settings | Opens Settings |

While Zen Mode is on, the reveal actions can only hide items. Show Hidden Menu Bar Items fails with "Zen Mode is on". The two
toggles only hide: one whose section is out hides it, and one whose section is hidden fails with that message. Reveal
Menu Bar Item fails the same way, and so does Reveal Hidden Menu Bar Section unless Hidden is already out, when it does
what it always does. Open Menu Bar Item opens only an item already on the bar in view (not in macOS's overflow), checked
again when the open runs, and fails for any other; its item picker lists only Visible's items. Swap Shown and Hidden
Items only swaps back; a swap is refused with a "Zen Mode is on" message on screen, and so is one pressed before Zen
began that hadn't taken effect yet. Control Center's Hidden Items control only hides too, and says Zen Mode is on.
List Menu Bar Items needs an existing approval during Zen Mode. Turning Zen Mode on cancels
a pending approval dialog.

### The list actions

**List Menu Bar Items** returns each item's name, its section (Visible, Hidden or Always Hidden) and, when Rebrab knows
it, its app's bundle identifier. An item from it can go straight into Open Menu Bar Item.
- It needs Accessibility, and answers that it's off instead of listing what Rebrab saw before.
- Items in a section behind the reveal lock aren't listed, and neither is how many there are, even while one of them
  is shown on its own.
- An item's section is where Layout lists it: while Always Hidden is off, an item assigned to it is listed as Hidden.
- When prompted, grant access at your unlocked Mac. Approval lets any shortcut read item names
  during the session, including shortcuts started from another app. Names may include sensitive
  text such as a meeting title. See [Menu Bar Access for Shortcuts](PERMISSIONS.md#menu-bar-access-for-shortcuts)
  for when Rebrab can ask and how to end access.
- It never returns an item's description, help text, value or menu, pictures, positions, process or window numbers,
  or whether it's on screen or folded. For Rebrab's fuller read of the items, use the `dump-items` link or Settings ›
  Troubleshooting › Diagnostics › Item list.

**List Menu Bar Profiles** returns each profile's name and whether it's active, in the order the Profiles page lists
them. It asks nothing and needs no Accessibility. With Rebrab not running, none is active.

`shortcuts run` can save whatever a shortcut outputs to a file (inferred from `shortcuts help run`, not tried).

### Ask Siri

Rebrab registers phrases for seven actions. On macOS 27,
[Siri may not run a menu bar app’s actions by voice](../FREQUENT_ISSUES.md#siri-and-voice).
Use Shortcuts or Spotlight if a phrase doesn't work.

| Registered phrase | What it does |
|---|---|
| "What is Rebrab hiding" | Lists the hidden items |
| "Toggle hidden menu bar items in Rebrab" | Shows or hides the Hidden section |
| "Swap the menu bar with Rebrab" | Swaps what is in view with what is hidden |
| "Turn on zen mode in Rebrab" | Turns Zen Mode on or off |
| "Switch Rebrab to Work" | Switches to the profile you name |
| "Open Wi-Fi in Rebrab" | Opens the item you name |
| "Open Rebrab settings" | Opens Settings |

## Startup profile

With at least one saved profile, open **Settings → Profiles → Startup profile**. Choose a
profile for the next launch or **None** to clear the choice. This setting stays on this Mac.

Rebrab first handles any [Focus filter](#focus), including a Focus that ended while the app
was closed. A profile assigned to the current Space takes priority over the display’s profile.
The startup profile is the fallback when none of these selects a profile. If Rebrab can’t
check Focus or rule out a matching assignment, it skips the fallback.

If the selected profile was active when you quit, Rebrab normally keeps the layout you left.
To restore that profile’s saved layout instead, select it in **Profiles** and turn on
**Layout → Reapply the saved layout at startup**.

## Focus

Rebrab adds a Focus filter called **Set Menu Bar Profile**. A macOS Focus by itself
doesn’t turn on Zen Mode or pause triggers.
1. Open **System Settings → Focus** and pick a Focus.
2. Under **Focus Filters**, add **Set Menu Bar Profile**.

Rebrab switches to that profile when the Focus starts. When it ends:
1. A profile you switched to during the Focus stays. That's any switch the Focus didn't make: a shortcut, the menu,
   Shortcuts, a link or a trigger, or a profile you created.
2. Otherwise, if you moved to another Space or display during the Focus, that Space's or display's profile applies.
3. Otherwise, the profile you had before the Focus comes back, or stays if a later Focus already picked it. Rebrab
   remembers it across a relaunch, and a Focus that ended while Rebrab was quit is handled at the next launch.
4. Otherwise, the profile set for the current Space, else the current display, applies, if there is one.

One Focus following another restores the profile from before the first. With Profiles off, a Focus end switches
nothing.

Limits:
- A trigger that switched profile before the Focus and ended during it: its profile comes back at the Focus end.
- A trigger still on when the Focus ends brings back the Focus's profile when its own condition ends.
- A trigger whose condition is a Focus races the Focus filter when the Focus starts and ends, and whichever switch
  lands last wins.
- Your switch wins over a Space or display change that came after it.
- A Space or display that changed and changed back counts as unchanged.

## Control Center

Rebrab adds two controls you can place in Control Center:

- **Reveal Hidden Items**
- **Toggle Zen Mode**

## rebrab:// links

The [URL schemes](URI_SCHEMES.md) page lists every link. These do what the shortcuts above do:

| Link | What it does |
|---|---|
| `rebrab://toggle-swap` | Swaps shown and hidden items |
| `rebrab://toggle-zen-mode` | Turns Zen Mode on or off |
| `rebrab://toggle-layout-editor` | Opens or closes the quick layout editor, without opening Settings |
| `rebrab://item-hints` | Shows or hides the letters for opening an item by letter |

Run one from Terminal to try it:

```sh
open "rebrab://toggle-zen-mode"
```

Rebrab also has links that list items, open an item, and list or apply profiles. An app has to be
authorized before it can use them, the same way as for changing settings.
