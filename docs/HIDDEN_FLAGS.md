# Hidden diagnostic flags

These local defaults help isolate problems with Accessibility, screen capture,
Settings and item movement. For routine changes, use Settings or the
[documented automation keys](URI_SCHEMES.md#supported-settings-keys).
The flags below don’t grant permissions or approve scripts.

## Overview

The commands use the released app’s bundle identifier, `com.amanthanvi.rebrab`.
For Rebrab Dev use `com.amanthanvi.rebrab.dev`, and for Rebrab Test use
`com.amanthanvi.rebrab-test`. Quit the relevant build before changing its
defaults. Change one flag at a time and reopen that build to test it.

Read the individual key first. Save its exact value and type so you can put
them back. A missing key means the app uses its default.

```sh
defaults read com.amanthanvi.rebrab inputPauseThresholdMs
defaults read-type com.amanthanvi.rebrab inputPauseThresholdMs
```

## Available flags

| Key | Type | Default | Effect |
| --- | --- | --- | --- |
| `axMessagingTimeout` | Double | `1.0` | Timeout in seconds for Accessibility messages to individual elements. Set to `0` for the system default. A longer wait can delay responses from the whole bar. |
| `inputPauseThresholdMs` | Int | `50` | How long the keyboard and pointer must be idle before operations that wait for an input pause. |
| `useLCSSectionOrderPlanner` | Bool | `true` | Plans one move per misplaced item in automatic section ordering. Set to `NO` to test the older pairwise planner. |
| `disableNotificationCenterBridge` | Bool | `false` | Set to `YES` to leave Clock clicks and the Notification Center shortcut to macOS. They may stop opening Notification Center while items are hidden. |
| `CaptureViaXPCService` | Bool | `true` | Uses a separate capture service for item pictures. Set to `NO` to test capture inside Rebrab. |
| `AXEnumerationViaSubprocess` | Bool | `true` | Uses the Accessibility helper to read menu bar items. Set to `NO` to test reads inside Rebrab. |
| `SettingsInOwnProcess` | Bool | `true` | Runs Settings in a separate process that exits when the window closes. Set to `NO` to test Settings in the main app. |

### Examples

To test whether movement starts too soon after input, widen the pause to 150 ms.

```sh
defaults write com.amanthanvi.rebrab inputPauseThresholdMs -int 150
```

If the key was previously absent, quit Rebrab and remove just that key after
the test. If it already had a value, restore it with `defaults write` and its
original type instead.

```sh
defaults delete com.amanthanvi.rebrab inputPauseThresholdMs
```

For a problem that occurs only in Settings, compare the same operation in
the main app. For instance, try searching Settings for “Open Files” and opening
the result. Some panes, including Notch, already run in the main app.

```sh
defaults write com.amanthanvi.rebrab SettingsInOwnProcess -bool NO
```

Restore this key in the same way after testing. Avoid deleting the whole
defaults domain. That would remove unrelated preferences and approvals.

Debug builds also take testing launch arguments, listed in
[AGENTS.md](../AGENTS.md#the-live-menu-bar). Release builds ignore them. Keep
real item names and private search text out of launch arguments.

## Notes for contributors

Register static diagnostic keys in [Defaults.Key](../Thaw/System/Defaults+Key.swift).
Keep the spelling and case of existing raw values. Document the default, test
one change at a time and include how to undo it. Keep launch-only test options
separate from persistent defaults.
