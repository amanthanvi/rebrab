# Rebrab agent guidance

Rebrab is a GPL-3.0-only macOS 27.2+ menu bar manager built from Thaw 3.0.0-alpha.15
(ADR 0014, ADR 0015). The code keeps Thaw's module, package, target and scheme names
(`Thaw/`, `ThawUI`, `MenuBarModel`, scheme `Thaw`) so upstream fixes cherry-pick; only
what users see is called Rebrab.

## Hard rules

- **Thaw's closed runtime package stays out.** Thaw linked a prebuilt, closed package
  for hiding, ordering and section control (ADR 0014 names it). Its license forbids
  reverse engineering it and reusing what anyone learns from it. Write menu bar
  control from Rebrab's own research (ADR 0014) against the
  `MenuBarModel` protocols. Never open its binary, symbols or interface files, never
  look for it in SwiftPM or DerivedData caches, and never run or trace Thaw.
  `scripts/check-license.sh` fails if its names appear outside `docs/`, so name it
  only there.
- **Bartender is observed, never copied.** Inspecting and running Bartender to learn
  how it behaves is allowed; its code, assets, icons and strings never enter the tree.
- **The menu bar boundary** is `docs/MENUBAR_CONTROL_BOUNDARY.md`: every seam, its
  callers, current implementation, tests and remaining live checks. Update it when a seam changes.

## Where to read

- [Architecture](docs/ARCHITECTURE.md): the code map and package boundaries.
- [Coding standards](docs/CODING_STANDARDS.md): how code here is written, including
  the over-large types not to grow.
- [Development](docs/DEVELOPMENT.md): previews, tests and benchmarks.

## Build and test

Pass `-scmProvider system -packageAuthorizationProvider netrc` to every `xcodebuild`.
Without them Xcode's own source control and SwiftPM's keychain lookup can raise a keychain prompt and hang the build.
Use the main checkout's build directory across linked worktrees. If the host provides a
shared build path or lock script, use it. The following commands use an isolated unsigned
Debug identity and build without launching Rebrab.

```sh
build_root="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")/.build"
xcodebuild -scmProvider system -packageAuthorizationProvider netrc \
  -project Thaw.xcodeproj -scheme Thaw -configuration Debug \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$build_root/xcode-derived" -onlyUsePackageVersionsFromResolvedFile \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
sh scripts/test-packages.sh          # every package's own tests; name packages to narrow
sh scripts/lint.sh --strict          # SwiftLint 0.65.1; scripts/install-swiftlint.sh
./scripts/check-license.sh
sh scripts/check-string-catalog.sh   # every literal has a catalog key; docs/DEVELOPMENT.md#strings
python3 scripts/string-catalog.py check-build "$build_root/xcode-derived"   # after a build: every key the compiler names is in its catalog
```

- Debug builds are `com.amanthanvi.rebrab.dev`, Release `com.amanthanvi.rebrab`; both
  sign with team 3SW53F7NYJ's "Developer ID Application" identity. Add
  `CODE_SIGNING_ALLOWED=NO` for test runs, as CI does.
- Every `CODE_SIGNING_ALLOWED=NO` build is `com.amanthanvi.rebrab-test`, named "Rebrab Test"
  (`Rebrab Test.app`) and handling `rebrab-test://`, whatever its configuration. It sits beside the
  `com.amanthanvi.rebrab.` namespace, not in it, so even a signed app built before this rule
  ignores it. Such a build never shares TCC records (Accessibility), the single-instance check or
  its lock file, the log subsystem, the app group or the URL scheme with the signed apps. Its
  helpers, modules and XPC service follow the app's identifier. The value must be exactly `YES` or
  `NO`; the build fails on anything else (`scripts/check-build-identity.sh` checks the settings).
- Tests run *without* the flag (⌘U, or `xcodebuild test` without it) host in the signed `.dev` app
  and share its TCC records, instance check and log subsystem. Always pass the flag for tests.
- `scripts/devrun.sh` is the one sanctioned override of `THAW_BUNDLE_ID_SUFFIX` (and
  `THAW_PRODUCT_NAME_SUFFIX`). Its `--ad-hoc` mode builds `com.amanthanvi.rebrab.dev` without the
  Developer ID signature, so it still shares `.dev`'s TCC records. Don't pass
  `PRODUCT_BUNDLE_IDENTIFIER`, `THAW_BUNDLE_ID_SUFFIX` or `REBRAB_URL_SCHEME` anywhere else.
- A hosted test run starts the app. Use `TEST_RUNNER_XCODE_RUNNING_FOR_PREVIEWS=1` on a shared Mac.
  Only omit it for drawing and setup tests while holding the menu bar session lock. The Debug
  drawing host initializes AppKit and the main menu, then skips onboarding and the permission
  watcher. A Release test run performs full setup regardless of the flag and needs the lock.
- A test must not put a window where a person can see it, or take the keys from the frontmost app: the test bundle's
  tripwire refuses it inside any test (and, in a preview run, in a callout outside one) and records an issue, and
  `.scratchDefaults` and `.windowsOffDesktop` also check, after each test, the window server, the key window and the
  frontmost app. Treat a panel a test orders in (`OffDesktop.treat`, or the owner's presenter) before it is ordered.
  A run without the flag checks less and uses the live menu bar; what is and isn't covered is in
  [Tests don't draw on the desktop](docs/DEVELOPMENT.md#tests-dont-draw-on-the-desktop).
- Pass `-parallel-testing-enabled NO` to every hosted run here. The scheme marks ThawTests
  parallelizable, so `xcodebuild` otherwise launches one more copy of Rebrab Test through
  LaunchServices for each suite you name; they exit unused within about 2 s and every test still
  runs in one host.
- The Xcode build runs SwiftLint as a phase and fails without the pinned version on
  `PATH` or in `~/.local/bin`; set `THAW_SKIP_XCODE_LINT=1` when lint runs separately.
- A grandfathered file or function that shrinks needs
  `sh scripts/update-swiftlint-baseline.sh`; the baseline may only shrink.
- Run one build at a time against the shared derived-data path: put `BUILD_LOCK_TASK="<task>" sh scripts/build-lock.sh`
  before the `xcodebuild` command, or `BUILD_LOCK_LANE=packages` as well before `sh scripts/test-packages.sh`. It waits
  its turn and returns the command's status. Start it once in the background and wait for it to end; don't poll the lock.
- `sh scripts/test-app.sh [ThawTests/<Suite> ...]` builds under that lock, then runs the hosted tests from a copy in a lane
  of their own, so the next build starts while they run. Use it for a full run or any long one.
- Run a batch of mutation checks from one checkout in one hold, up to about 15 minutes, not one hold each. Between holds
  another checkout's build replaces the shared products, so each mutant would wait again and rebuild everything.

## The live menu bar

Rebrab changes real menu bar state. Before launching it or touching that state, check that
Bartender, Thaw and other copies of Rebrab are not running and that
`$build_root/menubar-session.lock` does not exist. Coordinate across independent checkouts
on the same Mac by sharing the same lock location. Check by bundle ID, since
`pgrep -x Bartender` misses editions such as Setapp's "Bartender 7 Setapp":
`lsappinfo list | grep -E 'bundleID="(com\.surteesstudios\.Bartender|com\.stonerl\.Thaw)'` prints
nothing when both managers are absent. Also check for active Rebrab builds. Create the lock
exclusively, naming your task. If it already exists, leave it in place. When done, quit what you
launched and remove only your own lock. Leave permission prompts to the user. A signed build left on the
access screen starts the engine by itself when Accessibility is granted: hold the session lock
for it, or quit it before the grant.

Every build shares, deliberately, `~/Library/Application Support/Rebrab/journal.json` and
`mechanism.lock` (unlike the single-instance lock file above): they record the original values of
system-wide state (Control Center's list, the order table), so one journal must serve whichever build
restores. Grants are per build, so a test-identity build can't write without its own. A signed `.dev`
copy launched with `-RebrabTestingWriteScope` can, and it reads the real app's journal: the scope
therefore also limits what that copy's replay, Per-app pass and restores do to journaled apps
(`TestingOwnerScope`). A journaled app outside it keeps its switch and its entry, and a scoped
Restore and Quit leaves the order table and stays running. A `.dev` launch without the scope
restores every journaled app, the real app's included.

While Standard hiding hides anything, macOS takes off the bar every app running outside `/Applications`,
Rebrab itself included: a build run from `.build/` or DerivedData loses its own icon (its frame reads x = -1)
as soon as a fixture is in Hidden. For a live check that needs the icon, copy the signed app into a folder
of its own under `/Applications` (such as `/Applications/RebrabFixtures`), and remove and unregister it
(`lsregister -u`) afterwards. Never replace an app already there.

Without Accessibility, onboarding blocks the app. A Debug build launched with
`open -n -a <Rebrab.app> --args -RebrabSkipOnboardingForTesting YES` skips onboarding and runs
the full bootstrap as if the grants were there, overriding a chosen Reduced Mode; only the calls
that need Accessibility fail when it isn't granted. On a Mac that has granted it, such a launch,
a benchmark run included, is a live menu bar session and needs the lock. Release builds ignore
the argument. With the notch suite on, let a scripted launch run 30 s or more before you quit it:
safe mode counts a module that started less than 30 s before a quit by signal as a crash, and two
such launches in a row keep that module off. More Debug-only arguments test the notch suite:

- `-RebrabNotchDemoActivity <module>` shows a demo activity in the right ear (or the Floating
  Capsule's pill) once that module starts, and one in the left ear while the app's menus leave room.
- `-RebrabNotchCrashOnStart <module>` crashes as that module starts, after its safe-mode marker
  is written.
- `-RebrabNotchOpenTray <module>` opens the tray once that module starts, so its page shows
  without a pointer.
- `-RebrabNotchPreviewOnStart <module>` shows the preview of that module's live activity once it
  starts (with `-RebrabNotchDemoActivity <module>` for an activity), so the hover preview can be
  checked without a pointer.
- `-RebrabNowPlayingForceGiveUp YES` starts Now Playing on its scripted route, as if the
  adapter had given up. A control pressed there sends Apple Events to Music or Spotify, and the
  first raises macOS's Automation prompt, which is the user's to answer.
- `-RebrabOpenSettingsPane <pane>`, with `-RebrabSkipOnboardingForTesting YES`, opens Settings on that
  pane (its stored name, such as `Notch`) once the app has launched, so a live check reaches a pane
  without keys or a `rebrab://` link, which Rebrab Dev registers as the release does, so another
  registered build could take it. Settings is a window of its own and takes the front.
- `-RebrabOpenSearchOnStart <query>`, with `-RebrabSkipOnboardingForTesting YES`, opens Search with that query typed in
  a few seconds after launch and selects the first result, so its item's outline shows without keys or a link. Search
  names an app's items by the app (`RebrabGateA`, not `GA2`). Launch with `open -g`: Search closes when it loses the keys.
- `-RebrabPressOwnerlessOnStart <identifier>`, with `-RebrabSkipOnboardingForTesting YES`, presses that item
  (`bundle:title`) as Search's click does, once it's listed as the ownerless snapshot of an app that relaunched while
  Standard hid it (#231), within 2 minutes of launch. Its log names the press and its outcome; the `Ownerless` category
  counts such items by section. It opens neither Search nor the Rebrab Bar, so it captures nothing. The press presents
  the app, which stays on the bar until its menu closes.
- `-RebrabNowPlayingFixture playing|paused|alternating|rotating` starts Now Playing on a fixture track with no player,
  adapter, audio or MediaRemote traffic, to check the ear and the visualizer (NS-MEDIA-007) without music.
  `alternating` plays during even wall-clock minutes and pauses during odd ones, for paired energy runs.
  `rotating` plays and changes its title every 2 seconds, so a widget's Now playing step is seen to follow it.
- `-RebrabRevealSystemBarAfter <seconds>`, with `-RebrabSkipOnboardingForTesting YES`, runs the reveal-system-bar
  hotkey's action that long after launch and logs whether the bar came down, to check HK-012 in a full-screen
  Space without a key chord. It moves the pointer to the top edge, as the hotkey does; the Carbon press isn't covered.
- `-RebrabMeasureFullScreenSignalAfter <seconds>`, with `-RebrabSkipOnboardingForTesting YES`, times one cold and one
  cached drawn-bar check on the main display that long after launch, then logs how many apps the full-screen check
  asked, and its Accessibility messages, over the next minute. It only reads.
- `-RebrabSeedProfilesForTesting "<name>,<name>"`, with `-RebrabSkipOnboardingForTesting YES`, saves the current setup
  as a profile under each name once the first items are listed, the last one active, so a live check of profile
  switches (PRF-014, TRG-037) has profiles that change nothing when applied. It saves only into an empty profile list.
  A later launch that finds exactly those profiles switches to the last one (a relaunch starts with none active).
  `~/Library/Application Support/Rebrab/Profiles` is shared by every build: delete what it saved when the check ends.
- `-RebrabFocusProfileForTesting "<profile name>"`, with `-RebrabSkipOnboardingForTesting YES`, starts a Focus asking
  for that profile 8 s after the launch's own profile switch, through the code a real Focus filter runs (PRF-007), and
  ends it after `-RebrabFocusEndAfter <seconds>` (30 by default). It doesn't start a real Focus or post the system's
  Focus notification. The log names each step's decision (`applied`, then `keep`, `revertToBinding` or `restore`) and
  profiles only by id. It starts nothing while a real Focus is on. Use fixture profiles only.
- The Triggers module (Debug) appends a line of its engine's state at each change to the file its own default
  `RebrabTriggersTraceFile` names, only inside the temporary folder: `defaults write <app ID>.module.triggers
  RebrabTriggersTraceFile "$TMPDIR/…"`. Counts and states only. Back up the module's domain first and restore it after.
- `-RebrabNotchForceCapsule YES` treats a notched display as one without a notch, drawing the
  Floating Capsule in the wider stretch of empty bar beside the notch, to check the capsule on a
  Mac with no external display.
- `-RebrabNotchTourOnStart YES` starts the notch tour once the suite starts, seen or not, after the
  pointer and keyboard have been still for 2 s, so its callouts can be checked by AX.
- `-RebrabShelfAddFile <path>` puts that file on the Shelf as the module starts, to check the
  shelf without a drag. Use only scratch files you made.
- `-RebrabArrivalLapseSeconds <seconds>` makes an unanswered new-items question (MB-SEC-042, Ask me) lapse after that
  many seconds instead of a day, to check that the dot goes without waiting.
- `-RebrabSpotlightItem <identifier>`, with `-RebrabSkipOnboardingForTesting YES`, outlines that item
  (`bundle:title`, as Layout names it) on the bar 8 s after launch, as hovering its Layout tile would,
  and puts the outline out 20 s later. The log says whether it could. This checks MB-LAY-010
  without opening Layout, which captures item pictures. Use fixture items only.
- `-RebrabNoItemCaptureForTesting YES` refuses every screen capture as if Screen Recording were
  missing, so a reveal, which recaptures item pictures, starts no ScreenCaptureKit call and raises no
  capture prompt. Item pictures fall back to app icons. The log says it's on once the log file opens,
  then gives the running count of refusals at 1, 10, 100 and so on, and otherwise at most once a
  second. Settings' pictures and the capture helper's captures are
  the app's, so they're refused too.
- `-RebrabWidgetsRunActionOnStart <widget id>/<entry id>` (Debug) runs that one widget menu entry's action once,
  when the Widgets module first starts, so a live check needs no press on a widget's item (on a full bar the
  items sit in macOS's overflow). The app hands it to the module; only whoever launches Rebrab can give it, and
  nothing is saved. It runs only appearance (dark, light, toggle), the system beep, mute and open a file or app;
  every other kind is refused and logged (category `RunActionOnStart`, in the module's subsystem). Light or
  Dark runs only if macOS has already allowed Rebrab Widgets to control System Events, and otherwise logs
  "not run: no Automation consent" without asking. Seed the widget under your backup and remove it afterwards.

## Build output and disk hygiene

`.build/` can grow quickly with per-task copies. Keep stable paths and rebuild in place.

- `$build_root/xcode-derived` for every `xcodebuild`, from any
  worktree. Never point `-derivedDataPath` at a dated, per-task or versioned path.
- `packages/*/.build` for `swift test`; delete them when the task ends.
- Logs go to `$TMPDIR` (or `.build/logs/`), never loose in `.build/`; delete them
  before finishing.
- Run `du -sh "$build_root"` before and after heavy builds. Over
  20 GB, clear rebuildable outputs under the build lock. Retain active locks (`*.lock*`;
  deleting a live one lets two jobs run at once), scripts,
  source checkouts and recovery data. End with at most ~5 GB of output you created.
- Clean up task-owned build and package output in a worktree after verification.
  Preserve other contributors’ work and release artifacts.

## Commits

Title commits as Conventional Commits, such as `fix(layout): keep item order`.
