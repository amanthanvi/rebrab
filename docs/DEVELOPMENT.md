# Developing Rebrab

Start with [Contributing](../CONTRIBUTING.md) and the [coding standards](CODING_STANDARDS.md).
Rebrab is forked from Thaw 3.0.0-alpha.15. It keeps the `Thaw/` folder, `Thaw.xcodeproj`,
the `Thaw` scheme and upstream module names so fixes can be cherry-picked.

## Requirements

- Apple silicon Mac running macOS 27.2 or later.
- Xcode 27.2 or later, selected in **Xcode → Settings → Locations → Command Line Tools**.
- Git, Python 3 and the pinned SwiftLint version installed below. The first build needs network
  access to resolve Swift packages.

## Setup

Clone the repository in your home directory and run the remaining commands from the
checkout root. SwiftLint 0.65.1 can miss the existing baseline in a macOS temporary
directory, including `/tmp` and `/private/var`. If you’re working on a fork, substitute
its URL.

```sh
git clone https://github.com/amanthanvi/rebrab-macos.git
cd rebrab-macos
sh scripts/install-swiftlint.sh
```

The installer puts the version pinned in `.swiftlint-version` in `~/.local/bin`, where the
Xcode lint phase looks for it. For formatting, run `sh scripts/install-swiftformat.sh` to
install the version in `.swiftformat-version`. For changes to GitHub Actions workflows,
`brew install actionlint` provides a local checker.

## Build

To compile without installing or launching anything, use the test identity. This needs no
Apple developer account. The result is `.build/xcode-derived/Build/Products/Debug/Rebrab Test.app`.

```sh
xcodebuild -scmProvider system -packageAuthorizationProvider netrc \
  -project Thaw.xcodeproj -scheme Thaw -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/xcode-derived \
  -onlyUsePackageVersionsFromResolvedFile \
  CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO build
```

Keep both provider options on every `xcodebuild` command to avoid credential prompts.
Use one build at a time per derived data directory. If you share one across worktrees, use
that same path throughout this guide. Open `Thaw.xcodeproj` to edit the app in Xcode.

### Run on your Mac

**Launching Rebrab Dev can change your real menu bar.** Quit other menu bar managers,
including Rebrab and previous development copies, before running the script. Follow the
[live menu bar rules](../AGENTS.md#the-live-menu-bar) on a shared machine. Rebrab Dev has
separate settings and permissions, but it shares [profiles and the recovery journal](FILE_LOCATIONS.md)
with the release app. Export any profiles you want to keep before testing.

```sh
./scripts/devrun.sh --ad-hoc
```

This builds the Release configuration, installs or replaces `/Applications/Rebrab Dev.app`
and launches it. Add `--debug` for a Debug configuration with development features.
Running from Applications keeps the app’s own icon visible during Standard hiding.

A local signature can require granting permissions again after a rebuild. Features that
verify a signing team, including the Scripts, Triggers and Widgets modules, need a
team-signed build. Maintainers with the project’s signing setup can omit `--ad-hoc`.

## Xcode previews

Open `Thaw.xcodeproj`, select the `Thaw` scheme with the Debug configuration, and open a file containing `#Preview`. Show Xcode's Canvas and resume the preview. Use the canvas appearance controls to check both light and dark mode. A preview builds the view without installing or launching Rebrab Dev through `devrun.sh`.

### Views to start with

The rows in [Visibility](../Thaw/Settings/SettingsPanes/Visibility) can render without a live menu bar:

- `VisibilityTimingRows.swift`: hover delay, name delay, timed rehide delay and the swap-on-click switch.
- `RecordingAlertRows.swift`: recording-alert controls. Its screen picker reads the connected display names, but does not start recording detection or display an alert.

These previews use their own `VisibilitySettings` model and the `com.amanthanvi.rebrab.visibility-previews` preferences suite, which is cleared when a new preview model is created. Sliders and toggles can be tried without changing the app's saved settings. The model is not set up to receive app events, and no menu bar managers are started.

### Adding a preview

Keep the preview and its helpers inside `#if DEBUG`. Preview macros participate in compilation; the guard keeps preview code and fixtures out of Release builds.

A fresh settings model is not enough to isolate a preview: its property setters still write through `Defaults`. Redirect that store to a dedicated preview suite before creating or editing the model. If the view uses `@AppStorage`, also supply that suite with `.defaultAppStorage(store)`.

For example, a standalone preview for the hover-delay row is:

```swift
#if DEBUG
    #Preview("Hover delay") {
        let domain = "com.amanthanvi.rebrab.hover-preview"
        guard let store = UserDefaults(suiteName: domain) else {
            preconditionFailure("Could not create the preview preferences")
        }
        store.removePersistentDomain(forName: domain)
        Defaults.store = store
        let settings = VisibilitySettings()
        settings.showOnHover = true
        return ThawForm {
            ThawSection {
                HoverDelayRow(settings: settings)
            }
        }
        .defaultAppStorage(store)
        .frame(width: 680, height: 300)
    }
#endif
```

`Defaults.store` is process-wide. Change it only in a preview host or an isolated test, never as part of the running app's UI. The Visibility previews share the setup in their folder rather than repeating it for each row.

### Views that need more isolation

[AppDelegate](../Thaw/App/AppDelegate.swift) skips normal setup when Xcode sets `XCODE_RUNNING_FOR_PREVIEWS` or `XCODE_RUNNING_FOR_PLAYGROUNDS`. That protects the app startup path; a view's own tasks, managers and button actions can still have side effects.

A view that reads `@Environment(AppState.self)` needs that environment supplied explicitly. For example, `GeneralSettingsPane` includes login and icon rows that read it; constructing `GeneralSettings` alone does not supply it. Keep any preview AppState unstarted and inspect the view's tasks and actions before enabling interaction. Do not call `launch`, manager `performSetup` methods, real layout writes or `rebrab://` actions merely to make a preview work. Use sample data and disabled or substituted actions for those dependencies.

Layout and Simple Mode preload captures from the live bar, so their pages need more isolation than a settings model and an environment value. Use the existing [offscreen settings tests](../ThawTests/Settings/SettingsPanes/SettingsPaneRenderTests.swift) as a guide to which pages can be rendered without starting the app. Live opening, hiding and item moves still need manual validation under the [live menu bar rules](../AGENTS.md#the-live-menu-bar).

## Code style

[Coding standards](CODING_STANDARDS.md) covers how code is written here. Configuration lives in [`.swiftlint.yml`](../.swiftlint.yml) and [`.swiftformat`](../.swiftformat).

```sh
sh scripts/format.sh
sh scripts/lint.sh --strict
```

## Strings

Every string the app shows needs a key in [`Thaw/Resources/Localizable.xcstrings`](../Thaw/Resources/Localizable.xcstrings). Xcode adds keys only when it builds in the IDE, so a command-line build leaves new strings out. Don't add rows by hand.

Two checks, one quick and one exact:

```sh
sh scripts/check-string-catalog.sh
python3 scripts/string-catalog.py check-build .build/xcode-derived
```

The first names each `String(localized:)`, `Text`, `Button` or other SwiftUI literal in `Thaw/` that has no key, with its file and line. It reads the sources without types, so it can't see a literal passed to one of our own `LocalizedStringKey`, `String.LocalizationValue` or `LocalizedStringResource` parameters, or to a stock API behind a conditional, and it can't tell `%@` from `%lld`. Use it as the quick pre-check while you edit.

The second reads the compiler's own `.stringsdata` from a build's derived data folder, which knows the type of every literal and the real specifiers, and names (with file and line) each key the catalog lacks. It needs the build to be of this checkout and up to date, and says so when it isn't. Run it after any build of a change that adds or edits a string; a clean first check isn't proof. When both Debug and Release are current, it checks their combined keys. It covers `Thaw/` against `Thaw/Resources/Localizable.xcstrings` and `targets/ThawControls` against that extension's own catalog, which is edited by hand (`sync` and the first check read only `Thaw/`). Entries in a table with no catalog (the App Shortcuts phrases) are listed as a note, not checked. To add the missing keys, build this checkout, then sync from that build's derived data folder (the build's `-derivedDataPath`, or Xcode's `Thaw-…` folder in DerivedData) before another build replaces it. If other checkouts share the folder, do both in one build-lock hold.

```sh
python3 scripts/string-catalog.py sync .build/xcode-derived
```

The sync adds only keys the catalog lacks, as an IDE build would, and never marks a key stale or changes an existing entry. A key it doesn't see in `Thaw/` may still be used by a package or by a computed name. If any existing entry would change, it stops and says how to undo it. Writing the catalog sorts it, so the text diff can be larger than the rows added.

If the catalog conflicts with `main`, preserve any translations and hand-written edits first.
For generated keys, start from the current main catalog, rebuild your branch and run the sync
and both checks again.

## Tests

Use Swift Testing (`@Test` and `#expect`), not XCTest. Tests live in `ThawTests` and package test targets.

Every `@MainActor` test shares one main actor, and the tests run inside the app, so work one test does there delays all the rest, and a wait with a deadline counts that delay. Keep the main actor free in tests:

- Ask `Data.hasInk` whether a bitmap has anything drawn, and `Data.inkedByteCount` how much, never `contains { $0 != 0 }` or `count(where:)`. The test target is main-actor by default, so that closure checks the actor for every byte, and a few tests polling blank frames kept the whole run from drawing them (CI saw 12 to 45 second stalls).
- Poll with `await Task.sleep`, not a blocking wait, and back off rather than polling every few milliseconds.
- Count only what your own test wrote when other suites can post the same notification; carry the folder or object in the notification.

A test that reads or writes groups, folders or retained snapshots uses `.scratchDefaults`, which also gives each test a set-aside folder of its own and removes it afterwards (`SetAsideCopy.directoryOverride`). Under a test run, a set-aside copy goes only to a folder the test names. With none named, no copy is made, and the store it was for is left as it is: Set Aside fails, and the section controller saves no snapshots and prunes nothing. That covers a test host's own startup too.

Run hosted tests with signing disabled, the preview flag set and parallel testing off.
This Debug command starts a test host without normal menu bar setup or onboarding.

```sh
TEST_RUNNER_XCODE_RUNNING_FOR_PREVIEWS=1 xcodebuild test -scmProvider system -packageAuthorizationProvider netrc \
  -project Thaw.xcodeproj -scheme Thaw -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/xcode-derived \
  -onlyUsePackageVersionsFromResolvedFile -parallel-testing-enabled NO \
  CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO
```

`CODE_SIGNING_ALLOWED=NO` also changes what is built. The project derives the app's identity from it: signed builds keep `com.amanthanvi.rebrab.dev` (Debug) and `com.amanthanvi.rebrab` (Release), and every `CODE_SIGNING_ALLOWED=NO` build, whatever its configuration, becomes `com.amanthanvi.rebrab-test` named "Rebrab Test" that handles `rebrab-test://`. The build settings `THAW_BUNDLE_ID_SUFFIX`, `THAW_PRODUCT_NAME_SUFFIX` and `REBRAB_URL_SCHEME` pick `-test`, ` Test` and `rebrab-test` from the flag, which must be exactly `YES` or `NO`: the first build phase of the Thaw target fails on anything else, and `scripts/check-build-identity.sh` (run by CI) asserts the bundle ID, name, scheme and app group of every target for Debug and Release, signed and unsigned. The helpers, modules, capture service, controls extension, app group and log subsystem derive from the bundle identifier, and the single-instance lock file is the test build's own (`Thaw.test.instance.lock`). The identifier sits beside the `com.amanthanvi.rebrab.` namespace, not in it, so a signed app that predates the rule doesn't take a test host for another copy. Such a build never writes a TCC record for a signed app's identifier, never trips its "Already Running" alert, logs under its own subsystem and never receives `rebrab://` links.

Tests run without the flag (⌘U, or `xcodebuild test` without it) host in the signed `.dev` app and share its TCC records, instance check and log subsystem, so always pass it. `scripts/devrun.sh` is the one sanctioned override of `THAW_BUNDLE_ID_SUFFIX`; its `--ad-hoc` mode builds `com.amanthanvi.rebrab.dev` without the Developer ID signature and still shares `.dev`'s TCC records.

Control Center sends Darwin commands under `<app bundle identifier>.control.*`. The extension derives that app identifier from its own bundle identifier by dropping `.ThawControls`.

Still shared on purpose between every build, signed or not:
- the mechanism lock and journal under `~/Library/Application Support/Rebrab`, which keep every writer of the real system containers apart, and the profile folder there;
- the control state key and the app-group fallback in `ControlCommandNames.swift` and `ControlStatePublisher.swift`;
- the Focus helper's subsystem and client identifier (`com.amanthanvi.rebrab.extra.focus`);
- the Focus Filter distributed notification names, the `CFBundleURLName` label and the file log folder `~/Library/Logs/Rebrab` (a test host logs to a temporary folder instead).

Set `TEST_RUNNER_XCODE_RUNNING_FOR_PREVIEWS=1` for a Debug test run while another task or
person has the live menu bar. In Debug, `AppDelegate.applicationDidFinishLaunching` skips
normal launch setup, onboarding and permission watching in every hosted test, including
drawing tests. The flag also skips `.requiresDrawing` and `.requiresAppSetup` tests.
A Release test run does the full setup and needs the menu bar session lock.

The same flag keeps a hosted test's status items off the Mac's menu bar. A test that builds a control item, a spacer, a group folder or the Reduced Mode item gets a real `NSStatusItem`, but in a bar of the app's own ([OwnStatusBar](../Thaw/System/OwnStatusBar.swift)). MenuBarAgent still hosts the item as a scene, but its window is never on screen and the run adds nothing to the saved layout in `com.apple.MenuBar`. The app's one status-item scene, the uninserted `MenuBarExtra` in `WindowActionBridge`, isn't launched in a preview run at all (`AppScenes`). `OwnStatusBarTests` fails if any other code in `Thaw/` makes or removes a status item on `NSStatusBar.system`. A test that needs its item drawn on the real bar is `.requiresDrawing`, runs without the flag, and needs the menu bar session lock.

Pass `-parallel-testing-enabled NO` to a local hosted run. The Thaw scheme marks ThawTests `parallelizable`, so `xcodebuild` otherwise asks LaunchServices for an extra Rebrab Test worker for each suite named with `-only-testing:`. They start with launchd as their parent, so they look like another task's test host, and exit within about 2 s as unused XCTest workers (not through the single-instance rule, which a test host skips) while every test runs in the first host. With the option, a run of 10 suites makes 1 launch instead of 11, runs the same 98 tests, and takes 42 s instead of 51.

### Tests don't draw on the desktop

A test runs on the Mac a person works at, so it mustn't put a window where they can see it, or take the keys from the app they are using. The test bundle installs a tripwire (`ThawTests/Utilities/WindowGuard`, in the test target only; the app never has it) that exchanges AppKit's ordering and activation calls for ones that look first. **It judges every call made inside a test (in the test's own task), and, in a preview run, calls made outside any test too.** Inside a test it:
- refuses to order in a window that can be seen (`orderFront`, `orderFrontRegardless`, `makeKeyAndOrderFront`, `order(_:relativeTo:)`), to run a modal (`NSAlert`, `NSSavePanel`'s own `runModal`, `runModal(for:)`), to begin a sheet, or to show a popover from a window that can be seen, and records an issue naming the window's class (never its title). After a popover is shown it judges the popover's own window, not its anchor's, and closes one that can be seen;
- while a modal runs, reads the window server every 50 ms: a window that was not visible when the session began and is seen on two reads in a row ends the session (`NSApp.abortModal()`), once, and is recorded, so a window a session fades in or re-places after it began is caught;
- refuses to raise the alpha of a window that is ordered in and meets a screen (`setAlphaValue:`, which the entrance's `animator()` reaches: `entranceFadeIsRefusedEveryFrame`), so a window ordered in at alpha 0 and faded up, as `ThawBarEntrance.present` does, stays at 0. The refusal is silent for a window the test hid itself (`OffDesktop.treat` marks it: a `dismiss` that sets alpha 1 before ordering out, or a HUD reset, on a treated panel is harmless), and a finding for any other ("faded up where it can be seen"), since that test runs a real fade it should route through a treating presenter. The exchanged method is main-actor on purpose: a raise from off the main thread traps in the isolation check before anything is shown, which is loud and fails closed;
- refuses `NSApp.activate()`, `activate(ignoringOtherApps:)` and `NSRunningApplication.current.activate(options:)` or `activate(from:options:)`, and `NSApp.setActivationPolicy(.regular)` (a Dock icon the person sees), and records an issue;
- refuses `makeKey()` and the key half of `makeKeyAndOrderFront` for a `.nonactivatingPanel`, wherever it is (such a panel, key, takes the person's keystrokes while their own app stays frontmost, shown or not). The window is still ordered in, and nothing is recorded: a test that wants to know a panel asked for the keys stubs the owner's seam (`ThawBarShowingEnvironment.makeKey`) and judges the recorded call. The after-test check below finds a key window a refusal missed;
- treats the glass effect window AppKit puts behind an approval dialog (`_NSGlassEffectWindow`) while an approval scope is open: alpha 0 and off every screen, then lets it through. Nothing else is let through by class except `NSStatusBarWindow`. Classes are matched by `String(describing:)` and the class's image: only a class loaded from `/System/` is matched by its name, any other (a test's stand-in of the same Swift name, a class made at run time) is marked "not the system's" and matches nothing: OwnStatusBar's items are never on screen (`OwnStatusBarTests`), and in a preview run the window server is asked by window number after the order, and a hit is recorded and ordered out.

In a preview run, a call made outside any test (a run-loop callout that no task-local reaches, such as a `Timer` of an async test that fires while the test awaits) is judged the same way. A synchronous test's own callouts run inside its task, where `Test.current` is set. With no test to record into, the report is kept in a process-wide list, and the next `.scratchDefaults` or `.windowsOffDesktop` scope turns it into an issue, at its start and at its end. A report made after the last covered test of a run is not shown as an issue (Swift Testing has no hook that runs at the end of a run); it is lost. Outside a preview run, a call outside any test is not judged.

A window can't be seen when its alpha is 0 or its frame meets no screen's (`OffDesktop.isInvisible`). A test that has to order a panel in, to check its sizing or a wait on its close, treats it first: `OffDesktop.treat(window)` (alpha 0, deaf to the pointer, frame unchanged), before the order, and asserts while the window is up that `OffDesktop.isInvisible(window)` holds. A window the app orders in itself comes up treated through a presenter its owner gives, never by moving it: `ThawBarPanel.showing.environment.present` and `makeKey`, `LayoutDashboardWindow.present` (through `MenuBarLayoutEditorPanel.presentDashboardWindow`), `ModuleWindowController.present`, and, bound for every test the trait below covers, `RebrabHUD.presentForTesting` and `DisplayIdentifyOverlay.presentForTesting` (Debug only). The Layout and module defaults still activate and order front; `PresenterDefaultsTests` reads the source to keep it so, since running them would take the keys. The approval dialog's own windows are kept off every screen while its scope is open (`SettingsURIApprovalAlert.keepOffScreen`, which hides the alert's whole session each 20 ms), and the tripwire judges them like any other.

**Three checks apply only to the tests under `.scratchDefaults` or `.windowsOffDesktop`**, because Swift Testing has no hook that runs after every test. After the test (whether it passed or threw):
- the window server's list for the test host's own process (window number, layer, alpha and bounds only) must hold no window with alpha above 0 on a display. **In a run without the preview flag**, windows already visible when the test began are left out (the app has windows of its own there). **In a preview run nothing is left out**: a window an earlier test or callout left up is reported by every covered test after it;
- no window may be the key window (`NSApp.keyWindow`; a hit is recorded and ordered out);
- the host mustn't have become the frontmost app (`FocusCheck`, which reads the workspace's frontmost app and `NSApp.isActive`): it records an issue naming the test, then gives the keys back with `NSApp.deactivate()` whenever the host is frontmost afterwards, whoever put it there, and also before a test that starts with the host frontmost, so no test inherits the keys. A host already frontmost at the start is not that test's fault; in a preview run it is reported once as "found at the start" (an earlier test or a callout left it), and a run without the flag says nothing.

A suite without `.scratchDefaults` that shows anything takes `.windowsOffDesktop` itself. Keep the scan in `ScratchDefaultsTrait`: it isolates `Defaults`, and it is also the scan. **Coverage:** In the original count, 378 of 1,002 `@Suite` declarations in `ThawTests` carried one of the two traits themselves. Nested suites inherit the traits, and the tripwire covers every test. The count is `@Suite` declarations whose argument list, read across lines, contains `.scratchDefaults` or `.windowsOffDesktop`, over `git ls-files 'ThawTests/**/*.swift'`; recount it when you add a suite that shows a window.

**Without the preview flag**, the Debug test host has real SwiftUI scenes and the AppKit
main menu. This lets tests check drawing, accessibility and menu commands. A test can
create status items on the real bar, so hold the menu bar session lock. The tripwire
still checks calls inside tests. It skips calls outside tests and the immediate window
server check after ordering a status window. The after-test scan checks only windows
that became visible during the test. A successful drawing run leaves normal launch,
onboarding and live menu bar behavior to be verified separately.

A suite that still draws goes on `WindowTripwire.allowlist` with the issue that will treat it. The list may only shrink. A `withKnownIssue` is allowed only in a witness of the tripwire itself, and it carries a matcher on the tripwire's own text.

**Not intercepted** (the limits, so nobody reads "every test" as more than it is):
- `NSMenu.popUp` and `popUpContextMenu` (production uses them: `ControlItem`, `LayoutSelectionInteraction`);
- open and save panels: `NSSavePanel`'s `runModal` is exchanged, but the system's panel classes (`NSLocalSavePanel`, `NSRemoteSavePanel`) have `runModal` of their own, so a real panel's modal run is not intercepted (a witness that ran one stayed up 60 s), and neither are `begin` and `beginSheetModal`; a remote panel is owned by another process, which the own-process scan can't see. A test that needs a panel doesn't run one;
- a subclass that overrides `makeKeyWindow` or an ordering method without calling `super`;
- the private ordering paths that don't forward to `orderWindow:relativeTo:` (`orderBack:`, `setIsVisible:`, `_orderFrontRelativeToWindow:`), found only by the after-test scan in a covered suite;
- calls outside a test and outside a preview run, and the last report of a run (above);
- LaunchServices activating the host (a `rebrab-test://` URL opened by something other than the test), which no Swift call of the host makes;
- with in-process parallelism, the after-test checks and the approval scope's count can mix tests;
- a raise of a window's alpha from off the main thread is not judged: the exchanged method is main-actor, so such a raise traps before anything is shown.
- `NSMenu`'s own windows (`NSMenuWindowManagerWindow`, `NSPopupMenuWindow`) implement `setAlphaValue:` themselves, and `NSMenu` is not intercepted either;
- a window ordered in off every screen at alpha above 0 and then moved onto one (`setFrame:display:`, `setFrameOrigin:` are not exchanged) is seen; no test does it, and the scan finds it after the test in a covered suite;
- the alpha refusal ignores `exemptClassNames`: in a run without the flag, a covered test that makes AppKit raise the alpha of one of the app's own on-screen windows has it refused (not observed);
- a window the test did hide itself (`OffDesktop.treat`) but then fades up through a real entrance is refused silently, so a test that does it passes while it checks a changed state, alpha 0; route such a panel through its environment hook (a `present` that treats the panel), as `ThawBarPresentationTests` does. A window hidden by something other than `treat` (the approval keeper's windows, which are off every screen) is never on a screen, so never refused.

A witness's `stub` (`TripwireContext.OriginalStub`) also suppresses the tripwire's own corrective effects (`OffDesktop.treat`'s alpha 0, `verifyAfterOrdering`'s `orderOut`, every `orderOut:`): inside a stub scope they are recorded, not made. Every ordering in such a scope is stubbed too, so nothing is shown, but a witness must not rely on `treat` taking effect there.

To isolate one suite, add `-only-testing:ThawTests/YourSuiteName` to the Debug test command.
Keep the preview flag on for headless runs. If a test needs real drawing, document it and
follow the [live menu bar rules](../AGENTS.md#the-live-menu-bar) before running it.

### Package tests

The app tests don't run a package's own test targets. To test a package you changed, name its folder:

```sh
swift test --package-path packages/ThawConcurrency
```

To run every package's tests, use `sh scripts/test-packages.sh`. Name packages to run only those: `sh scripts/test-packages.sh ThawLayout ThawCapture`.

CI shares the work between its two macOS jobs. Use `sh scripts/test-packages.sh --ci-job Debug`
for NotchNowPlaying and ThawWidgets, or `--ci-job Release` for the remaining packages.
Both jobs run SwiftPM tests in Debug. New packages with a Tests directory join the Release job automatically.

Some `NotchNowPlaying` tests need a built `MediaRemoteAdapter.framework`. Point `REBRAB_ADAPTER_FRAMEWORK` at that framework to run them. They read Now Playing state without starting playback:

- Four need any built framework, signed or not, such as the one CI's build step makes (`Build/Products/Debug/MediaRemoteAdapter.framework` in derived data). They check the stream command's arguments, that the adapter exits when stdin closes, that a module planted on `PERL5LIB` doesn't load, and that no child is left after sleep or stop.
- Three check the code check against a signed framework (valid, another team or identifier, a tampered script). Point the variable at a Developer-ID-signed Debug build's framework for these; against an unsigned one they skip.
- One also waits for the stream's first line, which needs MediaRemote to answer, as on a Mac with a login session. It runs only with `REBRAB_ADAPTER_EXPECT_STREAM=1`, which CI doesn't set.

```sh
REBRAB_ADAPTER_FRAMEWORK="<Rebrab.app>/Contents/Frameworks/MediaRemoteAdapter.framework" \
REBRAB_ADAPTER_EXPECT_STREAM=1 \
  swift test --package-path packages/NotchNowPlaying
```

`sh scripts/check-mediaremote-adapter.sh` checks the vendored adapter source against its pin; add `--upstream` to fetch the pinned commit and check the pin too ([the adapter's README](../packages/NotchNowPlaying/Adapter/README.md)).

### Measuring coverage

For hosted tests, add `-enableCodeCoverage YES -resultBundlePath .build/Coverage.xcresult` to
the [Debug test command](#tests). Use a new result bundle path for each run. Open the bundle
in Xcode or inspect per-file coverage with `xcrun xccov view --report .build/Coverage.xcresult`.
For package tests use `swift test --enable-code-coverage --package-path packages/ThawConcurrency`
with the package you changed. Review coverage of the changed lines against the
[coding standard](CODING_STANDARDS.md#tests).

## Widgets

The widgets you build run in the Widgets module (`packages/ThawWidgets/`). Every decision lives in pure functions in `WidgetsCore/Flow` (`WidgetEvaluator`, `WidgetValidator`, `ActionPolicy`), and `swift test` there needs no menu bar. A Debug build of the module reads `defaults write <the module's bundle identifier> RebrabWidgetsDebugWiFi off` (or `on`) as Wi-Fi's power, so a "Wi-Fi off" widget can be seen without switching Wi-Fi off. Release builds ignore it. The saved widgets are one versioned JSON value under `RebrabWidgets.library` in the module's defaults.

## Space event counts

In a Debug session, look for `Window server event counts` in the diagnostic log's `SpaceEvents` category.
Each line gives elapsed whole seconds and a count for each [registered notification id](../packages/MenuBarModel/Sources/MenuBarModel/Bridging+SpaceEvents.swift),
including zeros. Divide each count by `seconds` to get notifications per second. Several notifications can describe one Space switch.

The first recognized event starts the interval. The first one at least five minutes later counts toward that interval,
logs the summary and starts a fresh interval with zero counts. Quiet periods can make an interval longer. There is no timer
or final report on quit. Release builds omit the counter.

## Resident memory benchmark

`scripts/bench-resident.sh` measures how much memory Rebrab Dev holds during a typical session. Before either launch, follow the [live menu bar rules](../AGENTS.md#the-live-menu-bar). Quit Bartender, Thaw and any running Release build, and hold the menu bar session lock through the run. Install Rebrab Dev with `./scripts/devrun.sh`, quit it, then run:

```sh
./scripts/bench-resident.sh
```

The script opens `/Applications/Rebrab Dev.app` with `--bench-resident`. Rebrab reads its physical footprint, the memory figure Activity Monitor shows, at seven stages:

1. Just after it starts.
2. After its first scan of the menu bar settles.
3. After the Rebrab Bar opens and closes three times.
4. After Search opens and closes three times.
5. After Settings opens on Layout and closes.
6. After the image cache's idle trim and a relief sweep.
7. The highest of twelve samples taken over the next minute.

Rebrab quits at the end of a run and the script prints a table. A normal run takes about three minutes. A stage over its budget or a missing benchmark result yields exit status 1 once the app exits. If a run times out, the script requests a quit only after the launched process acknowledges the run. It keeps the log when the benchmark fails.

The benchmark uses the live menu bar and opens the Rebrab Bar, Search and Settings on screen. It leaves item positions alone and restores the last Settings page after showing Layout. Rebrab needs Accessibility to finish its first scan.

The budgets are in [ResidentBench.swift](../Thaw/App/ResidentBench.swift). They are first guesses from one Mac and need calibrating. The benchmark is not part of CI. `scripts/check-memory-budget.sh` is a separate check that draws Settings and search off screen without starting the app.

## Search benchmark

Add `TEST_RUNNER_REBRAB_SEARCH_BENCH=1` to the [Debug test command](#tests) and pass
`-only-testing:ThawTests/SearchPerformanceTests`. Keep the preview flag on. The
[fixture](../ThawTests/Search/SearchPerformanceTests.swift) uses 24 and 165 menu bar items,
200 app commands and the Settings index. Each `search-bench` line gives the median and
95th percentile after one warm-up round.

- `open` builds a fresh model and lists its items with an empty field.
- `menu` ranks a query against a supplied listing. `relist` also projects the menu bar
  onto the current layout. `panel` takes the same path as typing with an unchanged
  inventory and no section locks.
- `layout` filters one pane and `settings` ranks the available settings and groups them by pane.

These are synchronous timings. They exclude drawing, the installed-app scan, permission
requests and live menu bar reads. Compare runs on the same machine with the same build
configuration. A row count helps spot changes to what the query matched.

## Permission read benchmark

The permission watch reads Accessibility and Screen Recording every 10 seconds, and every capture ticket checks the Screen
Recording preflight. `PermissionReadBenchmarkTests` times both reads and fails when either goes over budget. It is opt-in.
Add `TEST_RUNNER_REBRAB_PERMISSION_BENCH=1` to a headless test run, and pass
`-only-testing:ThawTests/PermissionReadBenchmarkTests`. It prints lines that start with `permission-bench`.

- **A tick's two reads:** 1 ms median. Over that, the reads move off the main actor.
- **One capture's four ticket checks:** 0.5 ms median, timed in bursts 10 ms apart. Over that, the preflight is cached for
  at most a second.

A `CODE_SIGNING_ALLOWED=NO` run isn't trusted, so it times the untrusted path and gives a lower bound.

## Menu bar resolution benchmark

Run `sh scripts/bench/resolve.sh` on an idle Mac. It compiles the resolver and
[benchmark](../scripts/bench/Resolve.swift) with Swift optimization and uses a recorded menu
bar fixture and synthetic items. The command does not start Rebrab or change menu bar state.
Compare checksums, median and 95th percentile durations on the same host and SDK.
These numbers measure item resolution alone. Launch, Accessibility, rendering and the other
steps of a live scan are outside this measurement.

## Release runbook

Use [Releasing Rebrab](RELEASING.md) for the release checks, Developer ID archive,
notarization, source bundle and publication. The [download verification guide](VERIFYING_RELEASES.md)
covers signatures and checksums.

For each release, use the live menu bar session procedure in [AGENTS.md](../AGENTS.md#the-live-menu-bar). With the signed release candidate, keep a bundled module enabled and quit its process so the crash policy schedules a restart. Choose **Open…** in Settings during the backoff. Confirm the scheduled restart launches the new instance, then verify the freshly launched, signed module receives the reopen event and shows its window. Record the result with the release candidate.

## Project documentation

- [Architecture](ARCHITECTURE.md).
- [Coding standards](CODING_STANDARDS.md).
- [Assurance case](ASSURANCE_CASE.md).
- [URI schemes](URI_SCHEMES.md).
- [Frequent issues](../FREQUENT_ISSUES.md).
