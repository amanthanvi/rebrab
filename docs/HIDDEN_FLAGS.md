# Hidden diagnostic flags

Rebrab reads a few switches from its defaults that aren't in Settings. They are escape hatches for
diagnosing problems on setups the default behavior doesn't handle well. Most people never need
them.

Each one is an ordinary case of `Defaults.Key` in `Thaw/System/Defaults+Key.swift`, stored in the same
defaults domain as every other setting.

## Overview

The commands below use the released app's bundle identifier, `com.amanthanvi.rebrab`. For Rebrab
Dev use `com.amanthanvi.rebrab.dev`, and for Rebrab Test `com.amanthanvi.rebrab-test`.
Quit the relevant build first, change one flag at a time and reopen it to test.
Record any existing value so you can restore it later.

## Available flags

| Key | Type | Default | Effect |
|---|---|---|---|
| `axMessagingTimeout` | Double | `1.0` | Seconds an accessibility message may block before it fails. `0` restores the system default of six seconds. |
| `inputPauseThresholdMs` | Int | `50` | How long operations that wait for an input pause require the keyboard and pointer to be idle, in milliseconds. This does not grant layout access. |
| `useLCSSectionOrderPlanner` | Bool | `true` | Plans automatic section-order passes one move per misplaced item. Set to `NO` for the older pairwise walk. |
| `disableNotificationCenterBridge` | Bool | `false` | Turns off the bridge that lets a Clock click or the system shortcut open Notification Center while items are hidden. Those clicks then go to macOS untouched, and don't open it until the hidden items are shown. Set this only if Clock clicks misbehave. |
| `CaptureViaXPCService` | Bool | `true` | Takes pictures of menu bar items in Rebrab's capture service instead of the app itself, so a leak in the system's capture calls stays in a helper that ends. Set to `NO` to capture in the app. |
| `AXEnumerationViaSubprocess` | Bool | `true` | Reads the menu bar's items through Rebrab's accessibility helper instead of the app itself. Set to `NO` to read them in the app. |
| `SettingsInOwnProcess` | Bool | `true` | Runs Settings in a process of its own, so its memory goes away when the window closes. Set to `NO` to run Settings in the app. |

### Examples

```bash
# Widen the input pause to 150 ms.
defaults write com.amanthanvi.rebrab inputPauseThresholdMs -int 150

# Leave Clock clicks to macOS while items are hidden.
defaults write com.amanthanvi.rebrab disableNotificationCenterBridge -bool YES

# Run Settings inside the app.
defaults write com.amanthanvi.rebrab SettingsInOwnProcess -bool NO
```

If the key was previously unset, remove it to restore the default.

```bash
defaults delete com.amanthanvi.rebrab inputPauseThresholdMs
```

## Debug-only launch arguments

Debug builds read these launch arguments for checking the notch. Release builds ignore them.
[AGENTS.md](../AGENTS.md#the-live-menu-bar) lists other arguments for checking the live menu bar.

| Argument | Effect |
|---|---|
| `-RebrabNotchPreviewOnStart <module>` | Once that module starts, the Island shows its live activity's hover preview (NS-SURF-018) with no pointer. Pair it with `-RebrabNotchDemoActivity <module>` so there is an activity to preview. |
| `-RebrabNotchTourOnStart YES` | Once the suite starts, the notch tour (NS-SURF-017) waits for its usual conditions and starts, even if it was seen, so its callouts can be checked by AX. Only the first start of a launch. |
| `-RebrabNowPlayingFixture playing\|paused\|alternating\|rotating` | Now Playing starts on a fixture track with no player, adapter, audio or MediaRemote traffic, to check the ear and the visualizer (NS-MEDIA-007) and to measure them. `alternating` plays during even wall-clock minutes and pauses during odd ones. `rotating` plays and changes the title every two seconds. |

## Notes for contributors

- **Register every flag in `Defaults.Key`.** Every static (non-computed-key) defaults flag is a
  case of `Defaults.Key`, with a raw value identical to any string literal used to read it before.
  A raw `UserDefaults.standard` read with a string literal in new code shouldn't pass review.
- **These are hidden on purpose.** They are diagnostics, not settings. Don't add Settings UI for
  them without a separate decision to.
