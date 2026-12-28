# Rebrab architecture

A map of Rebrab's main parts and where they trust each other. Rebrab is forked
from Thaw 3.0.0-alpha.15 and keeps upstream folder, target and module names
such as `Thaw/`, `ThawUI`, `MenuBarModel` and the `Thaw` scheme so fixes can
be cherry-picked.

Rebrab is a native macOS menu bar manager written in Swift
with AppKit and SwiftUI. It hides and shows menu bar items, finds them from the
keyboard, switches layouts with profiles and changes how the menu bar looks.
The optional notch suite runs eight modules in the host. Its master switch and each
module start off. On a screen without a notch, the Island can draw a floating capsule.

## Goals

- Keep the menu bar usable by hiding items and bringing them back on demand,
  without ever losing an item.
- Work on the Mac without accounts, telemetry or a tracking server.
- Refuse gated `rebrab://` requests unless the sender has the required approval.
- Support macOS 27.2 and later on Apple silicon (ADR 0014).

## How the code is organized

Views call managers, which use planners, adapters and backend clients.

```text
SwiftUI / AppKit views
  → managers owned by AppState
      ├─ pure planners and models (MenuBarModel, ThawLayout, app-local rules)
      └─ backend adapters and service clients
          → the menu bar mechanism, helper processes, macOS
```

The arrows show who calls whom. Managers gather observations, ask the pure
code for decisions, and apply those decisions through adapters. Pure planners
must not call the adapters or read app state.

- Views generally read state straight from `@Observable` managers. There is
  no required view-model layer.
- `AppState` creates the long-lived managers (`MenuBarManager`,
  `MenuBarItemManager`, `ProfileManager`, `HIDEventManager` and others) and
  hands them to the rest of the app. Because almost everything reaches through
  it, new types should take the dependencies they need instead.
- Decisions, such as which section an item belongs in or what order to write,
  live in pure functions in `MenuBarModel`, `ThawLayout` and app-local rule
  types, so they can be tested without a live menu bar.
- Protocols such as `MenuBarBackend` live in `MenuBarModel`.
  `Thaw/MenuBar/Backends` selects implementations and wraps operations such as
  position-store writes. Rebrab's implementations are in `Thaw/MenuBar/Control`:
  the section controller, the section policy, the planner and the position store,
  over `packages/MenuBarControl`; see
  [Menu bar control boundary](MENUBAR_CONTROL_BOUNDARY.md).

A few types still combine too many responsibilities.
[Coding standards](CODING_STANDARDS.md#where-new-code-goes) lists them and says
where new code goes instead.

## Repository layout

| Path | What it holds | Package dependencies |
| --- | --- | --- |
| `Thaw/` | The app: menu bar logic, settings, panels, input, permissions | Local and external packages |
| `packages/MenuBarModel/` | Menu bar items, sections, identity, move planning and the backend protocols | Nothing |
| `packages/MenuBarControl/` | macOS 27 menu bar control: Standard and Per-app hiding, order table writes, file grants and the recovery journal | Nothing |
| `packages/ThawLayout/` | The layout solver: saved section order, where new items go | `MenuBarModel` |
| `packages/ThawCapture/` | Item image capture with ScreenCaptureKit, and the client for the capture service | `MenuBarModel`, `ThawConcurrency` |
| `packages/ThawConcurrency/` | Timeouts and one-shot continuations | Nothing |
| `packages/ThawAX/` | Accessibility reading: `ThawAXCore`, `ThawAXClient` and the `ThawAXHelper` process | No other package; client and helper use `ThawAXCore` |
| `packages/ThawExtras/` | `ThawExtraHelper`, stand-ins for Apple items Rebrab hides (Focus, AirDrop and others) | Nothing |
| `packages/NotchCore/` | The notch suite's pure core: activities, the arbiter, the activity store, the Island's geometry and state machine, safe-mode rules, and the `NotchModule` interface ([ADR 0016](adr/0016-build-the-notch-suite-in-process-on-a-new-island-shell.md)) | Nothing |
| `packages/NotchIsland/` | The Island shell: the notch-rect tracking window, the panel that is ordered out while nothing shows, the ears beside the notch, and the Floating Capsule on displays without one | `NotchCore`, ThawUI |
| `packages/Notch<Name>/` | One notch module each: NowPlaying (with the MediaRemoteAdapter framework source), Audio, Weather, Calendar, Clipboard, Shelf, Agents (with `rebrab-agent-hook`). Modules never import one another or the app | `NotchCore`, ThawUI |
| `packages/ThawModuleKit/` | Shared IPC, signature checks and data types for optional module apps | Nothing |
| `packages/ThawTriggers/` | The optional Triggers app and its condition engine | `ThawModuleKit`, ThawUI |
| `packages/ThawWidgets/` | The optional Widgets app and `WidgetsCore` | `MenuBarModel`, `ThawModuleKit`, ThawUI |
| `packages/ThawAutomation/` | The optional Scripts app | `ThawModuleKit`, `ThawConcurrency`, swift-subprocess |
| `targets/ThawControls/` | Control Center controls that show hidden items or toggle Zen Mode | |
| `packages/ThawCtl/` | The `rebrabctl` command-line tool and ThawCtl companion app for `rebrab://` requests | |
| `targets/MenuBarCaptureService/` | The XPC service that hosts capture | `ThawCapture` |
| `ThawTests/` | App-level Swift Testing tests; packages also have their own test targets | App and library modules |
| `packages/Fuzzing/` | libFuzzer targets for the `rebrab://` settings parser and `NowPlayingReport` | |
| `scripts/` | Lint, coverage and release helpers used by CI | |
| `docs/` | User and developer documentation | |
| `.github/` | CI, release, issue and pull request templates | |

The table lists package dependencies, not Apple frameworks or every Xcode
target relationship. `Package.swift` files and the Xcode project are the source
of truth for the build graph.

Local packages do not depend on the app. `ThawLayout` and `ThawCapture` depend
on other local packages. The controls, settings pages and onboarding pieces shared
with Floe come from [ThawUI](https://github.com/thaw-app/ThawUI), pinned to a tag.
Rebrab draws its own pill rows, `TogglePills` in `Thaw/UI/ThawUI/TogglePills.swift`, instead of ThawUI's
`ThawTogglePills`: in a grouped Form, as Settings draws its rows, VoiceOver and other accessibility clients
can't press that one's pills (#356). A SwiftLint rule (`no_thaw_toggle_pills`) keeps it out. Before a ThawUI
bump brings it back, check its pills against `TogglePillsAccessibilityTests`.
Keep app state out of packages. `ThawAX` and `ThawExtras` have no external
package dependencies. Helper packaging and library search paths matter:
`ThawAX` declares a static core product and an Xcode helper rpath in its
[manifest](../packages/ThawAX/Package.swift).

Outside packages are declared with Swift Package Manager and locked in
`Thaw.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`:
ThawUI, swift-algorithms, swift-async-algorithms and swift-subprocess.
The lockfile also pins the transitive dependencies CompactSlider (from ThawUI),
swift-collections, swift-numerics and swift-system.

### Inside `Thaw/`

| Folder | What it holds |
| --- | --- |
| `App/` | `AppDelegate`, `AppState`, App Intents, single-instance and quit handling |
| `Items/` | The item manager: reading, caching, moving, grouping, spacing and saving items |
| `MenuBar/` | Sections, the control items, appearance and backdrop, and the backends |
| `Environment/` | Reacting to display, Space and arrangement changes |
| `Input/` | Mouse and keyboard events, and hotkeys |
| `Modules/` | Launching and talking to optional module apps, Space reports and the Now Playing file |
| `Panels/` | Search, the Rebrab Bar, the Layout editor, the swap bar and other floating panels |
| `Settings/` | The settings model, profiles, the panes and settings search |
| `System/` | Permissions, updates, `rebrab://` handling, script hooks and other system glue |
| `RecordingWatch/` | Noticing when the camera, microphone or screen recording is in use |
| `Notch/` | The notch suite's glue: the switch, the settings page, the module registry, safe mode, the extension-point hosts, the display choice, the settled menu frame the left ear and the capsule read, and the right ear's reservation that overflow keys off (MB-OVF-010) |
| `Onboarding/`, `UI/`, `Utilities/` | The first-run walkthrough, shared views and helpers |

### Where to start a change

| Concern | Entry points |
| --- | --- |
| Startup and subsystem lifetime | [`AppDelegate`](../Thaw/App/AppDelegate.swift), [`AppState`](../Thaw/App/AppState.swift) |
| Item inventory and cache | [`Items/Manager`](../Thaw/Items/Manager), [`Items/Model`](../Thaw/Items/Model) |
| Search, Layout filtering and Settings search | [`SearchQuery`](../Thaw/Utilities/SearchQuery.swift) ranks prepared fields. [`MenuBarSearchInventory`](../Thaw/Panels/Search/MenuBarSearchInventory.swift) lasts one showing, [`LayoutItemSearch`](../Thaw/Panels/LayoutDashboard/LayoutItemList.swift) belongs to one pane and [`SearchModel`](../Thaw/Settings/Search/SearchModel.swift) shares a fixed Settings index across windows. |
| Saved order and move planning | [`ThawLayout`](../packages/ThawLayout/Sources/ThawLayout), [`LayoutMoveSequencePlanner`](../packages/MenuBarModel/Sources/MenuBarModel/LayoutMoveSequencePlanner.swift) |
| Layout writes and automatic repair | [`RepairOrchestrator`](../Thaw/Items/Manager/RepairOrchestrator.swift), [`MenuBarPositionStoreProvider`](../Thaw/MenuBar/Backends/MenuBarPositionStoreProvider.swift) |
| Hide, reveal and section policy | [`MenuBarManager`](../Thaw/MenuBar/MenuBarManager.swift), the section controller behind [`MenuBarSectionControlling`](../packages/MenuBarModel/Sources/MenuBarModel/MenuBarSectionControlling.swift) (`RebrabSectionController` in [`Thaw/MenuBar/Control`](../Thaw/MenuBar/Control), over `packages/MenuBarControl`; see [Menu bar control boundary](MENUBAR_CONTROL_BOUNDARY.md)) |
| Item images | [`Items/Capture`](../Thaw/Items/Capture), [`ThawCapture`](../packages/ThawCapture), [`MenuBarCaptureService`](../targets/MenuBarCaptureService) |
| Display and Space changes | [`Environment`](../Thaw/Environment) |
| Settings and profiles | [`Settings/Models`](../Thaw/Settings/Models), [`Defaults`](../Thaw/System/Defaults.swift) (`Defaults+Key.swift` names every setting; each `Defaults+<Area>.swift` holds that area's default values and registration) |
| Automation and sender authorization | [`SettingsURIParser`](../Thaw/System/SettingsURIParser.swift), [`SettingsURIHandler`](../Thaw/System/SettingsURIHandler.swift), [`SettingsURISender`](../Thaw/System/SettingsURISender.swift) |

## Runtime components

The helpers below run in
separate processes; being shipped inside the app bundle does not make them
in-process services.

| Component | Connection to the app | Responsibility |
| --- | --- | --- |
| `ThawAXHelper` | Standard input/output pipes through `ThawAXClient` | Accessibility observations |
| `MenuBarCaptureService` | XPC | Image capture in a recyclable process |
| `ThawExtraHelper` | Launched as separate stand-in apps | Apple-item replacements with separate owning bundles |
| Settings child process | Standard input/output pipes | On by default (`SettingsInOwnProcess`); exits when its last window closes |
| `ThawControls` | Darwin notifications for commands, App Group snapshot for state | Control Center controls |
| `ThawCtl` (`rebrabctl`) | `rebrab://` URLs | Command-line entry into app automation |
| Optional module apps (`Scripts`, `Triggers`, `Widgets`) | Per-host `AF_UNIX` socket (`LOCAL_PEERTOKEN` + `AnchoredTeam`) for host push events; `rebrab://` for module-to-host commands | Bundled in `Contents/Library/Modules/`; verified team-signed before launch and on connect |

### Startup and ownership

`AppDelegate` owns `AppState`. The normal menu bar stack starts only after the
required permissions are available. `AppState.bootstrapTask` is a shared lazy
task, so callers wait for the same setup rather than starting it twice.
Settings and display state start before the menu bar stack, the item manager
starts before image capture, and observers are installed after setup.

Keep this ordering when changing startup. Creating a manager must not assume
that permission checks have passed or that its sibling managers are ready.
The reduced-permission mode and the optional settings child process have
separate startup paths; don't start the full menu bar stack in either just to
obtain a dependency.

### How Rebrab works with macOS 27's menu bar

On macOS 27, Apple's MenuBarAgent draws the menu bar. Items have no windows
of their own to move.

- **Hiding.** Rebrab uses its `MenuBarControl` mechanism (ADR 0014). Standard
  hiding uses `MBAssessmentModeAssertion` to hide apps outside an allow list.
  macOS hides all items from an app together. Per-app hiding uses the app
  switches in System Settings. See [Frequent issues](../FREQUENT_ISSUES.md#known-macos-27-limitations)
  for each method's limits.
- **Order.** macOS keeps the menu bar's order in one file. Menu Bar Layout Access
  lets the user pick that file so Rebrab can write positions without moving the
  pointer. The move path reports failure if the write cannot place an item.
  It does not try a synthetic Command-drag.
- Reading: `ThawAXHelper` reads the menu bar through Accessibility in its
  own process and answers the app over a pipe. MenuBarAgent's own window lists
  every visible item with the process that owns it (`MenuBarAgentWindow.swift`
  in `ThawAXCore`).
- Stand-ins: macOS hides by the bundle that owns an item, so each
  replacement for an Apple item comes from its own small app built from
  `ThawExtraHelper`.

### Layout writes

The position table is shared system state, not an ordinary app preference.
App code uses [`MenuBarPositionStoreProvider`](../Thaw/MenuBar/Backends/MenuBarPositionStoreProvider.swift),
which exposes a `PermittedPositionStore`. Its write methods require a
[`StoreWritePermit`](../Thaw/MenuBar/Backends/StoreWritePermit.swift).

- Repair work obtains a `.repairLane` permit from a `RepairLane` write hold.
  An item move obtains a `.moveMutation` permit while holding both a write hold
  and the move semaphore. These are the two ways into the permitted
  position-store interface. The mechanism also has its own recovery writers.
- Manual arrangement selects `ReadOnlyPositionStore`. Explicit Layout edits
  use the scoped `forLayoutEdit` path; automatic repair must remain read-only.
- A permit records admission to a write path. It does not prove that an old
  plan is still valid after waiting. Callers must honor cancellation and the
  orchestrator's generation and interruption checks.

These rules prevent automatic repair from undoing a person's newer edit or
bypassing their choice of Manual arrangement. SwiftLint's
`store_write_needs_permit` rule checks direct store access outside the allowed
boundary.

### Capture: `MenuBarCaptureService`

An XPC helper produces the images Rebrab draws for menu bar items. Its bundle
identifier is `com.amanthanvi.rebrab.MenuBarCaptureService` for Release,
`com.amanthanvi.rebrab.dev.MenuBarCaptureService` for signed Debug, and
`com.amanthanvi.rebrab-test.MenuBarCaptureService` for unsigned builds.
It hosts the ScreenCaptureKit capture core from `ThawCapture`, so a leak in
SkyLight, which loses a dictionary on every call, grows
in the helper instead of the app. The app sends a typed
`CaptureServiceRequest` (window IDs, a display's menu bar hosting window or
strip, or an owner's bar window) and gets back a `CaptureServiceReply` with one
frame or a failure. The helper exits after 1,800 successful captures or when
the last client session closes, and a watchdog exits it when one capture
outlives its budget; XPC relaunches it on the next call. The dictionary leak is
separate from the Core Animation fence-port leak tracked as issue #933.

Backdrop composites also run in this helper, even when the legacy
`CaptureViaXPCService` flag is off. They borrow a one-shot capture ticket so
closing the panels does not stop the menu-bar backdrop. The helper rechecks
window levels and bounds: ordinary windows are admitted only within a display's
menu-bar strip, while larger captures admit only desktop-level windows. Failed
backdrop requests return no image, never an in-process SkyLight fallback.

## External interfaces

| Interface | Direction | Notes |
| --- | --- | --- |
| `rebrab://` URL scheme | Inbound | Automation and deep links. Rebrab checks the sending code's identity for gated routes. External senders need a separate Menu Bar Access approval to read or press other apps' items. See [URI schemes](URI_SCHEMES.md) |
| What’s New | Local | Reads the installed version’s notes from the bundled changelog. See [Network access](NETWORK.md) |
| Accessibility and Screen Recording | System | Accessibility is required to move items; Screen Recording is optional and used for captures |
| Menu Bar Layout Access | System | The one file where macOS 27 keeps the menu bar's order, picked by the user |
| [AppleScript](APPLESCRIPT.md) and [Shortcuts](SHORTCUTS.md) | Inbound | The host resolves current items, checks authorization and rechecks reveal locks before acting. |
| Translations | Local | Release checks cover six translated languages in the app, Controls, modules and extras. |
| GitHub Releases | Distribution | The app can check for new releases, verify a selected disk and hand it to Finder for manual installation. |
| [Network requests](NETWORK.md) | Outbound | Widgets, Weather and optional album art use separate grants. The artwork client further restricts the player, endpoints and redirections. |

## Data and persistence

- Settings use `UserDefaults`. Profiles and backup snapshots use Application Support. [Settings transfer and folder sync](FILE_LOCATIONS.md) carry approved subsets. Preserve `Defaults.Key` raw values and encoded fields for compatibility.
- The system position table and Control Center's app visibility preferences are separate from Rebrab's own settings. Access to one file does not grant access to the other.
- Diagnostic logs are local files. Release builds follow the saved logging setting; Debug builds enable logging during bootstrap. Rebrab never uploads them.
- Rebrab has no server of its own and no user accounts.

## Build and release

- Use Xcode to edit the project. `scripts/devrun.sh` builds, installs and launches Rebrab Dev from `/Applications`. It also stops an existing Rebrab Dev. Follow the live menu bar rules in [Development](DEVELOPMENT.md#build).
- `.github/workflows/ci.yml` runs the SwiftLint, build identity and string catalog checks, app unit tests and package tests, except for changes to documents and `site/` alone. `.github/workflows/license.yml` runs the license, website, notices, release tool and vendored MediaRemote adapter pin checks on every change.
- [Release packaging](RELEASING.md) produces a Developer ID-signed, notarized disk image and source archives. Automatic checks are opt-in. Installation requires the user to replace the app.
- The source of record is [amanthanvi/rebrab](https://github.com/amanthanvi/rebrab).

## Related documents

- [Agent workflow](../AGENTS.md) covers project rules and the live menu bar lock.
- [Coding standards](CODING_STANDARDS.md) covers code, tests and writing.
- [Development](DEVELOPMENT.md) has build and test commands.
- [Assurance case](ASSURANCE_CASE.md) covers the threat model and security argument.
- [URI schemes](URI_SCHEMES.md) lists the `rebrab://` links.
