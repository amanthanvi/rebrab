---
status: experimental
revised: 2026-12-15
---

# Keep the notch shell in the app and isolate each experimental module

The notch surface is a development feature. **Rebrab 1.0 and 1.1 offer no notch modules.**
Saved settings can survive a switch between development and release builds. A stored
request to enable a feature does not make it available in the current build.

## Release boundary

[NotchModuleRegistry](../../Thaw/Notch/NotchModuleRegistry.swift) lists eight modules.
Debug builds can run the experiments. Release filters the registry using each module’s
`hasLanded` flag. The optional Under the Notch page has its own availability gate.
If neither is available, omit the suite, its settings and commands, profile switches,
permission requests and shortcuts. The Widgets module observes the same availability
decision for the Now Playing report. Check build-time App Intents schemas separately.

## Package boundaries

[NotchCore](../../packages/NotchCore) owns the model, activity arbitration, geometry and
safe-mode rules. [NotchCoreUI](../../packages/NotchCore/Sources/NotchCoreUI) shares view state and environment
keys. [NotchIsland](../../packages/NotchIsland) draws the common shell and selects a display.
The app supplies existing menu bar observations through the
[control boundary](../MENUBAR_CONTROL_BOUNDARY.md). Each module has a package, with no
direct imports between modules. The app chooses which modules run.

## Conditions for enabling a module

Test startup, permission denial, switching displays and Spaces, repeated activation,
sleep, recovery after a crash and sustained idle resource use on supported hardware.
Check the signed build as well as Debug. Confirm the module stops work and removes its
activities when disabled. Review network access, diagnostic output, stored data and any
new entitlements. Give each system integration a defined failure state.

Now Playing uses the pinned MediaRemote adapter. The experimental module can fall back
to scripted players or report no player. The brightness controls must tolerate unavailable
display services and leave the system HUD usable. Confirm the adapter’s source and
license before changing its pin. See [NOTICE](../../NOTICE) and the
[development guide](../DEVELOPMENT.md) for verification.
