---
status: accepted
date: 2026-11-23
revised: 2026-12-15
---

# Use Thaw’s GPL interface and implement menu bar control in Rebrab

Rebrab starts from the GPL source of Thaw 3.0.0-alpha.15. See [NOTICE](../../NOTICE)
for the exact revision, authors and changes. Thaw’s closed PlatformRuntimeKit
(`prk-bin`) and its license exception are excluded. Its license restricts modification,
use of information obtained through reverse engineering and distribution. Rebrab
contributors must keep that component out of source, research and builds.

## 1. Foundation

Keep the existing Swift module names, package boundaries and Xcode scheme so applicable
upstream changes are easy to identify. The product, bundle IDs, app group, launch services
and user-facing documentation belong to Rebrab. Use GPL-3.0-only for the modified work
and ship the [corresponding source](../SOURCE_DISTRIBUTION.md). The release targets
macOS 27.2 and later on Apple silicon.

## 2. Boundary

Code that uses menu bar control goes through [MenuBarModel](../../packages/MenuBarModel).
Rebrab implements the mechanism in [MenuBarControl](../../packages/MenuBarControl)
and the app’s [control layer](../../Thaw/MenuBar/Control). The
[boundary document](../MENUBAR_CONTROL_BOUNDARY.md) records the implementation and its tests.
Support for a third-party settings format does not imply a dependency on that product.

## 3. Writer and recovery

Save section membership separately from the position table. Obtain a fresh observation
and validate item identities, app ownership and competing managers before changing system
preferences. An unreadable bar or an ambiguous identity can make a move unsafe. Refuse
the affected write and explain what needs to change.

Serialize writes under a shared lock. Preserve original visibility and order in a
journal shared by all Rebrab builds. The grants that authorize access belong to each
individual build. Do not discard unreadable or unfinished recovery records. Normal quit
releases the Standard assertion. Per-app changes are persistent.

**Restore Original Layout and Quit…** is an explicit request to undo Rebrab’s visibility
changes and restore the saved order. It can undo later manual drags. Check for another
manager before restoring, under the lock and again before writing. Keep unresolved changes
in the journal and report a partial restore. See [recovery](../RESET_AND_UNINSTALL.md).

## 4. Behavior

Standard hiding applies a temporary allow-list. macOS may hide system indicators and
apps outside Applications while the list is active. Per-app hiding changes the individual
app’s setting in Control Center. Both mechanisms can affect multiple icons from the same
app. Rebrab can only act on items macOS exposes and that it can identify reliably.
Hidden items can become visible during system transitions.

## 5. Permissions

Require Accessibility for normal operation. Use the system file picker to request the
specific layout file for ordering or the Control Center file for Per-app hiding. Store
the selected file grants as security-scoped bookmarks. Screen Recording is optional.
When an item picture is unavailable, prefer the app icon. See [permissions](../PERMISSIONS.md).

## 6. System interfaces and fallbacks

These details can change with macOS updates. Preserve a user-visible failure path and
test the fallback when adding a dependency on private system behavior.

| Interface or observation | Behavior when unavailable |
| --- | --- |
| MenuBarClientCore assessment mode | Explain the failure and offer Per-app hiding, which requires a separate file grant. |
| Control Center container preferences for `trackedApplications` | Keep the journal and direct the user to System Settings → Menu Bar. |
| MenuBarAgent Accessibility observations and the `TrailingItemPreferredPositions` table | Defer writes without a reliable read. Avoid guessing a press or a spotlight frame. |
| CGS display, window and Space information | Avoid speculative positioning and withhold actions that require a drawn menu bar. |
| The global `_HIHideMenuBar` preference and `AppleInterfaceMenuBarHidingChangedNotification` | Verify the result on screen and report failure when the bar does not follow. |
| Optional media and brightness integrations | Support scripted players, leave unsupported hardware keys with macOS and keep the modules off by default. See [ADR 0016](0016-build-the-notch-suite-in-process-on-a-new-island-shell.md). |
