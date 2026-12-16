---
status: accepted
revised: 2026-12-16
---

# Run optional notch modules in the app

Rebrab 1.2 offers the notch and its floating capsule on displays without a notch.
The suite and all eight modules start off on a new installation. Rebrab 1.0 and 1.1
had no release modules. A stored switch alone cannot grant clipboard recording,
agent installation, hardware key replacement or network access.

## Release boundary

[NotchModuleRegistry](../../Thaw/Notch/NotchModuleRegistry.swift) lists eight modules.
Release filters the registry using each module’s `hasLanded` flag. Now Playing,
Audio Output, HUDs and AirPods, Weather, Calendar, Clipboard History, Shelf and Agents
are available in 1.2. The optional Under the Notch page has a separate gate. Widgets
uses the same availability decision for the Now Playing report.

An enabled module receives access for one running instance. On stop, withdraw its
activities and invalidate outstanding callbacks. A tray page or a search result must
not keep authority after that change. [Permissions](../PERMISSIONS.md#notch-suite)
lists which decisions apply to each module.

## Package boundaries

[NotchCore](../../packages/NotchCore) owns the model, activity arbitration, geometry and
safe-mode rules. [NotchCoreUI](../../packages/NotchCore/Sources/NotchCoreUI) shares view state and environment
keys. [NotchIsland](../../packages/NotchIsland) draws the common shell and selects a display.
The app supplies existing menu bar observations through the
[control boundary](../MENUBAR_CONTROL_BOUNDARY.md). Each module has a package, with no
direct imports between modules. The app chooses which modules run. Package boundaries
keep dependencies explicit. They provide no process isolation. In particular,
Clipboard History and Agents share Rebrab’s process, and a fault can affect the app.

[Clipboard History](../PERMISSIONS.md#clipboard-history) stores sealed indexes and
payloads locally. A search view owns a bounded list. Replacing the view invalidates
its identifiers. Paste checks the previous application and the system pasteboard
again at handoff. The operating system offers no atomic paste-and-restore operation.

[Agents](../PERMISSIONS.md#agents) uses a separately signed local helper for status
events. Stopping the module ends observation. Hooks remain installed until the user
removes them. The helper cannot approve a request or grant trust.

## Conditions for enabling a module

Test startup, permission denial, switching displays and Spaces, repeated activation,
sleep, recovery after a crash and sustained idle resource use on supported hardware.
Check the signed build as well as Debug. Confirm the module stops work and removes its
activities when disabled. Review network access, diagnostic output, stored data and any
new entitlements. Give each system integration a defined failure state.

Now Playing uses the pinned MediaRemote adapter. The module can fall back
to scripted players or report no player. The brightness controls must tolerate unavailable
display services and leave the system HUD usable. Confirm the adapter’s source and
license before changing its pin. See [NOTICE](../../NOTICE) and the
[development guide](../DEVELOPMENT.md) for verification.
