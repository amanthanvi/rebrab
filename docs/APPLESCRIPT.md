# Control Rebrab with AppleScript

Rebrab 1.2.0 provides [12 AppleScript commands](../Thaw/Resources/Rebrab.sdef).
Open Rebrab and finish setup. In Script Editor, choose **File → Open Dictionary**
and select Rebrab. Paste this line into a new script and click **Run**.

```applescript
tell application "Rebrab" to search menu bar
```

This opens [Search](SHORTCUTS.md#search-by-keyboard) with an empty field. macOS may ask whether Script Editor can control Rebrab. Review that choice in **System Settings → Privacy & Security → Automation**.

## What requires approval

Run scripts from your unlocked Mac in the same login session as Rebrab. In Reduced Mode, only `open Rebrab settings` can run. For the item commands, Rebrab needs Accessibility and must have read the menu bar at least once.

The section commands, empty Search and Settings work without changing Rebrab’s privacy settings. Reveal locks still apply. Zen Mode prevents opening a hidden section and refuses searches, item commands and profile commands.

To supply search text, list or act on individual items, or use profiles, turn on **Settings → Privacy → Apps that change settings → Let apps change settings**. That switch also enables the [settings links](URI_SCHEMES.md#settings-uri) for apps you approve. Leave it off if you only use the basic commands.

Rebrab asks for **each** of these requests. Approving one gives the script host no lasting access. A script cannot use another app’s or a shortcut’s approval. Choose **Deny** for a request you didn’t start. Locking the Mac, switching users, starting Zen Mode, turning the switch off or choosing **End Menu Bar Access Now** cancels a pending approval. A question closes after 30 seconds without an answer.

Run the examples individually. Rebrab waits at least three seconds between approval dialogs, even after Allow. A denial blocks further script prompts for a minute. Repeated refusals can lengthen the wait. If the script reports a permission error, check the switch and wait before trying again.

## Sections and Search

| Command | What happens |
| --- | --- |
| `toggle hidden items` | Opens Hidden or closes it if it is open. |
| `show hidden items` | Opens Hidden once. Repeating it leaves the section open. |
| `hide hidden items` | Closes Hidden if it is open. |
| `toggle always hidden items` | Toggles Always Hidden when that section is enabled. |
| `search menu bar` | Opens an empty Search. |
| `search menu bar "clock"` | Puts the supplied text in Search. You choose whether to open a result. |
| `open Rebrab settings` | Opens Settings. |

Section commands respect the current display’s settings. If the display always shows Hidden, a script cannot toggle it. A reveal may ask for Touch ID or your password. Search text is limited to 16,384 UTF-8 bytes. Check the highlighted result before pressing Return. A result can run an automation or apply a profile.

## Find an item

```applescript
tell application "Rebrab" to list menu bar items
```

The result is JSON text returned directly to the script. For example, a menu bar with one available item could return this result.

```json
{
  "version": 1,
  "items": [
    {"id": "org.example.app:Status", "name": "Example", "section": "hidden", "bundleId": "org.example.app"}
  ]
}
```

Each item has an `id`, `name`, `section` and, when known, `bundleId`. The section is `visible`, `hidden` or `alwaysHidden`. The list follows Layout’s order and omits controls that have no action. Items behind a section lock stay out of the list even if you temporarily reveal one. Item names can contain personal information. Keep the result private.

For app icons, use `list menu bar items with application icons`. The JSON also contains an `applicationIcons` object keyed by `bundleId`. Its values are Base64-encoded PNGs of the installed apps’ icons. This command uses no screen captures and saves no files. It checks up to 128 distinct apps and includes up to 750,000 bytes of PNG data. A missing icon leaves the item in the list.

For identifiers alone, use this command. It returns an AppleScript list of text values.

```applescript
tell application "Rebrab" to list item identifiers
```

## Show or click one item

Replace `org.example.app:Status` with an exact identifier from your list. To show a concealed item for the usual interval without clicking it, run the following script.

```applescript
tell application "Rebrab" to show menu bar item "org.example.app:Status"
```

A click can open a menu or change a setting in the other app. This example requests a right click.

```applescript
tell application "Rebrab" to activate menu bar item "org.example.app:Status" using click secondary click
```

Omit `using click` for a left click. The four choices are `primary click`, `secondary click`, `option primary click` and `option secondary click`. A refused Option click never falls back to a plain click. The result is `true` if Rebrab saw a response and `false` if it delivered the click without seeing a response. An unavailable item or a failed click raises a script error. Avoid automatically retrying a click that might already have changed something.

## Profiles

Turn on Profiles in Settings → Modules. To get the saved profiles, run this command.

```applescript
tell application "Rebrab" to list menu bar profiles
```

The JSON text includes `version`, `profiles` and, if available, `activeProfileId`. Each profile has an `id`, `name` and `isActive`. Replace the sample UUID below with an `id` from that list. Applying a profile can change your saved settings and layout and run scripts you’ve already approved for profile switches.

```applescript
with timeout of 120 seconds
    tell application "Rebrab" to apply menu bar profile "B85F2E46-D134-4662-AFB9-35E1EF4AA3FB"
end timeout
```

Rebrab waits for the profile’s layout result. Check `outcome` in the JSON reply. A value of `applied` means the requested layout applied or no layout was requested. For other outcomes, check `settingsApplied` to see whether settings already changed and `retryPending` to see whether Rebrab will retry. AppleScript receives one reply. A missing or invalid UUID raises a script error.

## If a script fails

| AppleScript error | What to check |
| --- | --- |
| −1700 | Check the argument type, UUID format or click name against the dictionary. Text can’t contain a null character. |
| −1728 | Check that the item is still available, the section can toggle or the profile still exists. |
| −1743 | Check the error message for a macOS Automation denial, Rebrab’s privacy switch, Accessibility, a pending approval, a locked session or Zen Mode. |
| −1708 | Finish setup, wait for Rebrab to read the bar and verify that the target is still present. Rebrab also reports this when a command fails, including a click whose target it couldn’t verify. |

If a script times out or loses approval while it runs, check the resulting state
before trying again. The action may already have taken effect.
