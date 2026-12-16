# Shortcuts and automation

To reach a hidden item from the keyboard, assign **Search menu bar items**, type
its name and press **⇧Return** to show it. Press **Return** instead if you want
to click it. Some items act immediately when clicked.

For workflows, use the [Shortcuts app](#shortcuts-and-spotlight),
[Control Center](#control-center), [AppleScript](APPLESCRIPT.md) or
[links and the command line](URI_SCHEMES.md). Finish setup and leave Rebrab
running so it can see your menu bar.

## Set a keyboard shortcut

Rebrab ships with its global shortcuts unassigned.

1. Right-click Rebrab’s menu bar icon and choose **Settings…**.
2. Choose **Shortcuts** and open a tab.
3. Click the recorder beside an action and press the keys you want. If the keys
   already belong to another action, clear that binding or use different keys.

| Tab | Actions |
| --- | --- |
| Visibility | Show or hide hidden items, show or hide Always Hidden items, swap shown and hidden items |
| Visibility | Turn “Hide items again” on or off, toggle Zen Mode, hide or show app menus, reveal the menu bar |
| Menu Bar Items | Search menu bar items, open an item by letter, open a specific item under **Open menu bar items** |
| Layout | **Show Layout** opens or closes the quick layout editor |
| Rebrab Bar | Turn the Bar on or off, show or hide the Bar at the pointer |
| Profiles | Apply a saved profile. This tab appears when Profiles is on and you have saved profiles |

The Always Hidden shortcut appears when you enable the section. A shortcut for
an app you’ve quit stays in **Open menu bar items** so you can clear it.
**Reveal the menu bar** brings down the macOS menu bar in full screen and may
move the pointer to the top edge.

**Show or hide Rebrab Bar at the pointer** opens Hidden with keyboard navigation
on the pointer’s display. It can replace an inline reveal. Press it again to
close a Bar that’s showing Hidden. The reveal lock still applies. **Always show
hidden items** prevents this shortcut from opening the Bar. Your display and
placement settings stay unchanged.

A Bartender 7 import can bring over section, Search, item, profile, Zen Mode,
keyboard navigation and Bar-at-pointer shortcuts. Review the import before
applying it. Rebrab skips conflicts and unreadable combinations. Only function
keys can import without modifiers. Set tray, Files and Clipboard shortcuts
separately in [Notch](#notch-shortcuts).

While Rebrab’s menu is open, **⌘,** opens Settings, **⌘Q** quits and **⌥⌘Q**
restarts. In Settings, search for a control by name, such as “Open Files”.
Use the arrow keys to select a result and Return to jump to its pane.
**⌘[** and **⌘]** go back and forward through the panes you’ve visited.

## Search by keyboard

Open Search with your shortcut or [a link](URI_SCHEMES.md#supported-actions).
In **Settings → Visibility**, choose **Extended** to see items immediately or
**Compact** to see just the field until you type. **Show shortcut bar** controls
the hints below the list. The keys work with the hints hidden.

| Keys | What happens |
| --- | --- |
| ↑ or ↓ | Select a result |
| Tab or ⇧Tab | Jump to the next or previous group. At an end, Tab resumes ordinary focus navigation |
| Return | Click the selected item or run the selected command |
| ⇧Return | Show the item temporarily without clicking it |
| ⌘Return | Right-click the item |
| ⌥Return or ⌥⌘Return | Option-click or Option-right-click the item. Rebrab won’t retry without Option |
| ⌘E | Rename the selected item. Return saves and Esc cancels |
| ⌘K | Show item actions, including grouping and moving |
| ⌘1, ⌘2 or ⌘3 | Move the item to Visible, Hidden or Always Hidden, respectively |
| ⌘L | With an item selected, open Layout in Settings |
| ⌘, | Open Settings |
| Esc | Leave a module search or close Search |

Search leaves out items behind a reveal lock. An app can have multiple items,
so check the selected result before pressing Return. When an input method is
composing text, it takes the arrows, Return and Esc first.

With at least two characters, Search also offers matching **Profiles**,
**Automations**, **Actions** and **Applications**. For example, type “triggers”
to see automations the running Triggers module can run now. Select one and press
Return to run it. An unavailable or changed automation won’t run from an old
result. Zen Mode pauses Triggers and removes those results.

### Search Clipboard History

With [Clipboard History](PERMISSIONS.md#clipboard-history) enabled, choose
**Search Clipboard History**. Enter a word or a filter like `kind:image`,
`kind:file` or `app:Mail`. Click **Search** or press Return to see up to 20
matching entries. Ordinary searches never read your history.

| With a clipboard result selected | Action |
|---|---|
| ↑ or ↓ | Select a different result |
| Return | Paste into the previous app if it still has focus and Accessibility allows it |
| ⌘Return | Copy without pasting |
| ⌘P | Pin or unpin |
| ⇧⌘Delete | Delete the selected entry from history |
| Esc | Return to menu bar items and discard the query |

Press Return once to search. Release it before pressing it again to paste.
If the destination changed or you need to check it first, use **Copy**.
Rebrab discards the query even if **Remember last search** is on.

## Notch shortcuts

In **Settings → Notch → Shortcuts**, assign **Open Notch Tray**. Enable Shelf
for **Open Files** or Clipboard History for **Open Clipboard History**.
Running modules can offer additional shortcuts. Recording copies in Clipboard
History requires a separate choice.

Under **Opening and closing**, choose how long the tray stays open after a
shortcut or menu command. The default is five seconds. Choose **Never** to
keep it open until closed. Files and Clipboard can each use a different time.
Once the pointer enters the tray, the ordinary pointer-leave delay applies.

Esc closes a tray opened with a click, shortcut, menu or VoiceOver. A tray that
opened on hover leaves the keyboard with the front app. Move the pointer away
or click elsewhere to close it.

## Shortcuts and Spotlight

Open the Shortcuts app, add an action and search for “Rebrab”. You can also
find Rebrab actions in Spotlight. Unlock your Mac to run these actions or use
the buttons in a result.

| Action | What it does |
| --- | --- |
| Show Hidden Menu Bar Items | Displays an interactive list of hidden items |
| Toggle Hidden Menu Bar Items | Shows or hides Hidden |
| Toggle Always Hidden Menu Bar Items | Shows or hides Always Hidden when enabled |
| Swap Shown and Hidden Items | Trades the two groups or trades them back |
| Toggle Zen Mode | Turns Zen Mode on or off |
| Toggle Application Menus | Shows or hides the front app’s menus |
| Show Menu Bar Item | Reveals the chosen item temporarily without clicking it |
| Open Menu Bar Item | Clicks the chosen item, revealing it first if necessary |
| List Menu Bar Items | Returns items in Layout order, optionally filtered by section |
| Apply Menu Bar Profile | Applies a saved profile with Profiles enabled and reports layout problems |
| List Menu Bar Profiles | Returns profiles in saved order and indicates which is active |
| Open Rebrab Settings | Opens Settings |

**Show Hidden Menu Bar Items** includes buttons for **Reveal Hidden Menu Bar
Section**, **Hide Menu Bar Section** and, when available, **Reveal Menu Bar
Item**. These buttons appear inside the result.

### Choose a hidden item each time

1. Create a shortcut and add **List Menu Bar Items**. Set **Section** to **Hidden**.
2. Add **Choose from List** and pass it the items from the first action.
3. Add **Open Menu Bar Item** and use **Chosen Item** as its input.
4. Run the shortcut at your unlocked Mac. Read the approval request before
   allowing it. Pick an item whose click you want to perform.

To reveal it without a click, use **Show Menu Bar Item** in step 3. It also accepts
a fixed item from the picker. The reveal is temporary and can show other icons owned
by that app. A successful request can’t guarantee the icon fits on your display.

For a shortcut that always opens the same item, add just **Open Menu Bar Item**
and choose the item when you create the shortcut. If you share a shortcut,
remember that the recipient’s menu bar may have different items.

### The list actions

**List Menu Bar Items** needs Accessibility. It returns each item’s name, section
and, when known, app bundle identifier. An item goes straight into **Open Menu
Bar Item**. When Always Hidden is off, items assigned to it appear in Hidden.
A locked section contributes no entries or count, even if you temporarily
revealed one of its items. The result excludes descriptions, help, values,
pictures, coordinates, process IDs, menus and visibility state.

An approval to read items lets **any shortcut you run** read their names for
the session, including shortcuts started by another app. Names may include
meeting titles. See [Menu Bar Access for Shortcuts](PERMISSIONS.md#menu-bar-access-for-shortcuts)
for when Rebrab can ask and how to end access.

**List Menu Bar Profiles** reads saved names without Accessibility or a menu bar
approval. With Rebrab closed, it reports no active profile.

### During Zen Mode

Before sharing your screen, check the [limits of Zen Mode](../FREQUENT_ISSUES.md#zen-mode-and-screen-sharing).

- Shortcuts can close a section or undo a swap. Zen Mode refuses new reveals,
  swaps and **Show Hidden Menu Bar Items**.
- **Open Menu Bar Item** can open only an item already in view on the menu bar.
  An item in macOS overflow is unavailable. The picker suggests only Visible items.
- **List Menu Bar Items** needs an existing approval. Starting Zen Mode cancels
  a pending approval dialog.
- You can still apply a profile from Shortcuts. That can change the layout and
  run approved profile scripts. [AppleScript](APPLESCRIPT.md) refuses profile
  commands during Zen Mode.

### Ask Siri

Rebrab registers phrases for ten actions. On macOS 27,
[Siri may not run a menu bar app’s actions by voice](../FREQUENT_ISSUES.md#siri-and-voice).
Use Shortcuts or Spotlight if a phrase doesn’t work.

| Example phrase | What it does |
| --- | --- |
| “What is Rebrab hiding” | Lists hidden items |
| “Toggle hidden menu bar items in Rebrab” | Shows or hides Hidden |
| “Swap the menu bar with Rebrab” | Swaps shown and hidden items |
| “Toggle zen mode in Rebrab” | Turns Zen Mode on or off |
| “Switch Rebrab to Work” | Applies a profile named Work |
| “List my profiles in Rebrab” | Returns your saved profiles |
| “List menu bar items in Rebrab” | Returns items you’ve allowed Shortcuts to read |
| “Show Wi-Fi with Rebrab” | Reveals the Wi-Fi item without clicking it |
| “Open Wi-Fi in Rebrab” | Clicks the Wi-Fi item |
| “Open Rebrab settings” | Opens Settings |

## Startup profile

With at least one saved profile, open **Settings → Profiles → Startup profile**.
Choose a profile for the next launch or **None** to clear the choice. This
setting stays on this Mac.

Rebrab first handles any [Focus filter](#focus), including a Focus that ended
while the app was closed. A profile assigned to the current Space takes priority
over the display’s profile. The startup profile is the fallback when none of
these selects a profile. If Rebrab can’t check Focus or rule out a matching
assignment, it skips the fallback.

If the selected profile was active when you quit, Rebrab normally keeps the
layout you left. To restore that profile’s saved layout instead, select it in
**Profiles** and turn on **Layout → Reapply the saved layout at startup**.

## Focus

Rebrab adds a Focus filter called **Set Menu Bar Profile**. A macOS Focus alone
doesn’t turn on Zen Mode or pause Triggers.

1. Open **System Settings → Focus** and pick a Focus.
2. Under **Focus Filters**, add Rebrab’s **Set Menu Bar Profile** filter.
3. Choose a profile, turn on **Quiet the notch**, or do both.

**Quiet the notch** is off by default. With it on, only urgent activities appear
in the notch or floating capsule during this Focus. Leave **Profile** empty to
quiet the notch without switching layouts.

If you chose a profile, Rebrab switches to it when the Focus starts. When it
ends, Rebrab uses the first applicable rule.

1. Keep any profile you selected or created during the Focus. This includes
   switches by shortcut, menu, link, script or trigger.
2. If you moved to another Space or display during the Focus, apply that
   Space’s or display’s profile.
3. Restore the profile you had before the Focus. Rebrab remembers it across
   relaunches and handles a Focus that ended while Rebrab was closed.
4. Apply the profile assigned to the current Space or, failing that, the display.

One Focus following another restores the profile from before the first. When
Profiles is off, ending a Focus leaves your setup alone.

Your own switch takes priority even if you change Space or display later. A Space
or display that changed and changed back counts as unchanged. A trigger that
started before the Focus and ended during it can have its profile restored at
the end of the Focus. A trigger still active when the Focus ends can restore the
Focus profile when the trigger ends. If a trigger and a Focus filter both switch
profiles on the same Focus change, the last completed switch wins.

## Control Center

Open Control Center, edit the controls and search for Rebrab. Add **Reveal Hidden
Items** or **Toggle Zen Mode**. Both send a toggle to the running app. Allow time
for the displayed state to refresh before pressing again. The Hidden control
respects the reveal lock and can only close Hidden during Zen Mode.

## rebrab:// links

Use a link to trigger an action from a launcher or Terminal. For example, this
command opens or closes Search.

```sh
open "rebrab://search"
```

The [URL guide](URI_SCHEMES.md) covers prefilled searches, item and profile
lists, layout changes and [`rebrabctl`](URI_SCHEMES.md#command-line-tool).
For a direct reply, such as a list of item identifiers or confirmation that a
click drew a response, use [AppleScript](APPLESCRIPT.md).
