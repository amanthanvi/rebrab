# Menu bar control boundary

Rebrab is built from Thaw 3.0.0-alpha.15 with Thaw's closed runtime package removed
(ADR 0014). That package did all of Thaw's hiding, ordering and section control. Since
M1, Rebrab's own section controller and `packages/MenuBarControl` take its place. This
document records every seam, who implements it and who calls it.

- **The boundary** is the protocols in `packages/MenuBarModel`. App code reaches the
  menu bar mechanism only through them.
- **The implementation** is in [`Thaw/MenuBar/Control/`](../Thaw/MenuBar/Control):
  - `RebrabSectionController` (the section controller): a saved
    `SectionLayoutRecord` (membership and order), reveal and rehide, Present, the
    Clock bridge and retained snapshots; every change works out a per-app
    `HidingPlan` and hands it to the hiding backend one application at a time.
  - `MenuBarMechanism`: the one door to MenuBarControl. This build's grants
    (security-scoped bookmarks under `~/Library/Application Support/Rebrab/<bundle ID>/`),
    the journal every Rebrab build shares (`…/Rebrab/journal.json`), Standard hiding
    (assessment mode, allow-list = apps that can show menu bar items and apps Rebrab
    knows are shown − hidden apps, re-applied on launches and quits)
    and Per-app hiding (journaled `trackedApplications` flips).
  - `MechanismPositionStore`: the layout table through MenuBarControl's locked,
    rank-checked writer. It pairs an app's untitled or `Item-N` items with their keys by
    rank when that is certain (`UnnamedItems`), and tells Layout why when it isn't
    (`MechanismPositionStore+Refusals`). The table is read and written through public
    CFPreferences calls on the plist's path; `trackedApplications` keeps the private
    container calls (ADR 0014, M2 notes).
  - `RebrabLayoutPlanner`, `RebrabMenuBarBackend` (section policy), `AXItemPresser`.
  - `MenuBarControlSession`: coexistence, the launch-time journal check, Restore and
    Quit. `RestoreFlag`: `--restore-per-app-hides` and its forward.
  - `InertSectionController` stays as the controller before setup (and in the
    settings process). The seams M1 does not need keep one stub file each, so the
    slice that replaces one owns its file: `UnavailablePresentationController.swift`
    (system menu bar presentation, spotlighting and item sessions; S4 replaced it with
    `PresentationController.swift`),
    `UnavailableChevronProbe.swift` (the chevron hit-test, S3) and
    `UnavailableModuleDirectory.swift`. Individual switches in 1.2 use a fixed, validated
    list through the mechanism. The unavailable directory gives callers no general power
    to change a Control Center module.

## Control Center

The app and extension derive their two Darwin notification names from the running app’s
bundle ID. The test build has its own names. The Hidden command confirms each successful
change with a shown or hidden indicator (MB-REV-013). See the
[`toggleHiddenConfirms` regression](../ThawTests/App/ControlCommandDispatchTests.swift#L95)
and `scripts/tests/test-control-command-names.sh`.

## The seams

| Protocol | Implementation | Provider (what callers ask) | Purpose |
| --- | --- | --- | --- |
| `MenuBarSectionControlling` (+ `HidingStateProviding`) | `RebrabSectionController` (installed in `MenuBarManager.performSetup`) | `MenuBarManager.sectionController` | Section membership, order, reveal and rehide, profiles, groups |
| `MenuBarBackend` | `RebrabMenuBarBackend` | `MenuBarBackendProvider.current` | Section policy: rebucketing the cache (with retained snapshots), what may be assigned, anchored items |
| `MenuBarPositionStoring` | `MechanismPositionStore` | `MenuBarPositionStoreProvider.current` / `.forLayoutEdit` / `.forEngine` | Reading and writing MenuBarAgent's layout table |
| `MenuBarPresentationControlling` | `PresentationController` (S4) | `MenuBarPresentationProvider.current` | Hiding the system menu bar on the desktop and revealing it, global only |
| `MenuBarItemPressing` | `AXItemPresser` | `MenuBarItemPresserProvider.current` | Opening an item's menu with an AX press, never a synthetic event |
| `MenuBarLayoutPlanning` | `RebrabLayoutPlanner` | `MenuBarLayoutPlannerProvider.current` | Planning moves around fixed anchors |
| `MenuBarItemSpotlighting` | `PresentationController` (S4) | `MenuBarPresentationProvider.itemSpotlighting` (nil until the app gives it an item list) | An outline window over the real item, from Layout and from Search |
| `MenuBarChevronProbing` | `UnavailableChevronProbe` | `MenuBarChevronProbeProvider.current` | Hit-testing for the system overflow chevron (AX-published chevrons are still found) |
| `MenuBarModuleDirectory` | `UnavailableModuleDirectory` | `MenuBarModuleDirectoryProvider.current` | Naming Apple's Control Center modules that can be switched off (not M1) |
| `MenuBarItemSessionTracking` | `PresentationController` (no-op) | none | Opening menus through MenuBarAgent sessions (no caller, always false) |
| `MenuBarObservedOrderAdopting` | `RebrabSectionController` | `controller as? any MenuBarObservedOrderAdopting` | Adopting the order the bar was seen in (⌘-drag within a section) |
| `HidingApplying` | `RebrabSectionController` | `controller as? any HidingApplying` | Waiting for the hiding backend: `applyNow()` asks for a pass and waits for the queue (reveal clicks); `applyTicket()` and `waitForApply(through:within:)` (Search's move report, #520) wait, for at most the bound, for the pass that covers a commit's own request, which a later request's pass doesn't hold up, and ask for none. A superseded pass finishes no ticket; one that failed or found hiding unavailable does. Expiry and cancellation take the waiter off |

### Spacers and groups

A spacer is a Rebrab-owned status item. Its UUID, width, fill and contents belong to
`MenuBarSpacerManager`. Section and rank belong to `SectionLayoutRecord`. In Layout,
a click on the spacer button adds a Visible gap. Dragging it uses the insertion index
in the chosen section. Both paths check the current presentation’s grant. Editing a
spacer, undoing a removal or restoring a profile must resolve its descriptor again.
`RebrabMenuBarBackend` requires the current owner, a known UUID and instance zero.

`MenuBarSpacerPlacement` registers the status item only while its section is shown and
unlocked. Withdrawal keeps its preferred position. A withdrawn item has no physical
slot to move. `MenuBarItemManager+LayoutProjection` supplies a tile to Layout and the
published inventory, leaving the physical inventory alone. A reveal restores order
under the current arrangement policy. Rebrab’s own process is never a hide target.

A press on the live status button opens `SpacerStatusEditor` with the same controls
and undo manager as Layout. Requiring Option-click leaves right-click and
accessibility activation available. A Command-drag never opens the editor.
The edit belongs to that button and descriptor until the section closes, the item
is screened, the profile replaces the descriptors or another edit takes over.
Menu actions and delayed bindings check again before writing. A Layout menu checks
its own presentation’s grant. The status button cannot borrow a window’s grant.

`SpacerAssignmentResolver` validates aliases and descriptors in the apply lane.
Profiles and layout backups carry both descriptors and placement. Older snapshots
without descriptors preserve local spacers. An explicit empty collection removes
them. Invalid identities get no permission to write a physical position. Group
members travel together. A folder in the Bar exposes its live members and each
press still goes through the ordinary reveal, permission and lock checks.

Tests include `MenuBarSpacerSectionTests`, `MenuBarSpacerIdentityTests`,
`MenuBarSpacerUndoLifetimeTests`, `SpacerAssignmentCommitTests`,
`LayoutDropCommitTests`, `FolderRestoreEdgeTests` and `OrderPassGuardTests`.

The New Items marker stores a gap between neighbors. `LayoutNewItemsMarker`
captures the preview while both rows still exist. The edit commits the new anchor
only on an accepted move under the same profile, marker and presentation grant.
A move out of the source row prefers the surviving neighbor on the right and then
the one on the left. Undo and redo restore the gap with the item order. See
`LayoutNewItemsMarkerTests` for closed Hidden, spacer and group moves.

`LayoutBarsLoading` joins the first Accessibility scan and retries an empty inventory
once. Closing the editor cancels its wait, leaving the shared scan alive. Only picture
capture depends on Screen Recording. `LayoutBarsLoadingPlanTests` covers cancellation,
retry and losing access between reads.

### Apple item switches and presentation lifetime

`AppleMenuItems` binds exact published names to known owners. A bare slot on
SystemUIServer cannot identify Time Machine or VPN. The inventory avoids position-based
renaming on that host. Duplicate names, ambiguous instances and shown aliases veto a
switch hide. A retained tile can identify the requested action but cannot authorize a
first Standard write. `noteAppleWalk` records on-screen evidence and a new confirmed
arrival schedules a pass. The dedicated Siri, Weather, Spotlight and Input menu owners
have their own narrow identity rules.

In Layout, Per-app can separately opt into Siri, Spotlight, Time Machine, Weather,
the Input menu and VPN. Standard has its own opt-in for Siri, Weather and Time Machine.
Neither option transfers between methods or comes from an import. `AppleItemPlan`
operates on switches independently of the app list. `HidingPlan` reports only confirmed
switch coverage. SystemUIServer and Control Center stay out of whole-owner writes.
The optional Control Center grant, live trust, active method, consent, owner and plan
revision are checked again around writes. A restricted test launch excludes Apple writes.

`MenuBarController.reconcileAppleItems` saves the original value, including an absent
key, before a change. It verifies each result and leaves external changes alone.
`MenuBarMechanism+AppleItems` keeps an uncovered switch protected during a handoff.
Only a reliable replacement assertion covering that item can take over. Locks are
remembered even during a temporary unlock. An opening needs a current grant and a
unique live target. Its final presentation token closing can re-hide a verified item
before the next walk. The Clock lift never reconciles a switch.

`finishPresentationsForExit` retires temporary reveals before normal exit or restart.
Standard releases the switches it owns. Per-app retains its persistent hides and ends
temporary openings. A method change retires old presentations before reconciling the
new plan. The journal survives a denied write, interrupted handoff or crash.
Restore Original Layout and Quit and the recovery tools can then retry. See
[recovery](RESET_AND_UNINSTALL.md), `AppleMenuItemsTests`, `AXGeometryCatalogTests`,
`RetitledItemIdentitiesTests`, `AccessibilityReplayOrderingTests` and
`PressDispatchRevocationTests`.

### Overflow, temporary placement and clicks

`OverflowBudget` and `AutomaticOverflow` use current geometry. Optional automatic
Standard hiding applies to eligible items on a single screen. A global assertion on
a multi-display setup could hide the same item on a roomy display. Each display
therefore keeps its own native overflow. A drag, display change or stale inventory
invalidates temporary room. Room changes no saved rank or section. The separate Bar
preference can request inline display when space is known to be sufficient.

`OverflowPlacement` and `MenuBarItemManager+OpenOverflow` require a current
display and a unique, newly drawn and reachable target. Temporary room uses the
existing presentation tokens, arrangement lane and restoration retries. A folded
stack is never a click target. A mirrored row in the Bar resolves its destination
again. The Bar can place itself at the pointer or in the center of the display.
Its visible-item entries, folders and spacer tiles respect the same screen and locks.

Optional left or right placement during an interactive opening also requires Automatic,
a live third-party owner, one stable key, a single authorized presentation and a fresh
read in the repair lane. `TemporaryPosition` saves a verified undo in the shared journal.
Restoration checks numeric position and rank among surviving neighbors. A user move or
subsequent layout edit wins. Closing the menu, resuming automatic ordering, completing
a drag or profile switch and launch and exit recovery can retry a pending undo.

The Bar can refuse a press on a tile that moved. `NativeMoveAdmission` can defer a
scheduled edit during a physical interaction. System-wide pointer input is never
blocked for a position-table write. Top-edge blank-space actions check the physical screen and a shown bar.
Auto-hidden and full-screen bars also need a positive cached Accessibility hit.

A left click reaches the item's app once. An item that acts without opening a window,
such as a toggle, looks the same as one that ignored a press, so nothing follows a press
or a click the app took or may have taken. The other way runs only when the first sent
nothing. The real click goes first (`ClickAttemptPolicy.order`,
`ConcealedItemOpenMethod.openAttempts`), since some apps take a press and ignore it. A
press goes first for Electron apps, Rebrab's own items and widgets, any item a press
opened before (`LearnedOpenMethods`), and an app whose items all list a menu as their
Accessibility child before it opens (`MenuBarAXQueries.statusItemsHaveMenus`). A real
click that opened an item whose app lists a menu isn't stored for later sessions. A
right click on a hidden item asks for its menu in place first and becomes one real click
if the app rejects that. The real click goes first, with the menu in place as its
fallback, when hidden items open in the menu bar or the last menu asked for in place
wasn't seen.

An app that ignores what it took shows only in the person clicking again. When a click
showed nothing and the item is clicked again within ten seconds, `ClickMemory` sends the
next one the other way. A press that should have shown a menu needs no quick repeat. A
right click on a visible item is always the real one. After a pause, an item goes back
to the way last seen working this session, or the one it started with. A way seen
working gets two such clicks, since closing a panel shows nothing either. An item whose
first way is ignored stays closed for someone who always waits longer.

The reveal waits up to 1.5 seconds for macOS to draw a hidden item before it is clicked.
When a revealed item can't be told from its app's others, nothing is sent, and the press
or menu in place makes its own check by label.

Live checks still needed, each in Visible and in Hidden, from Search and from the Rebrab
Bar: a toggle, an app that ignores a press, one that ignores a click, and a right click.

Regression coverage includes `OverflowPlacementTests`, `OverflowDeficitsTests`,
`TemporaryPositionTests`, `TemporaryPlacementStoreTests`, `NativeMoveAdmissionTests`,
`ThawBarMovingClickTests`, `ClockActivationHitTests` and `WidgetItemIntegrationTests`.
Live checks still include wide and narrow screens together, mirrored displays,
actual menu placement, third-party menu timing and returning from sleep.

### The one writer (ADR 0014, Writer)

- `MenuBarPositionStoring.writePositions` is gone. `patchPositions(_:hold:)` writes
  only the keys it names, as raw values, half points included; `removePositions(_:hold:)`
  is the only way a key leaves the table, and skips (and logs) the keys it refuses
  while removing the rest. Both take a `PositionWriteHold` the store checks at each
  write. The `Int` view (`readPositions`, `currentPositions`) is read-only;
  `readRawPositions()` is the raw view a rollback restores from.
- **Who may write which key (`OrderWriteOrigin`, MB-SEC-037).** Automatic passes write only Rebrab's keys, except
  drift correction, which restores the drifted Visible items' recorded order.
  - **Explicit edits** (a Layout edit, a profile switch, a move asked for from a menu) may write any key. A profile
    switch writes an Apple-owned key only where its order lists it.
  - **Automatic passes** write only Rebrab's own keys (its icon and dividers), and plan with only Rebrab's own items
    (`mayPlan`). These are structural normalization, post-restriction repair, overflow rebalance, the deferred layout
    reconcile, arrival restore, store hygiene's pruning, the reveal reconcile and pre-reveal order, and the stand-in
    merge (`standInMerge`, which writes no key at all). That holds
    for each `RepairOrchestrator.Work` outside an explicit edit, scheduled from inside one included
    (`ExplicitLayoutEdit.automaticTask`).
  - **Drift correction** is the one automatic pass that writes user keys. It writes exactly the keys of the Visible
    items that drifted (`DriftCorrectionScope`), never an overflowed, undrawn or Apple item's key, and not Rebrab's
    own. It runs idle-gated, and never in Manual or while the bar is hidden. A local veto skips the full-screen
    check. Each sample takes its values from a single table read. The pass still reads the table again before and
    after writing. It doesn't judge the order of an app's untitled items while the app draws two or more (#309, below).
  - **A new app's first icon at a marker the user set (MB-SEC-041, `ArrivalPlacement`)** is the fourth origin. What
    starts it is automatic (the new-icon follower), but it runs as the user's edit, because a New Items marker the
    user set is their standing instruction:
    - Only a marker the user set counts: in the icon's section, next to an anchor they chose (`userSetMarkerIndex`,
      `userSetMarkerAnchor`). The default marker, the one Reset Settings puts back, a marker whose anchor is gone, and
      Layout's fallbacks (the profile's siblings, the section's default index) leave the icon an assignment, as
      before. Layout re-anchors the marker to its neighbour on any drop in the marker's section
      (`updateNewItemsPlacement`), so an unrelated drop there turns the default marker into one that counts.
    - The record comes first. `RebrabSectionController.commitArrival` commits an explicit edit with the icon its only
      moved item, its order worked out inside `commit(reapply:explicit:)` from the order Layout lists (`adoptListed`),
      so a ⌘-drag the mirror hasn't taken yet stands. It doesn't go through `OverflowOrderPolicy.commitPaneOrder`:
      that is a Layout pane's commit, whose `noteLayoutCommit` would make a landing in flight yield. A placement calls
      `SwapController.noteMovedByUser` instead.
    - The bar is written under the one-key allowlist a swap's landing uses (`SwapWriteScope`, the icon its one
      arriving item). A plan that would change any other key, a respace included, is refused whole and writes nothing.
      - **Visible** is one store move of the icon to beside the marker's anchor (`ArrivalPlacement.writeVisible`,
        `MechanismPositionStore.move`), with a user edit's lane hold. It reads the bar, not the record, so an item the
        record doesn't list is never planned (an anchor the record doesn't list included), and nothing else is
        re-applied. It waits up to 15 s for the icon and the anchor drawn with keys; every gate (`VisibleBar.refusal`:
        a stand-down, Manual, the breaker, a section shown, room made, MenuBarAgent restarting or ignoring preferred
        positions, the bar hidden, the bar settling after a reveal or a hide, the screen locked) and the user's order are
        checked on each look and again once the lane is held.
      - It stops quietly for a swap or a layout apply under way (`VisibleBar.stopped`), and for an anchor in the
        overflow or a bar it can't read. It pairs from a fresh walk (`SettledEdit.freshWalk`). The gates and the user's
        order are checked again right before each write, the settle retry's included.
      - An anchor that isn't drawn, an icon or anchor with no certain key, an icon or anchor in macOS's overflow (even
        with a key; two such looks end the wait), a bar it can't read (it fails closed), or a move that would change
        another key is refused with why. It never falls back to the section's apply (`applySwapOrder`, the swap's own
        path).
      - After a write that placed the icon's key, MenuBarAgent is nudged as every write path nudges it
        (`notePreferredPositionsSelfWrite`, `moveActivity.noteMoveOperation`, `requestMenuBarAgentPositionRefresh`); a
        write with no nudge armed isn't confirmed. Then it walks the bar afresh, writing nothing again, until the icon is
        beside its anchor; a walk that fails counts as not shown. "Already there" is confirmed by a fresh walk too.
      - **A concealed section** is its order written once (`writeConcealedOrderNow`), for an icon with a key; one with
        none yet is an assignment, with no commit and no lane asked for.
    - It reports placed only when the store wrote the icon's key (`SwapLandingReport.placed`). A refusal or a skip
      says why, in a normal-priority note in Layout, unless the store already told Layout. A place the bar didn't
      take comes out of a concealed section's record again (`uncommitArrival`). A refused Visible placement keeps its
      record place until the cache mirror takes the bar's order back into the record.
    - Placements run one at a time, and a swap waits for one in flight (`ArrivalPlacement.pending`, ended in Visible
      once the move returns); a placement waits for a swap landing or swapping back. Drift correction stands back while
      one is pending (`editOrMoveInFlight`). None runs while Rebrab is stood down, in Manual (where the bar is the
      user's and the record follows it), or while the move breaker is open. One waits while a profile, a restore or a
      reset applies. A ⌘-drag or a Layout edit since it began stops its write.
    - An answer to MB-SEC-042's prompt (`ArrivalTriage`) is an explicit edit, authorized as any user move: a move out of
      a locked section asks first (`RevealGate.withMoveAuthorization`) and, unauthorized, assigns and places nothing. Then the
      assignment, scoped to the app's icons, under that move's capability (`MoveCapability`, which opens nothing else),
      then the same placement, its index the marker the user set in the answer's
      section or else the section's end (`answerPlacement`), with the section's lock checked again before the commit.
      An icon the user moved since it was asked about (`UserMoveLog`) is neither assigned nor moved, and a placement
      already in flight stops once the record puts its icon in another section (`assignedSection`).
  - **A stand-in key merged into its app's own key (#296, `RebrabSectionController.commitStandInMerge`)** is an
    automatic origin of the record, beside `commitArrival`. It is no user edit: it commits with `explicit: false`, and
    writes no order-table key, so it needs no `StoreWritePermit`.
    - What it fixes: a commit made while an app's one icon was folded records the walk's stand-in name
      (`<bundle>:Item-N`, see the stand-in paragraph below). Once the icon is drawn under its own title T and moved, the
      record holds two keys for one icon, the plan keeps the app shown as split, and Layout shows only T's tile. Other
      routes to that record: the new-icon follower placing a folded `Item-0` at New Items, a Visible edit during a
      Hidden reveal on a full bar, the table-listed route, a profile apply, backup restore or profile import of a
      capture taken while the app wasn't running, and the first-launch seed.
    - Publication records only a candidate (`cacheDidPublish` → `noteStandInCandidates`): the pass's walked items
      (`noteWalked`, before rebucket adds retained snapshots, so never `managedItems` or `liveItems`), the pass's own
      `BarObservation` read, the cache's display and the running apps go to `StandInMergeProof`, a pure function beside
      `StandInTableIdentity`. The proof counts in the order table's own domain and compares no names: one walked item
      T of the app with a title that isn't `Item-N`; one drawn entry for the app, of T's process, on the cache's display,
      and one running process; exactly one table key of any name at that entry's locations, paired with the entry by
      `UnnamedItems.mapping` and with no `ItemResolver.identityConflicts`; the record holding S (`Item-N`, any N) and no
      key of the app but S and T; a read at most a second old; never `com.apple.*`, Rebrab's own, a multiline-status
      app or a control item. Its folded form proves an app whose one icon stays folded: the walk's stand-in S is its only
      walked item, its one entry is in macOS's overflow with one key and no conflict, and T is assigned.
    - The work item (`RepairOrchestrator.Work.standInMerge`, cause `standInProven`) runs once a candidate holds in two
      accepted passes in a row, so the new-icon follower sees T's first listing while S is still recorded. It takes the
      lane, proves the pair again against a current read and the record as it is then, and commits. It is skipped, and
      tried again at the next pass, while an explicit edit or its apply is pending, a profile, restore, reset or session
      restore applies, a swap memory exists in any phase or a swap is busy, a reveal or a present is in force, a ⌘-drag
      runs, the lane is busy, or T's app has a menu open. It never runs inside `applyProfileLayout`, a swap's commits or
      `movedByProfile`: a profile applied with a split record shows the app for about two scans, until the lane merges.
    - The rule: the app's recorded section wins, T's own if T is recorded, else S's; an unrecorded T takes S's slot in
      a concealed section, and in Visible its drawn place, else S's slot. Other keys' departed anchors naming S name T;
      S's own departed slots, its retained snapshot and its last-seen date are dropped. It is monotone: it can only turn
      the app from shown to hidden, so putting it off is always safe.
    - The app's facts come through `StandInMergeEnvironment` (`live(appState:)`, installed by `MenuBarControlSession`
      only where the live system may be read): the shared read, a fresh read for the recheck, the app's guards
      (`StandInMerge.AppGates`) and the lane. `SectionControlContext` gains no requirement; the merge reads its
      `isOrderApplyPending` and `isMenuOpen(forItem:)`.
    - **Known limit:** a hidden or removed item's key stays in the table, so an app that has ever had a second item
      shows two keys for good and is never merged. A title change is out of its reach, and so is an app with several
      untitled items, whose walk names shift under it: the next bullet says what that does, and what Rebrab does about it.
  - **Untitled keys no item wears, forgotten on request (#309, `UntitledKeyDrift`).** The walk names an app's untitled
    items `Item-K` in AX order (`MenuBarItemAXProvider.collectApp`), the record keys them so, and `section(for:)` reads
    the record by that name.
    - What goes wrong: when an item comes or goes, or a sibling gains or loses a title, K shifts, and an item takes the
      section of whatever key its new name hits. It goes both ways: a name the user assigned, reused, gives one icon
      another's section; a name never assigned, now worn, shows an icon the user hid, since a split app is shown
      (`kShiftTransfersPlacementToday` pins both). On #309's probe the walk's order was the order macOS created the
      items in, which was also their drawn order read right to left; one observation can't tell which, and if it is
      the drawn order, every reorder renumbers K. A removed item's key stays in the table, so the app's table keys
      outnumber what it draws, and an order write of its unnamed items refuses with `countMismatch`, which Layout
      explains (`MechanismPositionStore+Refusals`). A stale key in another section also keeps the new-icon follower from
      assigning a new icon (`NewIconSectionFollower`).
    - Detecting: on the stand-in merge's pass and read (`noteStandInCandidates` → `noteUntitledKeyDrift`), a pure
      function judges an app's walk only when it is complete: one running process, at least one drawn entry (an app
      Rebrab hides draws none, and every key would read unworn), every entry on the cache's display and none in macOS's
      overflow, and the app's entries and walked items matched one to one (`MechanismPositionStore.isDrawnEntry`). The
      walk then wears `Item-0` to `Item-(m-1)`, m being its untitled items, and each recorded `Item-K` with K ≥ m is
      unworn. Only apps with two or more `Item-K` keys are judged, never Apple's, Rebrab's own or a multiline-status app
      (`StandInMergeProof.isEligible(bundleID:own:)`), on a read at most a second old. The controller holds an app
      drifted once the same unworn set comes on two passes in a row, in memory only. Another set, or a pass that doesn't
      judge the app, starts again; a pass with no read of its own leaves it as it was. Detecting writes nothing.
    - Telling: Layout's pane and window (`UntitledDriftNotice`) name each drifted app whose `Item-K` keys sit in two or
      more sections, with Forget Missing Items. Layout shows in the app's process, where the controller is: it isn't in
      `SettingsProcessRoute.ownProcessPanes`. The settings process draws the Layout pane only while it hands it to the
      app (`SettingsProcessSession.handOverToApp`, at most 3 s); it never starts the control session, so the notice is
      empty there and Forget has no controller to act on.
    - No ghost tile: publication (`rebucketedLive`) lists no retained snapshot for a drifted app's unworn keys
      (`withheldFromPublication`), since the snapshot is of whatever icon last wore the name. `layoutListing` still lists
      them, so profile capture, the A–Z sort and Under the Notch are unchanged.
    - Forget Missing Items is an explicit edit (`commit(reapply: true, explicit: true)` in `ExplicitLayoutEdit.perform`)
      that removes the app's unworn keys (`SectionLayoutRecord.forget`), and only while the controller still holds the
      app drifted. One undo puts each key back with its section, its place in the order and its departed slots
      (`SectionLayoutRecord.restore`, `LayoutEditUndo.forgetMissingUntitledItems`), and redo forgets them again. The
      ghost snapshots aren't restored.
    - What it leaves: worn keys stay as they are, so the transfer itself isn't undone, and a pure permutation (the same
      count, names swapped) isn't detected. An unworn key can also be the table's own name for an item named from the
      table when it overflows or is switched off (`MenuBarItemAXProvider+TableListed`); forgetting it drops the place
      that item would take the next time. That is the user's edit, with an undo.
    - Drift correction leaves the untitled items of an app that draws two or more out of what it reads (below).
  - `AutomaticWriteKeysTests` runs every work through the real store against a fake table and checks exactly that.
  - **MenuBarAgent rewrites keys on its own when a new app's icon appears.** On #152's probe (2026-11-29, a fixture
    app's first launch), the new icon's key appeared about 11 s after the app launched. At the same time 15 existing
    keys changed value: one fixture's and 14 of the user's. Rebrab's store logged no write. A table diff around an
    arrival is MenuBarAgent's renormalization as well as anything Rebrab wrote; only the store's write log says what
    Rebrab wrote.
- **Organize (MB-SEC-038), merged after council review (#141).** Layout's toolbar has one Organize button. It puts
  each section's recorded order back on the bar, as one explicit edit the user asked for (allowed in Manual, as Layout
  edits are) and one undo step. The run, its undo and its undo step are `OrganizeRun`, the rules `OrganizeNow`, and the
  live gates, record and environment `MenuBarItemManager.organizeNow`.
  - **Gates (`OrganizeRun.Gates`):** it runs only under Rebrab's controller with the table writable and not stood down,
    and refuses while the screen is locked or the bar is hidden (`HiddenBarGate`).
  - **One lane hold, read inside it:** the whole run holds one user lane hold. Inside it come the record (refused while
    a ⌘-drag isn't mirrored into the saved order yet, `SavedOrderMirrorGate`), then one fresh walk and one
    `BarObservation` read, which give every item's place and key and the table's values. With no read, or a read with
    no section to compare (every member folded), it refuses.
  - **Only what's out of place moves:** the named items are the fewest that restore each recorded order
    (`OrganizeNow.outOfPlace`, drift correction's `misplaced`). A drawn section is compared by the items the read places
    on the bar and that aren't parked; a concealed one by its members' table values. A folded or unkeyed item isn't
    named.
    - A drawn section (Visible, or a revealed one) is written through `applySectionItemOrder(orderOverride:)` with a
      target (`OrganizeNow.target`). The target keeps every other item at its table place, and puts an out-of-place
      item beside its nearest recorded neighbour that is drawn, in place and keyed. An item with no such neighbour on
      either side stays at its table place, never at the section's end, and is reported unmoved.
    - A concealed section is written through `writeConcealedOrderNow(in:order:)` with the same target, so a member the
      record lists but the read can't key never makes it plan a key Organize didn't name. In an explicit edit it changes
      only the hidden items the edit moved (`OverflowOrderPolicy.mayWriteHidden`).
    - The routing to the two writers is `OrganizeRun.write(_:_:permit:writers:)`, tested with recording writers. The
      section apply takes its order through `sectionOrder(_:override:recorded:sectionOf:)`, which is tested. **The call
      at `MenuBarItemManager+Moving.swift:1475` is not tested:** reaching it needs fakes for the live walk, the republish
      wait and the live store, in grandfathered code. A regression there fails closed, since every write runs under
      `OrganizeWriteScope` and a plan that needs any other key is refused, unless the wrong order happens to need only
      named keys.
  - **The writer enforces it (`OrganizeWriteScope`):** while Organize writes, a write may change only the named items'
    keys.
    - An order write resolves them under the writer lock, and a plan that would change any other key (a respace,
      Rebrab's dividers, an unlisted live item, an Apple item it doesn't name) is refused whole.
    - A patch or removal is trimmed to the named keys (`allowedKeys`).
    - Automatic work Organize schedules runs outside the scope and its ledger (`ExplicitLayoutEdit.automaticTask`).
  - **The ledger:** what it wrote comes from the writer's own `LayoutApplyReport`, read after the writes settle. Named
    items with nothing written are a refusal, never "Already in order". Items it couldn't move are said.
  - **Undo:**
    - While each key Organize changed still holds Organize's value, or is back at its earlier one, the earlier raw
      values come back (`rollBack`), and only keys it added are removed.
    - After MenuBarAgent renumbered, the earlier order is restored only if the whole table's order is the one Organize
      left. That strict check is the decision (#141 round 2): it keeps the neighbour values the restore uses valid.
      Both writes put recorded values back with no bar read (`HiddenBarGate.isExempt`).
    - An empty table read is a failed one, never data (the table always holds the Clock and Control Center). At undo
      time it keeps the step. After Organize's writes it registers no step, since there's nothing to check an undo
      against. A ledger with no after-read is refused.
    - It reads the table again, and counts only what this attempt wrote: done only if everything is back. If only part
      landed, the step is kept with a ledger of just what's left, which the retry writes exactly; if nothing did, the
      step is kept as it was. Only once this attempt put something back is MenuBarAgent asked to consume the write,
      drift correction called off, and the cache refreshed.
    - A refusal that can pass (the lane, a lost controller or grant, the screen lock, an unreadable table, part or
      nothing landed) keeps the step, but never above a newer one. "Moved again since" and a stand-down let it go, with
      the note. Taking a step off posts `OrganizeRun.undoStackChanged`, which Layout's undo state follows, since
      `removeAllActions(withTarget:)` posts nothing.
    - **A limit:** "never above a newer one" is checked by the redo on top being named "Organize". Two Organize steps
      undone in quick succession share that name, so one can pass the check for the other.
- A swap writes only the arriving group's order (`SwapController`, #62). It reads its sections from the section
  record (`sectionItemOrder`, and `section(for:)` for an item the record doesn't list: Hidden if its app is hidden,
  else Visible), not the cache-built profile snapshot, which right after launch can list concealed items as Visible.
  It commits the traded sections in the lane profile applies, restores and Rebuild commit in, then
  `MenuBarItemManager.applySwapOrder` runs the authored order apply's attempts (`convergeVisibleOrder`, shared with a
  Layout edit's apply) in the swap's own task, as a Layout edit moving only the items arriving from Hidden
  (`EditScope.moved`), through `applyOrder` with its fresh walk, pairing, owner rule, overflow refusal and hidden-bar
  gate. Under the landing the writer may change only the arriving items' keys (`SwapWriteScope`), as each write's own
  pairing resolves them under the writer lock, so a positional key that has passed to a sibling stays fixed: planning
  counts every other key fixed, and a plan that would still change one, a respace or a per-item move included, is
  refused whole and writes nothing; no key is removed. So the departing group's values are never written, and Hidden
  conceals those items wherever they sit. What the writer refuses comes back by item identifier (`SwapLanding`), and
  the swap names it. Before each attempt the landing yields to an order the user made since it began
  (`userOrderedVisible`: a Layout edit's apply pending or committed, a ⌘-drag in progress or ended).
  A swap back trades the sections back and writes no order: the departing items come back at their old places, and the
  arriving ones go back to Hidden at the values the swap gave them, so Hidden keeps the order the swap gave it. Items
  the user moved or assigned while swapped (a Layout apply still pending included), every item of an app whose unnamed
  item was ⌘-dragged then, and after a grab that couldn't be read at all the arriving items whose drawn order changed
  (every arriving item when no order was read before the grab), keep their section. A grab the press couldn't name is
  read once, from where it was pressed, and feeds the drop-side reader; a swap back or a trade back lets that reading
  finish first. A swap back is confirmed by each departing item's place before the swap: one that was inline must be
  inline again. A swap is refused while a profile, a restore, Rebuild, a reset or Restore Original Layout applies, and
  the gate is checked again in the lane before each commit; a swap and a swap back wait up to 5 s for a Layout edit
  still applying, a concealed reorder's write included. Those applies stop a swap in flight and clear its memory only
  where their own layout commits, Reset Layout's in the same lane, and only on a running controller whose record was
  saved as committed (`SwapController.replacementCommitted`). Rebuild Saved Layout, Restore Original Layout and
  Reset Settings trade a swapped bar back first, with no order write, in the same lane
  (`SwapController.tradeBackAndClear`, which returns a `SwapBackResult`), and keep the memory while the controller is
  inert (`keptForLater`). Rebuild trades back only once its backup is saved, in its own turn of the lane, which it
  passes in (`tradeSwapBack(holding:)`, whose `SwapEnvironment.live(holding:)` enters no lane of its own and doesn't wait for a ⌘-drag's membership reading, whose cache pass can move an item and so take the lane; wringer 03#6). The memory and the Swapped flag go only once the section record, read back from the
  controller's defaults (`SwapEnvironment.verifyCommitted`, which has no default), holds the trade's membership and
  order; Swap Back checks its own commit the same way. `SwapMemory.loadState` tells corrupt and newer-version bytes
  from none: they are kept, nothing is traded around them, and the trade back is `refused`, as it is on an unreadable
  layout or when a phase a quit left can't be settled from the sections (wringer 01#3). An older version's memory is
  an upgrade's, traded as two groups, as a swap with no memory is: as the saved record holds them
  (`SwapEnvironment.savedRecord`), not as the running controller shows them, which a trade back whose save was dropped
  already traded. The running layout stands in only when no record was ever saved; a saved record that can't be read
  refuses (R462 F2). Every swap commit re-saves the running controller's record when its defaults don't hold it
  (`SwapEnvironment.saveRecordIfUnsaved`): a commit that changes nothing saves nothing, so a trade an earlier commit
  couldn't save is saved by the next one. Restore Original Layout runs its journal restore whatever the trade back did and
  lists a refusal among its failures, so Restore and Quit stays open (under a Debug write scope, with no alert, as for
  any failure there); Rebuild throws over a kept swap; Reset Settings
  says the swap was kept. Reset trades back after Privacy's revocation and its check (#463), whatever the check found,
  and only then says when Privacy's part can't be confirmed; a Reset refused before its first write trades nothing. The Swapped flag settles what it proves. It goes off only once a swap back's record read
  back as traded (its memory goes with it) or inside `clear()`, and on only once the swap's commit returned. So a swap
  back's memory with the flag off goes, whatever the record shows since, and a swap's with the flag on is swapped. A
  swap back whose record doesn't read back as traded is Swapped again at once, so the next press or retry works the
  trade out from the swap's own map, whatever the record does meanwhile (R462 F1). Only a swap back a quit left
  between its commit and that check is checked again, against the saved record (`verifyCommitted`): done once it
  holds the trade's membership and order; to do again when only the running controller shows the trade (its record
  wasn't saved) or an item the swap moved is still swapped. A refusal that a retry can't clear (corrupt or newer
  bytes, an unsettled phase) names the way out: apply a profile, restore a layout backup or use Reset Layout, each of
  which ends the swap once its layout commits. While the saved record is held (#474) those three are refused, and so are a
  swap, a swap back and the trade back, first, before anything settles or is written: each names Layout's Set Aside
  instead (or, for a newer record, the newer version first). Restore Original Layout, Reset Settings and Rebuild trade
  back first, so they keep it too.
  - **Known limit (wringer 01#3, G2):** a crash between a swap back's commit and its flag write (synchronous steps a
    quit can't fall between), followed by a reorder of the record before the next press (`adoptMirroredOrder`, an item
    placed, a Layout edit), can't be told from an unfinished swap back. It refuses and keeps the memory until one of
    those ends it. Nothing is lost.
  - **Known limit (RC2(b)):** a crash inside `clear()` after a profile apply that put an item where the swap had
    leaves a Swapped memory with the flag off, and the next press or recovery trades that item back. The window is two
    consecutive defaults writes.
- The two whole-table writers patch only their rows
  (`StrandedAlwaysHiddenDivider.reseat`, `ReadOnlyPositionStore.applyControlItemOrder`);
  `PositionStoreHygiene.pruneCurrentStore` and the manual-edit rollback
  (`ConcealedOrderGuard`) remove keys explicitly.
- While macOS auto-hides the system menu bar, MenuBarAgent's bar read is empty, so nothing on the bar can be placed. Two checks hold the writer back:
  - `barSnapshot()` takes a read with no entries as no read, and doesn't cache it;
  - `HiddenBarGate` checks the main display's bar window (`MenuBarMechanism.isSystemMenuBarDrawn`, nil for a test's
    mechanism). A full-screen Space reads as not drawn, unless the pointer is in the display's top band: there macOS keeps
    the bar's window at the top while it draws nothing (`FullScreenSpaceSignal`, public API only).

  An explicit edit is refused once, at `editing()`, with the reason. An automatic pass skips until its next trigger.
  `write` and `removePositions` hold back too. Two writes are exempt:
  - the rollback (`PermittedPositionStore.rollBack`), which puts recorded values back;
  - the journal's restore, from Restore Original Layout and Quit (in the menu and in Settings). On an empty read it
    clears the journal unconfirmed (issue #55).
- `StoreWritePermit` carries its `RepairLane` hold. `PermittedPositionStore` refuses a
  write whose hold the lane took over as stale, and threads the hold to the store
  (`PositionWriteHold.current` for the ordering writes). The `.unsequenced` door is gone.
- `RepairOrchestrator.writeNow` (Layout edits) and `beginMove` (user moves) are
  asynchronous and queue at `.user` priority. A write or move made by the task
  holding the lane (or inside a pass's `RepairLane.ambient` hold) reuses that hold,
  so a pass never waits on itself. `RepairOrchestrator.drainAndHoldForExclusiveMaintenance`
  enters through `RepairLane.enterExclusive(_:timeout:)`: it drops queued automatic passes,
  waits boundedly for any active or previously taken-over holder to leave without taking
  over a stale holder or allowing another waiter to take over while it waits, and holds an
  exclusive turn that ordinary waiters cannot take over.
- Deviation for review: the patch and remove calls are synchronous `throws`, not
  `async`. They run only once the caller holds the lane (waiting for the lane is the
  suspension point), and the structural-order chain that reseats the Always Hidden
  divider is synchronous. MenuBarControl's writer holds the cross-process lock from
  its read to its read-back only.

Two older protocols have no implementation and no caller: `MenuBarItemDragging` (a
process-addressed ⌘-drag; MenuBarControl's `CommandDrag` is the user-started ⌘-drag
when an action needs one) and `NativeVisibilityRecoveryBypassing` (no GPL caller
needs it). Rebrab never falls back to a ⌘-drag on its own.

### What changed in the protocols

The closed package's controller exposed members beyond the protocols, and the app
called them on the concrete type. Those calls now go through new requirements, named
for what they do:

| New requirement | Replaces a concrete call that |
| --- | --- |
| `MenuBarSectionControlling.revealedSectionChanges` | observed the controller's published revealed section |
| `MenuBarSectionControlling.layoutChanges` | combined the published assignment and order |
| `MenuBarSectionControlling.assignGroup(_:to:atomically:)` | moved a group and returned the package's own refusal type; it now returns `MenuBarGroupMoveRefusal` directly |
| `MenuBarSectionControlling.appsHiddenBySystemSwitch`, `appsWithoutSystemSwitch`, `appsChangedInSystemSettings` | read per-app hiding state |
| `MenuBarSectionControlling.fileAccessDidChange()` | restarted the controller's preferences watcher after a file grant |
| `MenuBarPositionStoring.moveClusterAcrossDivider(_:to:liveItems:)` | wrote a same-app cluster across a divider through a static call; defaults to declining |
| `MenuBarChevronProbing.readOverflowChevrons(in:)` | swept for the chevron through the concrete adapter; returns the new `NativeOverflowReading` |
| `MenuBarObservedOrderAdopting.adoptObservedOrder(_:)` | handed an observed order to the package's recording protocol |

New shared types in `MenuBarModel`: `NativeOverflowReading` (chevron present, absent or
unknown) and the notifications `menuBarLayoutTableDidChange` and
`layoutBarDropTargetDidChange`, which replace names the package used to define.
`MenuBarModel.Constants`, kept only for the package's binaries, is deleted.

### Other closed APIs and what replaced them

These were concrete types and functions, not protocol requirements.

| Was | Now |
| --- | --- |
| The controller's context adapter (`Thaw/MenuBar/RuntimeSectionContextAdapter.swift`) | Deleted. Its only client was the closed controller. It is in git history for the next step to consult. |
| The table-file grant | MenuBarControl's `GrantStore` and `GrantPanel` through `MenuBarMechanism` (one bookmark per build, in `~/Library/Application Support/Rebrab/<bundle ID>/grants.plist`). Mutations (`store`, `revoke`, `revokeAll`, `reactivate`) serialize cross-process under `grants.lock`; both cold and warm `activate` lookups stay lock-free against `grants.lock` (using atomic plist replacement, `O_NOFOLLOW` descriptor reads, and revoke-generation plus per-target activation-revision cache election), and stale bookmark write-back uses non-blocking `tryWithLock` with off-main/off-caller asynchronous retry and resolved-bytes revalidation. `MenuBarMechanism` is never live in the Settings child process (`isLiveSystemAllowed == false`, `isHidingAllowed == false`), and `SettingsView` withholds Layout in the child. **Reset Permissions** stands down with `.resettingPermissions`, drains `RepairLane` exclusively and waits on in-flight moves, verifies and restores eligible Per-app hides, persists any still-hidden notice before revoking, and revokes both targets via `GrantStore.revokeAll()` before calling `tccutil`. The settings process mirrors both picked-file grants and forwards grant requests through `PermissionsLink`. `PickedFileAccess.menuBarLayoutTable` remains only for its file path. |
| Control Center's app-list path | `PickedFileAccess.groupContainerPreferencesFile("group.com.apple.controlcenter")` |
| Notch geometry | `NotchCoverage` (from `NSScreen.frameOfNotch`) |
| Same-app cluster and its leader | `MoveTargeting.sameAppItems(of:in:)` and `leadingSameAppItem(of:in:)`, by namespace |
| Stranded visible-control check | `ControlOrderRules.isStranded`: x = −1, no size, or off every display's bar band |
| Static anchored-trail helper | `MenuBarBackend.anchoredSystemItemsTrail(in:)` |
| Table key and axis helpers | `PositionTableKeys.statusKey(for:)` (`status:<owner>::<identifier>`) and `axisAscends(in:)` (weights fall left to right, per ADR 0014) |
| Governable-module lookup | `MenuBarModuleDirectory` |
| Recovering undrawn items from the table | Removed: only drawn items are listed |
| Native Always-Hidden writes | Removed: `useNativeAlwaysHide` does nothing |
| Layout backups and restore | Rebrab's own `LayoutBackups` (M2 S7): sections and order, saved before a profile apply, an import, a reset, a restore and Rebuild Saved Layout, in two rings (the newest 10 of the user's own changes and the newest 10 of Rebrab's automatic ones), listed in Troubleshooting; a restore in progress is never pruned. A restore, and Rebuild Saved Layout, apply the layout as a profile is applied: one explicit edit through the one writer; Rebuild and Restore refuse while MenuBarAgent's bar can't be read or lists nothing: at request time with no backup, and in the lane with nothing armed or written. Neither changes the swap, the pins, the undo history or the record until the backup of what it replaces is saved, read back and leased (`LayoutBackups.admitPreimage`; wringer 03#6): a capture that found nothing is admitted only when there's no layout to lose (no section, order, pin or saved swap: `isGenuinelyEmpty`, judged before the capture); a backup larger than the file cap refuses with `backupTooLarge`, a backups folder that can't be written with `backupFolderUnwritable`, any other failed or skipped save with `backupFailed` (try again), an unreadable bar or one Accessibility can't read with `barUnreadable`, and a layout no backup may hold (a protected item in a concealed section, a section over the cap) with `backupInvalid`, which points to Reset Layout…. A settle, the end work of a settle that ended (`BarSettling.settledThroughEndWork`), and a ⌘-drag's membership reading still scheduled are let finish before the watch and the capture, never inside the lane: each of the three can enter it (a settle's end applies the active profile; the reading's cache pass can move an item). If one of the three began during the backup, each refuses before it stops anything, so a refusal never cancels the reapply that end work just started. Otherwise each takes one turn of the lane (`inPreimageLane`, after stopping a swap in flight and a profile apply, as any layout apply starts) and passes it to the apply (`applyProfileLayout(existingHold:)`, which then neither waits for a settle nor enters, requests or leaves the lane); in it, before Rebuild's trade back or any arm, undo clear or commit, it refuses with `layoutChangedBeforeApply` if the bar is settling or a settle's end work runs (`isSettlingOrEnding`: end work that began after the wait), a membership reading is still scheduled, the section controller was replaced, the controller announced a commit (`layoutChanges`), or the pins or the display changed since the backup (`PreimageWatch`, cancelled on every way out). A refusal after the stops stopped a swap or a profile change says so, and not that nothing was changed (`stoppedFirst`, Restore's "nothing changed" after the lane too, `nothingChangedAfterRestore`). A routine mirror of the bar's order (`adoptMirroredOrder`) in that window refuses too, and a retry goes on. Rebuild checks the settle and the reading again after its trade back, which awaits; once it traded a swap back, whatever stops it says so (`tradedBack`) rather than that nothing changed. Known limit: the window in which a commit refuses runs from the capture to the lane, the backup's save and the wait for the lane, at most the current holder's turn (stale takeover at 30 s); a display that moved since the backup refuses once, and the retry, on the new display, goes on; a ⌘-drag whose membership commits during the trade back's own awaits is written by Rebuild but isn't in its backup, which needs the drag inside that sub-second window and the reading's 1.5 s delay to elapse in it, so the re-check almost always sees the reading still scheduled and refuses. An order mirror or a cold settle's adoption that commits during the trade back's read of the drawn order (`drawnOrder`, only when the swap memory recorded an unknown grab) is likewise written by Rebuild but isn't in its backup. End work counts as settling for Restore and Rebuild alone (#473): `settled()` keeps returning at once while end work runs, since that work awaits the profile apply it starts, and the apply waits with `settled()`; only `settleBeforeBackup` waits through end work, and nothing end work runs reaches it. The writer's own hidden-bar gate is M2 S3 part 1. Never a write of the table file. |
| Named profile apply | `ProfileApplication` admits an arrangement with a verified before-apply backup and a lease before it changes settings, publishes a hook or stops a swap. It checks admission again in the existing layout lane. `LayoutApplyReport` captures order-writer evidence for that request, including preimages from write calls whose results could not be confirmed. The verifier reads the authored assignment and available bar and table evidence without changing the layout. A refused, failed or unverified arrangement cannot make a profile fully active. Repair's Restore and Rebuild use separate apply sources. |
| Per-app hiding controller, journal and recovery | `NativeAppHidingExperiment` switches `MenuBarMechanism` to Per-app; MenuBarControl's journal records every flip; leftover Per-app hides are replayed at launch. A write that changes Control Center's list first saves a copy of it, inside the mechanism lock (`ControlCenterListBackups` in MenuBarControl's `AppAllowanceStore`, newest 10). When no copy can be kept, a write that switches any app off refuses, one that only switches apps on goes ahead, and a restore that would do both switches apps on only, leaving the rest journaled (`RestoreOutcome.noCopyKept`). The visibility-recovery screen lists the journal's own hides (switched from on to off, last written off) with their dates, all selected, and switches only the selected ones back on, never an app off; others are listed for System Settings. It asks for the Control Center grant only while the journal has hides, and a quarantined or newer journal shows its unreadable-record flow. |
| Control Center allow-switch reader | `MenuBarAllowState` reads `trackedApplications` with the explicit Control Center grant, through `MenuBarMechanism.withAccess`, with Rebrab's hides from the mechanism's cached journal (`journaledHides`), or answers "cannot be told". The settings process never reads it: it mirrors the set the app sends in `ToolsAppStatus`. Layout warns about running apps switched off in System Settings (`SystemSwitchWatch`, `SystemSwitchWarning`). |
| Native takeover of Time Machine, Timer and the Input menu | These have no stand-ins. The separate Apple switch policy can manage an identified Time Machine in either method and the Input menu in Per-app. Layout offers replacements only for the four Control Center modules (`SystemExtraTakeoverNotice`). Timer stays out. |
| Reduced-mode hider session | `ReducedModeHider` is unavailable |

`StoreWritePermit` and `RepairLane` carry the write hold (see [The one writer](#the-one-writer-adr-0014-writer)); `StoreWritePermit.unsequenced` is gone.

### Profile selection and import

`ProfileManager.applyStartupProfile` claims the launch once through `ProfileLaunchGate`.
The Focus filter and any session ending at launch take precedence. Otherwise the current
Space wins over an exact set of connected display UUIDs, then the active menu bar
display. A one-screen set matches only when that screen is alone. `DisplayProfileSwitch`
also observes attachment and detachment when the active menu bar does not move.
`ActiveMenuBarDisplayWatcher` follows a change of menu bar owner without a topology
event when Profiles has an applicable single-display assignment. The first sample
establishes a baseline. A screen transition uses the normal settle path. Disabling
Profiles cancels a pending switch. See `ActiveDisplayProfileMoveTests`.

`ProfileListEdit` checks the current displays before transferring a binding. See
`ProfileDisplaySetTests`, `ProfileDisplaySetIntegrationTests` and
`BartenderDisplaySetImportTests`. Only an unbound launch can reach `StartupProfile.apply`.
An unreadable Focus, an unknown place with possible bindings, an ambiguous selection
or an intervening switch prevents the fallback. Rebrab checks the profile file and ID
even when the launch gate can keep the live layout. The fallback uses the ordinary
automatic apply path without restarting apps. The per-profile reapply switch controls
whether to restore the saved layout when that profile was active at quit.

`StartupProfilePicker` saves a single choice in the local manifest. Choosing another
profile, clearing the choice or deleting it invalidates a pending fallback. Deleting a
profile already applying must wait. Undo respects a newer startup choice. Copies and
exports omit the choice.

Before preview and import during onboarding, `ProfileImportModel` removes display and
Space associations and profile-switching shortcuts. Action and item bindings travel
inside the profile. `OnboardingLink` rechecks access, Reduced Mode and Profiles before
opening the review page. Reviewing never applies the profile. The regular Settings
import can carry the associations and shortcuts supported by its source.

`Bartender7TriggerReader` stages supported rules as disabled drafts. Switches need a
unique imported preset and the fresh ID returned by the profile writer. A partial profile
write queues no triggers. See [draft limits and handoff](URI_SCHEMES.md#trigger-drafts-from-an-import).
`StartupProfileTests`, `OnboardingImportOfferTests`, `OnboardingOutcomeTests`,
`Bartender7TriggerMigrationTests` and `ProfileImportOutcomeTests` cover these paths.
Remaining live checks include a bound and unbound relaunch and the handoff from setup
through review to an explicit apply.

On apply, `ProfileHotkeyMerge` checks the final assignment before re-registering
shortcuts. Owners changing their keys release them before either new owner tries to
register. An unchanged owner keeps its reservation during menu tracking. Recording
and disabled keys stay paused. A refused Zen shortcut must leave an icon to exit
Zen. The fake registry in `ProfileHotkeyRegistrationTests` exercises transfers,
swaps and refusals. A successful Carbon registration does not prove exclusive
ownership across applications.

## Requirements and their callers

Generated from the protocol sources. "Called from" lists app files that call the requirement on a section controller, provider or store; files under `Thaw/MenuBar/Control/` and the two store wrappers are left out. A requirement with no app caller was used only by the closed package and is a candidate to drop.

### `MenuBarSectionControlling`

Implementation: `RebrabSectionController`. 59 requirements (`roomConcealedIdentifiers` added for #132; `withheldFromPublication`, with a default, added for #309; `layoutOrdered(_:in:on:isOverflowed:)`, `cacheDidPublish(_:)`, `listingChanges` and `adoptListedOrder()` added for #61; grant-aware, token-scoped temporary-reveal methods `beginTemporaryItemReveal(_:)`, `beginTemporaryItemReveal(_:grantID:)`, `endTemporaryItemReveal(_:token:)` and `scheduleTemporaryItemConceal(_:token:)`, with defaults, added for independent overlapping-open ownership in wringer 01#9; `sectionEditRevision(for:)`, with a default, added for wringer 02#6 concealed-write staleness validation).

| Requirement | Called from (files under `Thaw/`) |
| --- | --- |
| `isOperational` | AppDelegate, HiddenItemsSnippetIntents, HIDEventManager, MenuBarItemImageCache+FailedCaptures, MenuBarItemManager+LayoutReset, MenuBarManager, MenuBarSearchItemActions |
| `revealedSection` | MenuBarItemImageCache+Reading, MenuBarItemImageCache+Recapture, MenuBarItemImageCache, MenuBarItemManager+AlphabeticalOrder, MenuBarItemManager+Cache, MenuBarItemManager+LayoutReset, MenuBarItemManager+ManualMembership, MenuBarItemManager+Moving, MenuBarItemManager+PositionWriteTrace, MenuBarItemManager+PreferredPositionTrust, MenuBarItemManager+RevealRepair, MenuBarItemManager+VisibleControlDiagnostics, MenuBarItemManager+WriteHoldSituation, MenuBarItemManager, StrandRepairPass, LeftOutMemberWatch, ControlItem, MenuBarManager, MenuBarSection, MenuBarOverlayPanel, LayoutBarKeyboard, LayoutBarPaddingView |
| `isHidingAvailable` | LayoutBarPaddingView, GroupFolders+PriorSections (a folder's restore skips a concealed target while hiding is unavailable, #291) |
| `isRestrictionApplied` | *no app caller* |
| `section(for:)` | HIDEventManager+BoundsLookup, HIDEventManager+NotificationCenter, HIDEventManager+PointerGeometry, MenuBarItemManager+ConcealedClick, MenuBarItemManager+ManualMembership, MenuBarItemManager+Moving, MenuBarItemManager+PreferredPositionTrust, MenuBarItemManager+RestrictionRepair, MenuBarItemManager+RevealRepair, StrandRepairPass, GroupFolders, GroupFolders+PriorSections, AbsentAppSiblings, VisibleOrderCompletion, MenuBarLeadingEdgeWatcher, MenuBarOverlayPanel, LayoutBarItemMenu, LayoutBarItemView, MenuBarSearchFooter, MenuBarSearchItemActions, SettingsURIHandler+Launcher, MenuBarItemRowImage |
| `isSectionHidden(_:)` | ItemHints, MenuBarSection, HeldSectionReveals |
| `isNativeOverflowActive(on:)` | MenuBarItemImageCache+Recapture, MenuBarItemManager+LayoutReset, MenuBarManager, NativeOverflowPresence. Implemented in `RebrabSectionController+Overflow` (M2 S3): it reads only caches on the main actor, the store's bar read where it speaks for the display (`MechanismPositionStore.cachedOverflowRead`; a failed or empty read is kept 400 ms and counts as known, so the probe answers) and else the chevron probe's memo, which counts as no answer after 2 s. Without a cached read that answers for the display, the memo is also no answer when the store's last good read (`NativeOverflowSignals.lastStampedRead`, a seam; each writer of `snapshotCache` stamps when the read ended, `BarObservation.Reading.finishedAt` for a shared read) ended at or after the memo's walk started, covers the display (`NativeOverflow.state(of:on:)`) and disagrees with it (`NativeOverflowSignals.probeAnswer`, #306): the look keeps what it reported and warms. A memo newer than that read is used as it is, even one that repeats older evidence (the masked sighting, the absence cooldown: #313), so the flash #306 describes can still follow it for a warm and a hold. A missing one is read again off the main actor (`warmBarRead`, the probe's concurrent sweep), at most once a second per display; the look that follows a warm never warms. Observations are per display, dropped on a display change, a MenuBarAgent restart and a stand-down (`SectionControlContext.nativeOverflowWasReset`). A change is reported after it has held 1.5 s; a pending one is rechecked at the later of `since + hold` and 250 ms on, and a recheck schedules no other. Each change of what is reported tells `SectionControlContext.nativeOverflowDidChange`, which refreshes `NativeOverflowPresence` |
| `nativeOverflowControlBounds(on:)` | MenuBarItemManager+LayoutReset, MenuBarSection. From the same answer: the overflow indicator's frames on the bar read, else the probe's |
| `beginClockActivationBridge(scope:)` | HIDEventManager+NotificationCenter |
| `endClockActivationBridge()` | HIDEventManager+NotificationCenter |
| `authoredSection(for:)` | SpaceIndicator, MenuBarItemManager+ControlItemOrder, MenuBarItemManager+LayoutReset, MenuBarItemManager+PositionWriteTrace, MenuBarItemManager+SplitApps, StrandRepairPass, SystemExtraStandIns, SystemExtraTakeoverCoordinator, NewIconSectionFollower+Live, GroupFolders+PriorSections |
| `setOverflowHiddenIdentifiers(_:)` | MenuBarItemManager+LayoutReset |
| `setOverflowHiddenItems(_:)` | MenuBarItemManager+LayoutReset |
| `overflowHiddenIdentifiers` | MenuBarItemManager+LayoutReset, MenuBarManager. Always empty while MB-OVF-002 is held: `enableMenuBarItemOverflow` reads as off (#76), so Rebrab conceals no Visible item for room |
| `resetAssignment(to:)` | MenuBarItemManager+Persistence |
| `applyProfileLayout(itemSectionMap:itemOrder:)` | MenuBarItemManager+Persistence, MenuBarManager |
| `show(_:reconcileBoundary:synchronizeOrder:)` | MenuBarManager+PolicyReveal, MenuBarSection. It records who made the reveal for its room (`RoomOrigin`, from #108's `RevealOrigin` cause that `MenuBarSection.show` passes with the reveal's display, and the attribution: a request or a hover is the user's; a scroll, a drag, Rebrab's own and a module's are not). While the user's own unlocked inline reveal of Hidden is in force (`unlockedReveal == .hidden`), with Standard hiding, the plan also conceals Visible app items to make room (`revealRoom()`, Layout › "While Hidden is shown"), before `protectingLockedOwners`; no room during a ⌘-drag (held off until a plan without it is in force), with always-show, the Rebrab Bar, a hold or Per-app chosen or in force. A gate that changes re-plans (`replanRoom`); a run only room re-plans asked for, with an unchanged effective plan, reports no change. `MenuBarSection.revealFit` takes the width room frees from the drawn row of the reveal's display (`RevealRoomRow`, cached items right of macOS's overflow button) before deciding inline or the Rebrab Bar. Room writes no order, and the repairs leave what it conceals alone
| `hideRevealedSections()` | MenuBarManager+PolicyReveal, MenuBarSection. The room ends with the reveal, and with a transition (`endRoom`: a profile apply, a layout reset, a display change, sleep, a MenuBarAgent restart, a stand-down, a relock such as a reveal lock turned on). A transition lapses the reveal's origin and drops its stored row whatever the setting is, so only a new reveal makes room again. When the plan without it fails to install, it is retried after 300 ms, 1 s and 2 s (`RoomReleaseRetry`); only then, and never while a reveal lock is configured, is the assertion dropped (`releaseRoomOutliving`, `SectionHiding.dropHiding`), which shows every concealed section, Always Hidden too, until the plan installs. While a lock is configured the retries go on every 2 s (`scheduleIfLeft(repeatingLast:)`) and fail closed: the old assertion, which conceals every locked section, stays until a release installs. A retry is a room re-plan (`scheduleRoomReplan`), so a failed one reports no hiding change; a retry an install cancelled never runs
| `revealItemTemporarily(_:)` | *no production caller*: the protocol default behind `beginTemporaryItemReveal(_:)`. Module item holds and MenuBarItemAlertRevealWatcher take their own tokens since #416 |
| `scheduleTemporaryItemConceal(_:)` | *no production caller*. HeldItemReveals' `scheduleTemporaryItemConcealUnlessHeld(_:holds:)` and `MenuBarItemManager.handBackPressReveal` were removed in #416; every scheduled conceal now names its token (`scheduleTemporaryItemConceal(_:token:)`) |
| `beginTemporaryItemReveal(_:)` | HeldItemReveals (a module's item hold keeps the token with the controller it began on, #416), MenuBarItemAlertRevealWatcher (its own token and timer, so a module's hold never cancels it, #416). *defaulted convenience* (delegates to `beginTemporaryItemReveal(_:grantID:)` with `nil`; protocol default delegates to `revealItemTemporarily(_:)`) |
| `beginTemporaryItemReveal(_:grantID:)` | AppDelegate+ModuleHolds, HiddenItemsSnippetIntents, MenuBarItemImageCache+Recapture, MenuBarItemManager+AuthorizedClick, MenuBarItemManager+ConcealedDispatch, MenuBarItemManager+RevealClickDispatch, MenuBarSearchItemActions. Appends an independent `(token, grantID, concealTask)` owner to `activeTemporaryReveals[key]` so overlapping opens keep separate lifetimes and grants; re-applies the hiding plan whenever a grant-bearing reveal joins an existing grantless reveal (`scheduleApply()`). Protocol default delegates to `beginTemporaryItemReveal(_:)`. Ending a token or concealing calls `SectionControlContext.presentationEnded(_:grantID:)` (the 1-arg `presentationEnded(_:)` requirement is removed): `AppSectionControlContext` ends only that exact grant ID and treats `grantID: nil` as a no-op so grantless reveals never revoke another open's grant |
| `endTemporaryItemReveal(_:token:)` | HeldItemReveals (a hold's release, Zen's suspend and Privacy's withdrawal end only the hold's own token, and only on the controller it began on, #416), MenuBarItemImageCache+Recapture (through `RevealCaptureSession`'s conceal step), MenuBarItemManager+PressBounds (`cleanUpOwnedPressReveal`, run by `clickConcealedItem`'s `finishOwnedPressReveal` defer), RebrabSectionController+Reveal (auto-conceal timer). Removes only `token`, ends only `token`'s owned `grantID` via `presentationEnded(_:grantID:)`, keeps the item in `presenting` while any other live reveal owner remains for that key, and re-applies the hiding plan whenever a grant-bearing owner ends while other owners remain |
| `scheduleTemporaryItemConceal(_:token:)` | AppDelegate+ModuleHolds, HiddenItemsSnippetIntents, MenuBarItemAlertRevealWatcher, MenuBarItemManager+AuthorizedClick, MenuBarItemManager+ConcealedDispatch, MenuBarItemManager+RevealClickDispatch, MenuBarSearchItemActions, each with the token its `beginTemporaryItemReveal(_:grantID:)` returned; attaches the auto-conceal task to `token`'s own reveal entry. |
| `setSectionOrder(_:for:)` | An order assigns an item never assigned elsewhere to its section, so a never-assigned item the reveal lock keeps there is held out, unassigned, and the rest of the order still lands (`RebrabSectionController+Assigning`, Carbon RC5). MenuBarItemManager+AlphabeticalOrder, SystemExtraStandIns, SystemExtraTakeoverCoordinator, NewIconSectionFollower+Live, LayoutBarKeyboard, LayoutBarPaddingView, LayoutDropCommit+Live, LayoutDropCommit |
| `setSectionOrder(from:for:)` | MenuBarItemManager+AlphabeticalOrder, SystemExtraStandIns, SystemExtraTakeoverCoordinator, NewIconSectionFollower+Live, LayoutBarKeyboard, LayoutBarPaddingView, LayoutDropCommit+Live, LayoutDropCommit |
| `sectionItemOrder` | MenuBarItemManager+ControlItemOrder, MenuBarItemManager+LayoutReset, MenuBarItemManager+ManualMembership, MenuBarItemManager+Moving, MenuBarItemManager+Persistence, MenuBarItemManager+RevealRepair, MenuBarItemManager, StrandRepairPass, SystemExtraStandIns, SystemExtraTakeoverCoordinator, AbsentAppSiblings, NewIconSectionFollower+Live, LayoutBarPaddingView |
| `sectionEditRevision(for:)` | MenuBarItemManager+ConcealedOrderWrite (per-section monotonic revision incremented whenever a section's membership or order changes in `commit(...)`, combined with per-section `ConcealedWriteTokenState` and the controller's installation (`rulesControllerInstallation`: `sectionControllerGeneration`, never its address, #488) to reject stale concealed writes before and after `itemsToPair` while preserving unrelated-section edits and remaining concealed order on cross-section drops; defaulted to `0`) |
| `assignedSnapshotTags` | MenuBarItemImageCache+Recapture |
| `effectivelyConcealedIdentifiers` | HIDEventManager+BoundsLookup, HIDEventManager+PointerGeometry, MenuBarItemManager+LayoutReset |
| `roomConcealedIdentifiers` | MenuBarItemManager+RestrictionRepair (through `visibleRepairCandidates`, `PostRestrictionCandidates`), StrandRepairPass, MenuBarItemManager+OrganizeNow. What a reveal's room conceals now (`appliedPlan.madeRoom`, #132): the repairs leave these alone, and Organize refuses while it isn't empty. Other controllers answer the protocol's default, none |
| `shouldBridgeClockActivation` | HIDEventManager+NotificationCenter |
| `setSection(_:identifier:)` | Returns whether the record holds the item in the section after the call: false first, before the lock, hide request or commit, while the saved layout is held (#474); false when the reveal lock refused it (`SectionControlContext.allowsMove`, asked about the item and every key it strands before anything else, wringer 01#7) or the spacer rules kept it. `StandInSectionControlling` returns the same, and `InertSectionController` false. SystemExtraStandIns (a placement refused doesn't take the original's slot), SystemExtraTakeoverCoordinator, AbsentAppSiblings, MenuBarManager, LayoutSectionMoveUndo, MenuBarSearchItemActions, GroupFolders+PriorSections (Folder off's restore of members that aren't running, inside the move's grant, #291; the same restore when an edit dissolves a folder's group, and its undo's reinstate, GroupFolders+Dissolve, #300) |
| `setSection(_:item:)` | Returns as `setSection(_:identifier:)` does; a refused move keeps no snapshot, and while the saved layout is held it's refused before the lock is asked (#474). A caller schedules no order apply or concealed write, and reports no move, for one that didn't land (LayoutDropCommit+Live, LayoutBarPaddingView+CrossSectionDrop, MenuBarSearchItemActions+Moving; #461's tokens). SystemExtraStandIns, SystemExtraTakeoverCoordinator, AbsentAppSiblings, MenuBarManager, LayoutSectionMoveUndo, MenuBarSearchItemActions, GroupFolders+PriorSections (Folder off's restore of running members, #291; also a dissolving edit's restore and its undo's reinstate, #300) |
| `concealTemporarilyRevealedItem(_:)` | *no production caller*: AppDelegate's module holds end their own tokens since #416 |
| `concealItemTemporarily(_:)` | *no app caller* |
| `revealTransientlyConcealedItem(_:)` | *no app caller* |
| `regatherGroups()` | MenuBarItemManager+Moving |
| `pulseRestrictionAfterReflow(liveItems:)` | MenuBarItemManager+RestrictionRepair |
| `notePreferredPositionsSelfWrite()` | MenuBarItemManager+Moving |
| `refreshHidingAvailability()` | MenuBarLayoutSettingsPane |
| `refresh(forceRestrictionPulse:forceReapply:)` | MenuBarItemManager+Clicking, MenuBarItemManager+ConcealedClick, MenuBarItemManager+LayoutReset, LayoutSettings |
| `repairGroupInvariantIfNeeded()` | MenuBarItemManager+Cache |
| `revealedSectionChanges` | MenuBarManager |
| `layoutChanges` | SystemExtraTakeoverCoordinator, MenuBarManager, RevealGate (the installed controller's, bound in `MenuBarManager.sectionController`'s `didSet`: `layoutRevision` at once, `screeningRevision` once on the next turn while a lock is on) |
| `assignGroup(_:to:atomically:)` | MenuBarManager. While the saved layout is held, a group with members is refused first (`MenuBarGroupMoveRefusal.layoutUnreadable`, #474). Asks the reveal lock about every key the move takes, stranded keys included, before any side effect (no Per-app request, snapshot or commit): atomically, one locked key refuses the group (`MenuBarGroupMoveRefusal.lockedSection`, which names no member); otherwise the locked items are skipped as hiding's are, and the lock refuses only when it keeps every item (wringer 01#7) |
| `appsHiddenBySystemSwitch` | MenuBarManager |
| `appsWithoutSystemSwitch` | MenuBarManager |
| `appsChangedInSystemSettings` | MenuBarManager+NativeHiding |
| `fileAccessDidChange()` | AppState |
| `sectionAssignment` | AppDelegate, MenuBarItemAlertRevealWatcher, MenuBarItemManager+LayoutReset, MenuBarItemManager+ManualMembership, MenuBarItemManager+Moving, MenuBarItemManager, AbsentAppSiblings, LayoutBarContainer, LayoutBarVisibilityLimit |
| `snapshot(for:)` | RebrabMenuBarBackend (`rebucket`'s concealed items), MenuBarItemManager+LayoutReset (whether the tag needs the assertion), MenuBarManager+MissingItem (the item's name), GroupFolders+PriorSections (the section of a folder member that isn't running, #291). It returns the published snapshot (RebrabSectionController+Ownerless): the ownerless copy for a concealed relaunch (#231), the snapshot with no process for a PID another app took (#263) or for a host's item whose PID isn't its host's own (#283), else the retained one. Publication lists none for a key `withheldFromPublication` names (#309). MissingItem and LayoutReset read only its tag and name, and GroupFolders+PriorSections only its section, by its tag; the copy keeps them. Through `layoutListing` (`rebucket`), a snapshot isn't kept to a running process, so Layout, Search, the Rebrab Bar, the Always Hidden panel and the Displays preview list it only while the published cache holds it (`publishedListing`, #277 and #282). |
| `ordered(_:in:)` | MenuBarItemManager+ControlItemOrder and `RebrabMenuBarBackend.rebucket`. A stable sort reads one canonical rank per item. Ties and unassigned items retain scan order, including after a title changes (`RebrabSectionControllerTests.stableRankTies`). |
| `displayOrdered(_:in:)` | MenuBarSearchItemActions |
| `layoutOrdered(_:in:on:isOverflowed:)` | `MenuBarItemManager.layoutProjected` / `layoutListing`, for Layout and Search (`DisplayedItemInventory`), the Rebrab Bar, the Always Hidden panel and the Displays preview (`ThawBarItems`), all through `publishedListing`: `layoutListing` kept to what publication published (#277, #282), with the main actor reading no running list; and for the A–Z sort (`sortListing`), profile capture and Under the Notch's Visible order, which read `layoutListing` unfiltered so a closed app keeps its slot; also the profile keeper and the automatic backups (`captureCurrentLayout`), the swap, the profile preview diff and the keeper → New Items badge path, which read it but write only profile and backup files. Once the bar has settled, the Visible items verifiably drawn on that display (`place == .bar`, not parked off the band) are listed in the order the one bar read gives, and a recorded item that isn't drawn beside its recorded neighbours; while an explicit Layout edit's apply is pending (the apply state, a short bridge and a limit) or the bar isn't known, the recorded items take the places the recorded ones hold and the folded stack takes recorded order. **Never read by a path that writes the record or the bar**: the published cache the mirror and the arrival comparison read keeps `ordered`'s order, as on main |
| `cacheDidPublish(_:)` | `MenuBarItemManager.publishItemCache` and `finishUnchangedCache`, once per accepted scan (equal cache or not): the controller reads the bar once (`DrawnObservation`, one bar read and one table read in `MechanismPositionStore.barRead`) and keeps it for the listing and for the slot an explicit edit gives an item that first leaves Visible. It also records the stand-in merge's candidates from the pass's walked items and shared read (#296, `noteStandInCandidates`), writing nothing; the merge itself is a repair work item (`commitStandInMerge`, under the origins above). On the same pass and read it notes the untitled keys no item wears (#309, `noteUntitledKeyDrift`), writing nothing |
| `withheldFromPublication` | `MenuBarItemCache.rebucketedLive` (publication, MenuBarItemManager+Cache) only: the unworn `Item-K` keys of the apps #309's detector holds drifted, less any the walk listed, get no retained snapshot in the published cache. `layoutListing` doesn't read it. Defaults to none |
| `listingChanges` | `MenuBarManager.sectionLayoutChanges` and, while open, `MenuBarSearchPanel`. When an explicit edit settles or a scan sees a different drawn order with the same item cache, Search refreshes its listing before reusing it for later keystrokes. Only views consume this signal. `layoutChanges` also calls drift correction off and reconciles the stand-ins. |
| `adoptListedOrder()` | `applyGroupOrderToLiveSections`: a group edit starts from the order Layout lists |

**Concealed order writes (wringer 02#6, #461).** `writeConcealedOrderNow` and the queued write of a manual edit
(`writeConcealedOrderForManualEdit`) check the section's revision (`sectionEditRevision(for:)`), its controller and the
write's token before the walk that pairs the members (Stage 1) and again after it (Stage 3, the last await).

- **A queued edit's write** carries a token. Its guards run before the token is issued, so a write that would skip
  never supersedes an older one, and the entry point says whether it queued. When the section changed under it, it
  drops and queues one fresh write.
- **Supersession.** Only a later Layout edit's token or an Organize undo's commit (below) supersedes a queued write.
  No writer with no token supersedes one (ArrivalPlacement, ProfileApply, Organize), and no whole new layout's commit
  does (`noteSupersedingLayoutCommitted`: a swap, profile apply, backup restore, Rebuild or reset). Under a landing a
  write may change only the arriving icon's key, so the queued edit's order would be lost (SF-1), and a commit can
  replace nothing (an inert controller, an unsaved record: #462). A queued write never writes a stale plan: Stages 1
  and 3 re-derive it, or drop it and queue one write of the current record, so after a real replacement it costs a
  redundant lane trip. Superseded writes still drain; each section has one current write.
- **Re-queue (lead sign-off, 2026-12-08).** A stale queued write is queued again from the current record, at most 3
  times per original edit (`maxConcealedWriteRequeues`). Past the cap nothing is queued; a fixed-text debug line is
  logged and the reason (`requeueCapReached`) reaches the result. A re-queued write is a Layout edit's write and part
  of no apply: it runs without the queuing writer's landing, apply report, moved items, Apple scope or spacer
  protection. This goes beyond design §4.1, which re-derives in line.
- **Direct writers** (ArrivalPlacement, ProfileApply) carry no token. They never drop because the revision moved: they
  re-derive the order from the current record and write that.
- **Ruling R (lead, 2026-12-08)** departs from §4.1 Stage 3's "drop" for those tokenless writers when a member joins
  the section during the walk. The write keeps to the members the walk paired, in the current record's order, so the
  newcomer's key isn't touched (`ConcealedOrderGuard`), and queues one record-driven token write for the newcomer's
  place. The writer is told it wrote, so ArrivalPlacement doesn't take the first icon's placement back out.
  - **Departure 1.** The newcomer's write runs outside the landing that queued it, as a Layout edit's write: the
    landing allows only its arriving icon's key and would refuse the newcomer's.
  - **The one exception to "never take the arrival back out" (lead, 2026-12-08).** If, during the same walk, a member
    leaves and another joins, so that fewer than two paired members remain, nothing is written and only the queued
    write orders them. ArrivalPlacement then sees no key written for its icon and takes it back out of the record, as
    it does when its write changes nothing. It needs two record changes in one walk of a two-member section.
- **Organize Now** reads each section's revision with the record, before it reads the bar. Its explicit-order write
  drops (`sectionChanged`) when that section moved since, and it supersedes no queued write, so a Layout edit made
  while it runs lands. Its result says a section changed underneath it (`OrganizeRun.Outcome.sectionChanged`). Its
  undo puts back values the record doesn't hold, so its commit supersedes the writes queued before the undo was asked
  for (the snapshot is taken then, before it waits for the lane). The window is an edit made while the undo waits for
  the lane: its write keeps its token, waits behind the undo (user work is served first come, first served) and then
  writes the current record, so the section ends in the record's order, the edit's. The undo's own write for that
  section isn't dropped (lead, 2026-12-08): the edit's write overwrites it.
- **A drop is reported.** A drop other than a shown section or too few members is recorded on the running
  `LayoutApplyReport` (`droppedConcealedWrites`). With no usable read it counts as `refusedRequiredOrder`, so a
  profile apply never reports success over it. With one, a dropped write planned no change to any key, so, as with a
  key that needed none (#413's N1 rule), the read's comparison of its section's row decides.
- **Tests.** In the test host, a write given no test store refuses (`refusedInTestHost`) rather than write the live
  table. Debug task-locals supply the store, the pairing and the re-queue (`ConcealedWriteSupport`).

**macOS's folded items (M2 S3).** `NativeOverflowPresence` holds, per display where macOS's overflow shows, the Visible
items macOS has folded behind its ». A listing task takes one bar read (the cached one when under a second old) and
one table read, both off the main actor (`NativeOverflowSignals.listingInputs`), and matches items one by one
(`NativeOverflowSignals.foldedListing`, which records how: `FoldedMatch.key` or `.processOnly`). An item is listed by
its key when that key, unique among the items, is in the overflow on an entry of the item's own process, nowhere on the
bar, and its process's pairing isn't in doubt (a drawn entry's `.valueMismatch`, `BarOverflow.mayBeSibling`, or an
ambiguous entry). An unkeyed item, or one whose key is in doubt, is listed by its process only when it is its process's
only Visible item and the read draws exactly one entry for that process, in the overflow, so gaining a key never makes
a listed item disappear; a shared key, a drawn key or an otherwise unkeyed identity is left unlisted. A process-only
match is for display only: it never feeds a press, a commit or a write.

A folded single-item app answers Accessibility with no items, so the walk records MenuBarAgent's entry for it as a
stand-in (`DrawnOnlyItems`), named by Layout's saved title for the app or else `Item-0`, which the store can't key.
For the folded listing only, `StandInTableIdentity.listingKey` keys such a stand-in by the order table's one key at its
location, as a fallback after the store's own resolve (`NativeOverflowPresence`, `NativeOverflowSignals.freshMatches`).
It applies to another app's walk stand-in (`Item-N` on the `Item-0` synthetic window, not a multiline-status app's),
its app's only listed item, whose process the read draws once, folded, with exactly one key at any of that entry's
locations, not named `Item-N`, and no identity conflict for it (`ItemResolver.identityConflicts`). The item keeps its
identity: the listing renames, records and writes nothing with the key. The one use of stand-in table evidence that feeds
a write is the stand-in merge (#296, `StandInMergeProof`, under the origins above): it never uses this key, and forgets a
recorded `Item-N` key only when its own count proof holds in two passes in a row. It lets Layout's out-of-room warning name the app and
"Move to Hidden" move it, which hides by app; its tile is still never pressed (no press reaches a folded item on macOS
27). A learned volatile-title app's stand-in is titled `Item` (`MenuBarItemTag.volatileTitlePlaceholder`), not
`Item-0`, so it is never keyed this way and stays process-only. A known limit: an app that isn't drawn (not running,
or hidden by Rebrab) and left a key at an executable-name location another app shares can't be seen by the identity
check.

The `foldedListing` fallback applies to every keyed item, not just these stand-ins: a keyed folded item whose overflow
entry the resolver doubts, which was left unlisted before, is now listed by its process when it is its process's only
Visible item and the read draws that process once, folded. Its tile then says to open it from macOS's » menu, and its
click is refused, as for any folded tile.

Each display's listing is current (the read covered it: its matches, and how many folded entries it couldn't name) or
unavailable (a failed listing, or a read that didn't cover it: the last matches kept for display only, aging out after
three failures); none yet, while one runs, is pending. The Rebrab Bar never says "Nothing in Hidden yet." while
macOS's overflow shows: it shows its loading row, "Can't read the menu bar right now.", or "Open the items that don't
fit from macOS's » menu." The Hidden and Always Hidden panels say "The apps in Hidden aren't running." (or "…Always
Hidden…") instead of "Nothing in … yet." only when that is true (#282, `ThawBarItems.allMembersAbsent`): a publication
exists, the section's record has members, every one is an app's key (not a host's or Rebrab's own), none is published, and
the controller's latest pass read lists none of their apps. A folder never says it. Always Hidden never looks at the
overflow flags. The Displays preview keeps its own text: it runs in the settings process, whose section controller is the
inert stub (#289). A stand-down, a display change and a MenuBarAgent restart drop every listing and any listing
in flight; a re-list queued meanwhile still runs. The presence is refreshed when the item cache is published, whenever
the controller's report changes, as the Rebrab Bar opens, and on every accepted scan that finds the cache unchanged. That
last refresh is the engine's answers alone (`MenuBarItemManager.refreshOverflowAnswer`, `refresh(displays:from:)`, no
listing): a purge (`purgeItems`, `purgeDepartedOwners`) changes the cache without publishing it,
so every later scan of that bar is unchanged (#293). The Rebrab Bar's Hidden row comes from one `publishedListing`, `layoutListing()` kept to what publication published (#277, #282).

Layout's out-of-room warning names, and its "Move to Hidden" moves, only its display's fresh keyed matches, each
checked again on a fresh off-main read (still Visible, still folded under the same key) before it commits. Of those,
it moves only an item that moving to Hidden conceals and nothing else (`HidingPlan.concealsAlone`, #180): hiding works
per app, so an item with another live item of its app (drawn and never assigned, in Visible, or in Hidden and shown
only because the app is split) stays where it is, and so does an item the section controller would drop with the
experimental system-item switch off (`canAssign(…, experimentalSystemItemHiding: false)`, as `assignGroup` checks).
The first item left says why in Layout's pill. A folded
tile's click is refused before any open method (`MenuBarItemManager.refusesFoldedClick`, #160): no press reaches a
folded item on macOS 27, and its tile says to open it from macOS's » menu. A keyed tile's menu is the item menu
(`MenuBarSearchItemActions.menu`): it ends with Open Layout Settings… and has no click, right-click or show entry. A
process-only tile's menu offers Open Layout Settings… alone. Nothing is hidden on the bar for the listing. The old "Move items that
don't fit into Hidden" setting is gone from Settings, profiles, the Bartender import and the settings URI handler, and
its key is read as off (`MenuBarEngineConfiguration.enableMenuBarItemOverflow`).

### `MenuBarBackend`

Implementation: `RebrabMenuBarBackend`. 22 requirements (`preferredMovePath`, which named a ⌘-drag fallback, is gone).

| Requirement | Called from (files under `Thaw/`) |
| --- | --- |
| `rebucket(_:hider:allowsAlwaysHidden:)` | MenuBarItemManager+Cache (publication), MenuBarItemManager+LayoutProjection (`layoutListing`, which MenuBarItemManager+AlphabeticalOrder, ProfileManager and the notch's Under the Notch read, and `publishedListing`, which DisplayedItemInventory and ThawBarItems read). The backend reads the section assignment once per pass. It reuses each walked item's canonical key to track presence and check Apple aliases. When no Apple assignment applies, `hider.section(for:)` can resolve the item again. Each concealed key the walk didn't list gets `snapshot(for:)`, the ownerless copy included. Only publication then keeps the result to running owners; `layoutListing` adds back, for each assigned key the cache doesn't hold, the retained snapshot as `snapshot(for:)` publishes it (ownerless, no-process or as it is). The A–Z sort keeps it, profile capture keeps it when `AuthoredLayout.isPersistable` does (it names a process, or it's a host's no-process copy, #283), and `publishedListing` leaves it out by listing only what the published cache holds (#277, #282: `MenuBarItemCache.publishedIdentifiers`, `keeping(identifiers:)`). Publication (`rebucketedLive`) also leaves out the keys `withheldFromPublication` names that the walk didn't list (#309, `withholding`); `layoutListing` doesn't, so capture and the sort keep them. |
| `capturableSections(from:revealedSection:)` | MenuBarItemImageCache+Recapture, MenuBarItemImageCache |
| `relocationBounds(itemBounds:windowServerBounds:)` | MenuBarItemManager+ControlItemOrder |
| `shouldRetainLastGoodCache(snapshotItems:previousCachedItems:)` | MenuBarItemManager+Cache |
| `canSynthesizeControlItems(snapshotItems:)` | MenuBarItemManager+Cache |
| `windowIDsChanged(previous:current:previousDisplayID:currentDisplayID:)` | *no app caller* |
| `layoutMembershipDiverged(savedSectionByBaseID:items:controlItems:hider:)` | *no app caller* |
| `persistLayoutSnapshot(shouldPersist:)` | *no app caller* |
| `controlItemEnforcementStrategy` | *no app caller* |
| `allowsSectionBoundaryDividerTarget(allowExplicitOptIn:)` | *no app caller* |
| `resetExecution(for:)` | *no app caller* |
| `itemCacheSignature(_:)` | MenuBarItemManager+Cache, LateLoginArrivals |
| `profileLayoutStrategy` | *no app caller* |
| `savedLayoutRestoreStrategy` | *no app caller* |
| `classifiesSectionByDividerGeometry` | *no app caller* |
| `shouldCoalesceCacheRerun` | *no app caller* |
| `usesProfileWindowIDRelaunchHeuristic` | *no app caller* |
| `canAssign(_:to:experimentalSystemItemHiding:)` | MenuBarItemManager+LayoutReset, MenuBarItemManager+Moving, LayoutBarContainer, LayoutBarKeyboard, LayoutBarPaddingView, LayoutDropCommit, MenuBarSearchItemActions, LayoutBatchMoveExecutor |
| `isProtectedAssignmentItem(_:experimentalSystemItemHiding:)` | MenuBarItemManager+LayoutReset |
| `canMoveGroup(members:expectedMemberCount:to:experimentalSystemItemHiding:isHidingAvailable:)` | LayoutBarPaddingView |
| `anchoredSystemItemsTrail(in:)` | ControlOrderRules, LayoutBarPaddingView, LayoutReorderUndo |
| `overflowOrderedVisibleItems(_:using:)` | MenuBarItemManager+LayoutReset, ControlOrderRules |

### `MenuBarPositionStoring`

Implementation: `MechanismPositionStore`. 25 requirements (`writePositions` replaced by `patchPositions` and `removePositions`; `readRawPositions` and `ownIconPlacement` added; M2 S1 added `takeSettleDeadline`, `needsFreshWalk` and `endRetry`, which other stores answer with no wait, no walk and nothing kept).

| Requirement | Called from (files under `Thaw/`) |
| --- | --- |
| `currentPositions()` | MenuBarItemManager+Moving, StoredWeights, StrandRepairEnvironment, ReducedModeInventory+Live |
| `resolveKey(for:existingKeys:positions:liveItems:)` | MenuBarItemManager+ManualMembership, MenuBarItemManager+Moving, MenuBarItemManager+PositionWriteTrace, StoredWeights, StrandedAlwaysHiddenDivider |
| `parseStatusKey(_:)` | PositionStoreHygiene |
| `isParkedWeight(_:)` | StoredWeights, StrandedAlwaysHiddenDivider |
| `move(item:to:liveItems:experimentalSystemItemHiding:)` | MenuBarItemManager+Moving, StrandRepairEnvironment |
| `move(item:to:liveItems:experimentalSystemItemHiding:mayRewriteAroundUnplaceableItems:)` | MenuBarItemManager+Moving, StrandRepairEnvironment |
| `applyOrder(desiredOrder:liveItems:experimentalSystemItemHiding:)` | MenuBarItemManager+Moving |
| `respaceOrder(desiredOrder:liveItems:experimentalSystemItemHiding:)` | MenuBarItemManager+ManualMembership, MenuBarItemManager+Moving, StrandRepairEnvironment |
| `applyOrder(desiredOrder:liveItems:experimentalSystemItemHiding:mayRewriteAroundUnplaceableItems:)` | MenuBarItemManager+Moving |
| `respaceOrder(desiredOrder:liveItems:experimentalSystemItemHiding:mayRewriteAroundUnplaceableItems:)` | MenuBarItemManager+ManualMembership, MenuBarItemManager+Moving, StrandRepairEnvironment |
| `breakTiedSiblingWeights(liveItems:)` | MenuBarItemManager+Moving |
| `moveClusterAcrossDivider(_:to:liveItems:)` | MenuBarItemManager+Moving, StrandRepairEnvironment |
| `applyControlItemOrder(desiredOrder:opaqueVisibleKeys:liveItems:)` | MenuBarItemManager+ControlItemOrder |
| `positionsDomainIsAccessible()` | MenuBarItemManager+PreferredPositionTrust, StoredWeights, ReducedModeInventory+Live |
| `readPositions()` | MenuBarItemManager+ManualMembership, MenuBarItemManager+PositionWriteTrace, PositionStoreHygiene, StrandedAlwaysHiddenDivider |
| `readRawPositions()` | MenuBarItemManager+ManualMembership (the rollback) |
| `ownIconPlacement()` | OwnIconPlacer |
| `patchPositions(_:hold:)` | StrandedAlwaysHiddenDivider, ReadOnlyPositionStore, MenuBarItemManager+ManualMembership (through PermittedPositionStore) |
| `removePositions(_:hold:)` | PositionStoreHygiene, MenuBarItemManager+ManualMembership (through PermittedPositionStore) |
| `takeSettleDeadline()` | MenuBarItemManager+SettleRetry (`SettledEdit`, through PermittedPositionStore): the deadline after which an explicit edit whose target refused as settling is retried once |
| `needsFreshWalk(for:)` | MenuBarItemManager+SettleRetry (`SettledEdit`), MenuBarItemManager+ManualMembership (the concealed order write), through PermittedPositionStore: whether an explicit edit pairs an item by position and must use a fresh walk of the bar; the edit then runs with only the walk's items as drawn (`WalkedScope`, a task local the store reads) |
| `endRetry()` | MenuBarItemManager+SettleRetry (`SettledEdit`, through PermittedPositionStore): ends a retry the caller took a deadline for, telling Layout what the first attempt refused when the retry didn't run |
| `isProvenAbsent(_:)` | *no app caller* |
| `recordAbsenceEvidence(seen:blank:)` | *no app caller* |
| `resetAbsenceEvidence()` | *no app caller* |

### `MenuBarPresentationControlling`

Implementation: `PresentationController` (S4). 9 requirements. It uses
two undocumented calls, the global preference `_HIHideMenuBar` and the notification that applies it, and reads the window
server's menu bar windows and the current Space through the CGS list and Space queries already in ADR 0014's register. All of
them are there with their fallbacks.

| Requirement | What it does | Called from (files under `Thaw/`) |
| --- | --- | --- |
| `isSupported` | true: the desktop setting can be written and the bar revealed | HotkeyAction, SettingsLink+Displays, SpacesSettingsPane |
| `revealSystemMenuBar()` | Acts only on positive evidence that the bar is hidden on the pointer's display (nothing on a display with no bar window of its own, or when the window list can't be read): warps once, then moves against the top edge (`RevealGesture`), stops when the bar shows, and a later call replaces it; needs Accessibility (logged once when it is missing); returns whether the bar is shown at the end, false when nothing was moved because the bar's state is unknown | HotkeyAction, RemoteMenuBarPresentation |
| `setSystemMenuBarHidden(_:)` | Writes macOS's own `_HIHideMenuBar` and posts `AppleInterfaceMenuBarHidingChangedNotification` (ADR 0014's register); checks the bar on screen after about 2 s (the pointer's display with separate Spaces, else the primary; not in a full-screen Space, nor a hide with the pointer in the top band or a menu of a third-party item open; a bar window belongs to a display by its top edge, shown or slid up), posts once more if it didn't follow, false if it still didn't; a newer choice supersedes the check. Never kept or replayed by the keeper | RemoteMenuBarPresentation, MenuBarHidingSection |
| `setSystemMenuBarAutoShowEnabled(_:)` | false: hover reveal has no setting | RemoteMenuBarPresentation |
| `setSystemMenuBarHidden(_:spaceID:)` | false: nothing public scopes the setting to a Space | SpaceMenuBarKeeper, RemoteMenuBarPresentation, MenuBarHidingSection |
| `setSystemMenuBarAutoShowDisabled(_:spaceID:)` | false, as above | SpaceMenuBarKeeper, RemoteMenuBarPresentation, SpacesSettingsPane |
| `setSystemMenuBarAutohideHeight(_:spaceID:)` | false, as above | SpaceMenuBarKeeper, RemoteMenuBarPresentation, SpacesSettingsPane |
| `clearSystemMenuBarOverrides(forSpace:)` | false, as above | SpaceMenuBarKeeper, RemoteMenuBarPresentation, SpacesSettingsPane |
| `setFullScreenAppearanceOnUserSpace(_:)` | false: no setting of its own | SpaceMenuBarKeeper, RemoteMenuBarPresentation, SpacesSettingsPane |

`PresentationController.supportsPerSpace` is false, and the Spaces page shows a plain notice instead of the
per-Space controls. The tests the per-Space half would have are not disabled: they never existed in this fork.

### `MenuBarItemPressing`

Implementation: `AXItemPresser`. 1 requirement (`press(_:at:mayCommit:)`; the unguarded `press(_:at:)` overload and protocol default were removed so every conformer checks commit authorization at submission; `MenuBarItemPressOutcome.wasRefused` marks a refusal before submission, and `wasDelivered` a press the app took or may have taken, which nothing may follow).

| Requirement | Called from (files under `Thaw/`) |
| --- | --- |
| `press(_:at:mayCommit:)` | MenuBarItemDirectPresser |

**In-flight revocation, off-main press execution, and positive item identity (wringer 01#9, 02#5, #399):**
- **Protected press executor (`InProcessPressExecutor`) and commit gate (`PressCommitGate`):** Live own-app (`AXPress` / `AXShowMenu`) and MenuBarAgent hosted presses run in-process on a single dedicated serial `DispatchQueue` for foreign PIDs (and `@MainActor` for `AXPrimitives.isOwnProcess(pid)`), bypassing `ThawAXHelper`'s un-cancelable FIFO press lane (whose legacy press requests now return unpressed). `RevealGate` mirrors lock switches, concrete section/item grant IDs, epochs, deadlines, layout assignment (`AppSectionControlContext.orderDidCommit`), `zenStarts`, and `isTerminating` into `PressCommitGate` (`Mutex<PressCommitSnapshot>`), and `SettingsURIHandler.admit(forDispatch:...)` carries a route-bound `DeputyAdmission` (`SettingsURIDeputyGrants` instance + epoch) across async handoffs.
- **Hosted bar reads (`InProcessPressExecutor+BarReads`, `BarReader`, #456, #438):** MenuBarAgent's bar and its children are read strictly: an AX error on either ends a hosted press as `.notDispatched`. The identified hosted press (`pressHostedItem`, `resolveHostedChild`) refuses (`.identityUnverified`) when its child's label can't be read. The process-scoped press (`pressHostedItemByProcess`, the lock-free `rebrab://proxy-press?bundle=X`) ends as `.notDispatched` when any child's PID can't be read, since that child could be the source's first and skipping it could press another of the app's items; otherwise it tries the source's children in bar order, and the first list that accepts takes the press. In both, a child whose own children can't be read is pressed alone, and the debug line saying so is logged only when the press reaches that child (`childrenUnread`): after the identified press's identity check passes, or when the process-scoped loop reaches its list. A refused or unreached child logs nothing.
- **Grant lifetime and epoch rules:** An authenticated Touch ID / password grant receives a single absolute 5-minute deadline from the authentication completion timestamp (`authenticatedAt + 5m`, shared across every coalesced waiter on that prompt); nothing extends it, and it may outlive an in-place open (`revealToken == nil`) until that deadline. Waiters join a pending prompt only when both `securityGeneration` and `zenStarts` match the prompt's snapshot. `securityGeneration` changes only on security/lock events (`relockAndHide`: screen lock, sleep, session switch, lock turned on), which revoke every grant at once; single-grant expiry (`expire()`) ends only the expired grant without changing `securityGeneration`. `PressAuthorization` captures `zenStarts` unconditionally at admission so any subsequent Zen start refuses the press regardless of concealment changes. Derived no-prompt grants (`admitItemPress` covered branch, `beginPresentationClick`, `#if DEBUG` `noteOpening`) cap at the earliest covering grant's deadline and end with their presentation or unpresented open; removing the last active grant for a key (`endItemGrant`) immediately re-schedules hiding (`sectionController.refresh()`), and token-specific cleanup ends its own token independently of separate module holds. Covering sections follow `RevealLockOwners.coveringLockSections`. Test-only seams added or touched by this PR (`ConcealedPress`, `EventTap.invokeCallbackForTesting`, `InProcessPressExecutor.onEnqueuedForTesting`, `AXItemPresser.performActionOverride`, `ClickAim.pointOverride`, `ActivateMenuBarItemIntent` `trustOverride` read, `AppDelegate.proxyPress` compatibility shims, and `RevealGate` `unlockingItem`/`noteOpening`/`admitsPress`) are fenced under `#if DEBUG` and absent from Release.
- **Physical OS submission boundary:** Rebrab re-verifies authorization at every async handoff, on press-queue entry, immediately before `AXUIElementPerformAction` (`AXPrimitives.press(..., mayCommit:)`, `AXItemPresser.press(_:at:mayCommit:)`), after `verifiedClickAim` AX reads (before spending `SyntheticClickBudgetStore` or warping the pointer), after pointer settle, and inside `makeEntryEventTap` both before AND after the required synchronous `verifyIdentity` check (`MenuBarItemManager.handleEntryMarkerPost`). The synthetic click point (`ClickAim.point(for:)`) is resolved once inside `verifiedClickAim` and reused verbatim across warp and `CGEvent.menuBarItemClick` without recomputation. Matching session mouse-up releases post synchronously on the mouse-down submission path (`afterPost`, independent of exit-marker completion), followed by a bounded routing settle before `withPointerParked` restores the cursor. A barrier acknowledgment failure after mouse-down submission throws `EventError.clickSubmittedAcknowledgmentLost` (never retried inside `runSyntheticClickAttempts`, and mapped by `attemptRevealSyntheticClick` / `finishConcealedAttempt` to `.completed(reactionObserved: false)` so the outer concealed-open plan never dispatches a fallback method); if authorization ended before completion, `EventError.authorizationRevoked` is thrown after releasing mouse-up. Once macOS accepts `AXUIElementPerformAction` or `CGEvent.post`, asynchronous kernel and target-app delivery is outside userspace control.
- **Positive item-identity boundary (`PositiveItemIdentity`, `AXStatusItemMatch`, `AXStatusItemMatch+HitTest`, `AXStatusItemMatch+HitTestWalk`, `AXStatusItemMatch+InTapVerification`, `MenuBarItemDirectPresser+AimVerification`, `DrawnItemFrame`):** Press resolution requires positive identity across fresh item reads (`ClickBoundsRead.currentMatch` preserving newly observed siblings and sibling AX frames), settled MenuBarAgent drawn frames (`hasKnownSiblings: true` refuses absent/unsettled reads and any drawn seat agreeing with a sibling's AX frame), own-app extras bars (`MenuBarItemAXProvider.resolvedIdentityTitle`, with strict label reads refusing on any AX error while menu-bar listing keeps lenient per-field `AXRawElementLabels.extract`), direct and synthetic hit-test elements (`AXStatusItemMatch.inspectHitTestNode` requiring a confirmed `AXMenuBarItem` / `AXMenuBar`-child container, owner-PID child filtering in shared bars, `CFEqual` container-in-bar membership matching the uniquely selected bar child, every present explicit stable identifier across expectation/aim-pin, container, matched bar member, and leaf compared before volatile-title or text comparison, container-over-leaf precedence refusing any conflicting explicit leaf label, and live parent-bar uniqueness verification), and MenuBarAgent hosted children (single child per PID with strict label reads and no contradicting label). The in-process executor's own-app and hosted bar paths read children and child PIDs strictly through `InProcessPressExecutor.BarReader`: an AX error on the bar's children or a child's PID is `.notDispatched`, never an empty bar or another process's child. An AX error on an identified hosted child's own children presses the child alone and logs it at debug level, since those children only refine which element takes the press. The process-wide system-wide AX messaging timeout is configured once at launch (`0.25 s`, in the app, Settings process, and `RebrabAXHelper`) and never mutated per call. Synthetic clicks check Accessibility trust and run `AXUIElementCopyElementAtPosition` only in the aim and post-settle phases (requiring `CFEqual` container continuity between aim and post-settle; unanswered or unconfirmed hits refuse since Rule A sole-item fallback is removed from PR 1). Each aim or post-settle walk runs under one overall deadline (`aimWalkTimeout`, 1 s) on top of each read's 0.25 s limit and refuses, logging that it ran past the deadline, once it passes. The aim phase also answers whether the owner PID runs the item's own app (`NSRunningApplication`, through `runningBundleIdentifier(of:)`) and carries the answer in `VerifiedAimElement.ownerIsSameApp`, so the tap makes no process lookup. Inside `makeEntryEventTap`'s mouse-down gate, `AXStatusItemMatch.verifyContainerInTap` runs only per-element reads under one absolute 50 ms deadline (re-arming `AXUIElementSetMessagingTimeout` to the remaining time before every AX message, declining below the 5 ms floor without rounding up, failing closed on setter errors, reading `AXFrame` in one message and re-arming `AXPosition` / `AXSize` only when `AXFrame` is unsupported), verifying owner PID, X+Y frame containment, confirmed container role/parent, live `CFEqual` bar membership, and explicit-first labels. Generic (`Item-N`), volatile-title, collapsed-placeholder, and duplicate-title multi-item ambiguity is checked before `(windowID, tag)` matching; stale 30-day `record.assignment` keys, ownerless snapshots, and prior PIDs are excluded from `hasKnownSiblings`. Unverified presses fail closed with `.identityUnverified` (privacy-safe notice for interactive triggers, error outcome for external callers) without pressing a neighbor; automatic move guards continue using `MenuBarItemManager.moveGuardBounds`.

### `MenuBarLayoutPlanning`

Implementation: `RebrabLayoutPlanner`. 10 requirements.

| Requirement | Called from (files under `Thaw/`) |
| --- | --- |
| `isEligibleForSectionOrder(_:section:)` | MenuBarItemManager+Moving, VisibleOrderCompletion |
| `liveOrderSatisfiesDestination(items:item:destination:experimentalSystemItemHiding:)` | MenuBarItemManager+Moving, RebrabLayoutPlanner (`visibleControlRestoreMove`). Enforces seated-endpoint geometry (`isSeatedOnBar`, 2D display containment + `MenuBarItem.maxBarBandMidY`, rejecting `x == -1`, off-band parked coordinates, and zero-width endpoints except unparked collapsed section-boundary dividers as targets) and same-bar verification, while keeping `liveOrder`'s peer filter unchanged and retaining off-band parked peers in `between`; `preparePostBufferMovePreflight` refreshes `liveItems` and re-resolves `destination` whenever `waitForMoveOperationBuffer()` suspends or `layoutPublication.generation` advances (wringer 02#7). |
| `achievableOrderSegments(items:desiredOrder:experimentalSystemItemHiding:)` | SectionMovePlanning, LayoutBarPaddingView |
| `nextAchievableOrderMove(items:desiredOrder:experimentalSystemItemHiding:)` | MenuBarItemManager+Moving |
| `achievableDestination(items:item:desiredOrder:experimentalSystemItemHiding:)` | LayoutBarPaddingView |
| `visibleControlRestoreMove(items:desiredOrder:experimentalSystemItemHiding:)` | MenuBarItemManager+LayoutReset |
| `liveOrderSatisfiesSectionBoundary(items:item:section:controlItems:experimentalSystemItemHiding:)` | MenuBarItemManager+Moving, MoveTargeting, StrandSelection |
| `sectionBoundaryDestination(for:controlItems:missingAlwaysHidden:)` | MenuBarItemManager+Moving, StrandRepairPass, SectionMovePlanning |
| `dividerMoveDestination(items:sectionAssignment:controlItems:experimentalSystemItemHiding:)` | MenuBarItemManager+ControlItemOrder, MenuBarItemManager+Moving |
| `orderDescription(_:)` | LayoutBarPaddingView |

**Scan-driven not-shown streaks and first-seen quit rejection (wringer 02#8, 02#9):**
- `itemCache.didSet` prunes departed tags from `notShownStreaks` and `itemsNotShownOnBarTags` (`pruneItemsNotShownOnBar()`) without advancing streaks. Streaks advance only via `advanceItemsNotShownOnBar(using:)` once per accepted fresh, trusted, non-`observationOnly` scan whose live Accessibility trust stayed unchanged since scan start (`isLiveTrustUnchanged(since:)`), using only the scan's fresh Visible items (excluding retained snapshots).
- Every purge path (`purgeItems`, `purgeNoProcessCopies`, `purgeDepartedOwners`) and every tracked-app quit invalidates `layoutPublication`. `RecentQuitLedger` (bounded 128-event ring, failing closed on ring overflow and keeping PID-bearing quits distinct from new-PID bundle relaunches) rejects stale scans at publication when a first-seen candidate owner quit after the scan's liveness snapshot was read, without restarting scans for unrelated background helpers. Discarded scans clear `BarReadRecord.Pass.read` before `cacheCycleState.note` and leave `cachedItemPIDs` untouched.

### `MenuBarItemSpotlighting`

Implementation: `PresentationController` (S4): `MenuBarItemSpotlightOverlay`, the menu bar overlay panel (nonactivating, click-through, hidden
from captures, registered as an overlay while up) over the item's frame. An item is named by its identity (`MenuBarItem.uniqueIdentifier`,
compared in canonical form), not its title. It is outlined only if `SpotlightSource.drawnItems` keeps it: MenuBarAgent's bar read places it
on the bar (`MechanismPositionStore.drawnFrames`), it isn't concealed (`effectivelyConcealedIdentifiers`) or in `itemsNotShownOnBarTags`, it
isn't a control item, a system clone, a parked, phantom or sliver frame, and its display's bar is positively drawn
(`isSystemMenuBarDrawn() == true`; an unreadable window list outlines nothing). The outline is at the frame the bar read gives the item, never
the walk's, and that frame must be on a display whose bar is positively drawn. The frame is taken by a key only when the key is certain, by a
MenuBarAgent item's AX identifier, a pinned Control Center control's without its instance UUID, or a Live Activity pill's (exactly one drawn
entry has it, right of the overflow edge), or by the one drawn item of an app's process when it sits right of the overflow edge; anything else is
refused. An app's keys are judged by owner. With as many table keys as drawn items the resolver pairs by rank, which stays unless an
item on the bar has a table value another of the owner's keys shares (the tie is broken by key name). With a different number it pairs
by exact value, then nearest, and one visible item of the owner without a key or paired by nearest value (`.valueMismatch`), or an
overflowed one with no place in the overflow chain, refuses every frame of that owner: an item moved next to an unmoved sibling lands
on the sibling's old value, so even an exact match may be the sibling's until MenuBarAgent rewrites the values. Still not caught, until
it does: the moment between a write and the redraw, an item leaving to the right of same-width siblings, which then sit exactly on the
old values one slot over, and a move that lands an item on a sibling's old value while the displaced sibling lands on a stale key's;
one read can't tell these from a normalized bar. Refused though correct, and failing closed: a sibling MenuBarAgent rewrote onto a
hidden item's stale value is left without a key and refuses its whole owner while that tie stands. An app with several `Item-N` items whose values aren't the drawn
distances (after Rebrab writes an order, say) has no outline until MenuBarAgent rewrites them; letting the spotlight's read keep an
observation is a follow-up. A MenuBarAgent entry of any kind but an app's status item or the chevron counts as a pinned control's, since
the reader's kind for a real one hasn't been seen. A Live Activity pill is outlined only while no chevron shows: with one, the pill sits
left of the edge and is refused (it is not in the overflow, so this is a limit; whether a pill left of the chevron is drawn is a
follow-up to check live, and `.liveActivity` would then be exempt from the edge in `place` and `drawnFrame`, as
`ItemResolver.isInOverflow` does). Lighting an item that is already lit returns at once and reads nothing (the next tick, about
half a second later, judges it). With no bar read, or no table read (which needs the table grant), nothing is outlined: every item counts
as overflowed. The bar's Accessibility walk runs off the main actor and is cached for the resolution that follows it, which, with the
table read, runs on the main actor. The inputs are read each time and installed by `AppState.installPresentationInputs()`, called from
`MenuBarControlSession.start`.
While an outline is up, and only then, the controller judges it again at each display and Space change, at
`AppSectionControlContext.hidingDidChange()` (`MenuBarPresentationProvider.spotlightInputsChanged()`) and about every half second: a read that
lacks the item puts the outline out at once, one with no bar read is let go once, and each judgement has its own generation so a slow one is
dropped. 3 requirements.

| Requirement | Called from (files under `Thaw/`) |
| --- | --- |
| `isSupported` | *no app caller* |
| `setItemSpotlighted(_:forItemIdentifier:)` | ItemSpotlightTracker (Layout tiles), SearchSpotlight (Search) |
| `clearSpotlight()` | SearchSpotlight |

### `MenuBarChevronProbing`

Stub: `UnavailableChevronProbe`. 2 requirements.

| Requirement | Called from (files under `Thaw/`) |
| --- | --- |
| `detectChevrons(in:additionalOwnerBundleIDs:)` | *no app caller* |
| `readOverflowChevrons(in:)` | MenuBarItemAXProvider |

### `MenuBarModuleDirectory`

Stub: `UnavailableModuleDirectory`. 1 requirements.

| Requirement | Called from (files under `Thaw/`) |
| --- | --- |
| `governableMenuExtraTitle(forItemIdentifier:)` | MenuBarItemManager+LayoutReset, LayoutBarContainer, LayoutBarItemInspector |

### `MenuBarItemSessionTracking`

`PresentationController` answers false to all of it. 3 requirements.

| Requirement | Called from (files under `Thaw/`) |
| --- | --- |
| `startTracking(itemID:)` | *no app caller* |
| `stopTracking(itemID:)` | *no app caller* |
| `navigate(_:)` | *no app caller* |

### `MenuBarObservedOrderAdopting`

Implementation: `RebrabSectionController`. 1 requirements.

| Requirement | Called from (files under `Thaw/`) |
| --- | --- |
| `adoptObservedOrder(_:)` | MenuBarItemManager+Persistence |

## What M1 turns on, and what is still off

### On

- **Hiding (Standard, the default).** Items in Hidden and Always Hidden are hidden by
  app through an assessment-mode assertion; an app with any item in Visible stays on
  the bar. Clicking Rebrab's icon, hover, scroll and click reveals, auto-rehide,
  section hotkeys and the Clock bridge drive `show`/`hideRevealedSections`; each
  change installs a new assertion before invalidating the old one.
- **Bar at the pointer.** `HotkeyAction.toggleThawBarAtPointer` passes
  `SectionShortcut.barAtPointer` through `MenuBarSection.toggle` and any unlock retry.
  It closes a Hidden section panel, but replaces an inline reveal with a panel.
  An opening needs the Hidden toggle enabled and hiding available. After any unlock it
  resolves the pointer’s display, opens the Bar with keyboard navigation and overrides
  placement for this showing. A refused opening never falls back to an inline reveal.
  Ordinary section shortcuts still follow the display and hotkey preferences.
  `ThawBarPointerPlacementTests` and `RevealLockTransitionTests` cover the distinction.
  A physical key press and moving between displays during unlock still need a live check.
- **Per-app ("Native") hiding**, opt-in: the switch asks for Control Center's file
  when this build has no grant, then flips `trackedApplications` through the journal.
  Apps without an entry stay visible and are reported (`appsWithoutSystemSwitch`).
  Leaving Per-app requires a usable grant. Its journal is replayed after switching modes,
  keeping concealed apps off until Standard confirms its assertion.
  Without a usable grant Per-app can't run: at its start (`NativeAppHidingExperiment.enable`; at launch the grant isn't
  asked for and the mode is left as it was) or at a pass (`MenuBarMechanism.applyPerApp`, a grant that lapsed or went).
  Each says so in the log once per change (`PerAppFallbackLog`, #274), with the reason's category only: no grant, a
  grant that no longer works, or the list readable but not through a grant. Never a path or the grant's text.
- **Present.** Search, the Rebrab Bar and `reveal-item` show one hidden app
  (`revealItemTemporarily`), press its item through AX, and conceal it again once its
  menu has closed.
- **Ordering.** Layout drags, keyboard moves and "Move to" write the table through
  `MechanismPositionStore` with this build's table grant; Thaw's move pipeline checks
  the result through AX. Without the grant, Layout says moving needs it.
- **Inventory.** Drawn items plus the controller's retained snapshots of concealed
  items (saved across launches), rebucketed by assignment. Since M2 the walk adds an
  app's items behind macOS's overflow under the order-table keys its visible items leave
  (`OverflowedItems`, `MenuBarItemAXProvider+TableListed`), and, with the Control Center
  grant, running apps `trackedApplications` switched off, parked off the bar so Layout
  lists them as not shown. Each file is read only with its explicit grant. Items listed
  only this way are never placed by new-item placement. They keep their assignment in
  the hiding plan, except a switched-off app's item in a concealed section, which macOS
  doesn't draw anyway (`hidingAssignment`). A listed item is known by its window ID and
  the frame it was listed at, so one that draws again counts as drawn.
  - **A concealed relaunch (#231).** A Hidden app that relaunches while Standard's assertion leaves it out registers
    its item with no Accessibility extras menu bar, so the walk can't list it. It owns no WindowServer windows either:
    on 27.2 MenuBarAgent draws every item. Its retained snapshot names the process that quit, so publication published
    nothing for it until an inline reveal of its section drew it and let that reveal's walk list it (574 ms in the live
    look). Since #262, publication lists it from that snapshot with no process, an ownerless snapshot
    (RebrabSectionController+Ownerless). That happens only while all four hold: the snapshot's process isn't the one
    running, the app is concealed (#246's `concealedBundleIDs`), exactly one copy runs, and the walk didn't list the
    key. The login case, a snapshot an earlier run saved, is one of them.
    - **Where the snapshot comes from:** `retain` runs at every application, and refreshes snapshots there. Since the live
      check of #262, every publication (`cacheDidPublish`) also fills the gap (`retainMissing`): an assigned item with no
      snapshot gets one, and no other changes, so a title that changes doesn't save the store at every read. The check's first run found none: GE1 was assigned Hidden before launch with an
      empty store, the launch's applications all ran before the first walk listed it, the hider's later re-assertions
      don't run an application, and once concealed no walk listed it again.
    - **What it reaches:** what a concealed app's live snapshot already reaches, and no more.
      - **Listed in:** Search, the Rebrab Bar, the Always Hidden panel, Layout and a trigger's item list, while
        publication publishes it: every list holds only what the published cache holds (#277, #282; a trigger's list and
        `list-items` read `DisplayedItemInventory` since #390, the same items `managedItems` holds, in Layout's order). `launcherItems`
        gives it its identity's bundle, so a trigger finds it by app, and `reveal-item` holds it by ID.
      - **The prune date:** it dates its retained entry as a live concealed snapshot does (`noteRetainedItemsSeen`), so
        the entry isn't pruned while its app runs.
    - **What it doesn't reach:**
      - the retained store (`retain` skips it), the saved-order mirror and a profile capture (`AuthoredLayout.isPersistable`
        needs a source PID);
      - the concealed order write (`writeConcealedOrderNow` pairs `concealedOrderPairing`, which leaves it out, so its
        table entry keeps its value);
      - moves (seating is off under Rebrab, and Layout moves only drawn items);
      - the partial-walk merge (`mergingLiveCachedItems` drops it);
      - a settle's sample (`reattachedBundleIDs(in:)` leaves it out, and `SettlingSourcePIDs.unresolvedCount` ignores PID 0).
    - **Where it has no process to ask:** a menu-open check (`AppSectionControlContext.menuOwners(of:)`) asks for any
      open menu, as for an item no longer listed, and the Layout editor reads its app by bundle
      (`LayoutItemAppDetails.ownerlessApp(of:)`), so it reads as running while its app runs.
    - **A press** resolves the one running process (`ItemOwnerLookup.resolving`, which skips terminated processes) and
      is refused if none or two run. After the present it presses the app's item read afresh under the same key, never
      the copy's old frame; with none, nothing is pressed. A right click's menu shown in place (`.showMenuInPlace`)
      goes through the same read since #283 (`showConcealedItemMenuInPlace`); before, it was shown at the copy's old
      frame.
    - **A launch settle** can't re-pair the item, and #246 has the settle skip such a launch, as a spacing wave's settle
      skips an app concealed throughout the wave (#255).
  - **A reused PID (#263).** A retained snapshot's PID counts as its process only while the app at that PID files its
    items under the snapshot's namespace, by the walk's mapping (`MenuBarItemAXProvider.namespace(forBundleIdentifier:localizedName:)`).
    The PID checked is the one the walk took the namespace from, `sourcePID ?? ownerPID`, so an item in its app's
    namespace with its host as owner is checked by its source. After a reboot, or once enough processes have started,
    another app can have it.
    - **At publication** (`RebrabSectionController.published(_:)`), such a snapshot gets its ownerless copy when #231's
      conditions hold, else it's published with no process (`withoutProcess`). That's not how a quit process is
      treated: the liveness check (`retainingRunningOwners`) drops a snapshot whose PID is gone, but keeps a no-process
      one while its app runs. So it's listed while its app runs and an unrelated app holds its old PID, and drops out
      once that PID is freed. Before, the reused PID kept it as live whether its app ran or not. A press resolves the
      app's one running process, or is refused.
    - **An app with no bundle ID** (a name namespace) has nothing the liveness check can keep it by, so with a reused
      PID it's dropped until a walk lists it again. That's the safer way to be wrong.
    - **A PID with no running app,** or whose app has quit, is gone, as before: the snapshot is published as it is and
      the liveness check drops it.
    - **Hosts are judged by their host (#283).** #263 exempted hosts, so a host's snapshot whose PID had died dropped
      from every list after a host restart or a reboot, and one whose PID another app took was trusted, so a press
      could reach that app.
      - **The rule** (`RebrabSectionController.isJudgedByItsHost`, `published(_:)`): a snapshot whose tag is a host's
        (`isSystemItem`), but not Rebrab's own (`.thaw`) and not a generic MenuBarAgent title (`Item-N`), and whose
        `sourcePID ?? ownerPID` isn't a process of its namespace by the pass's one read, is published with no process
        (`withoutProcess`). That covers a PID that's gone (a host restart, a reboot), another app's (reused) and a
        client's (the walk files a hosted element with the element's PID). #231's concealed branch runs first, for hosts
        too, and gives the same copy. The liveness check then keeps it while the host's bundle runs.
      - **By tag.** A Rebrab item the walk filed under MenuBarAgent (`dropDuplicateMenuBarAgentRevends` keeps that copy
        when Rebrab's own bar doesn't answer) is judged as MenuBarAgent's.
      - **Left out:** Rebrab's own namespace, because the plan never hides Rebrab's items and every walk answers them
        in this process, so a `.thaw` snapshot is asked for only for a key that no longer exists; and a generic
        MenuBarAgent title, which is transient and unmanaged only while it names a process
        (`MenuBarItem.isTransientControlCenterItem`), so a copy with none would become managed. For SSMenuAgent and
        screencaptureui the rule is inert (fixed anchors, never hidden). A GamePolicyAgent copy is dropped by the
        liveness check, as its gone PID was before: its namespace is a name no running app reports as its bundle ID.
      - **At publication, not in the liveness check:** every press aims at `ItemOwnerLookup.pid(for:)`, which takes any
        positive recorded PID, so keeping the snapshot at the liveness check would keep the reused PID.
      - **A press** of any host item (`MenuBarItemManager.isHostItem`, by tag, not Rebrab's own), with a process or
        without, reads the host afresh and presses only the live item it lists under the same key (`exactPressTarget`),
        left click and right click (`showConcealedItemMenuInPlace`) alike; with none, nothing is pressed, and a right
        click goes on to `.revealAndClick`, which reads by key. The host seats its other modules where a hidden one was,
        so the old frame can be a neighbour's. A copy resolves the host's one process, or the press is refused. The cost
        is one read of the host per press.
      - **What else reads its PID:** the menu-open check asks for any open menu (`AppSectionControlContext.menuOwners`);
        the Layout editor's "Running" line reads the host's bundle (`LayoutItemAppDetails.ownerlessApp(of:)`), so it
        says the host runs even when a client that went away was the item's;
        `rebrab://proxy-press` never counts it as the candidate of the app at its old PID
        (`AppDelegate.proxyPressCandidates`); Search and Layout show no app subtitle for it
        (`MenuBarItemDisplayName.ownerName` reads the PID), where a reused PID named the wrong app; an opened item's
        picture is keyed by the PID (`MenuBarItemImageCache+OpenedItemCapture`), so it has none until a walk lists it.
        The saved-order mirror, a profile capture and a backup keep it (`AuthoredLayout.isPersistable`), so a hidden
        module keeps its section after a reboot; the concealed order write leaves it out (`concealedOrderPairing`), and
        `retain` never stores it, so the store keeps the walked PID.
      - **The residual.** The copy leaves only when a walk lists its key again or the user moves it to Visible in
        Layout (publication adds a snapshot only for a key outside Visible). The 30-day prune never reaches it: the copy
        counts as drawn, so its date is refreshed at every application, and its owner, a host, is always installed. Not
        making the prune reach it is deliberate: a hidden module is never walked, so the prune would delete the user's
        real placements. So an item that went away while hidden (a module macOS dropped, a client that quit) stays
        listed, unpressable, until then; before, it left at the next host restart. A frameless client element the host
        parks, which `pressHostedItem` reached by the client's PID, can't be pressed: the host's fresh read doesn't list
        a child with no frame. No client-hosted element has been seen on 27.2; the restriction-scene probe
        (`diagnosticRestrictionSceneProbes`) logs MenuBarAgent's children with their PIDs, and a guarded hosted
        fallback would be its own change.
    - **One read per pass:** the running apps are read once per cache pass, off the main actor
      (`RunningApplicationSnapshot`, with `namespacesByPID`). The pass hands that read to the controller before it
      rebuckets (`MenuBarItemCache.rebucketedLive` → `noteRunning`), and the liveness check uses the same read, so a
      snapshot's PID and its liveness are judged at the same instant. Outside a pass (a reset, the missing-item message,
      `layoutListing`), `snapshot(for:)` uses the latest pass's read. The controller never reads the running list
      itself; before the first pass it publishes every snapshot as it is. `layoutListing` isn't kept to running owners,
      so Layout, Search, the Rebrab Bar, the Always Hidden panel and the Displays preview list only what the published
      cache holds (`publishedListing`, #277 and #282), and list nothing retained before the first pass; the A–Z sort and
      profile capture read it unfiltered. The main actor reads no running list for any of them. Since #282,
      `rebrab://move-item` (`LayoutBatchMoveExecutor`) reads the same set, so it refuses a concealed, running app's item
      that the published cache doesn't hold yet, which it accepted before.
      - **The windows.** The published cache is current to its last pass and to a quit's purge:
        - **A no-process copy after its app quits** leaves in the quit's change when the latest pass read shows no other
          copy (`NoProcessCopyPurge`, in `runningApplicationsChanged`, with no new read: the change's own `launched` list
          and the latest pass read, and nothing for a host's namespace). Otherwise it leaves at the next successful full
          read: about 1 s after a quit that purged something or touched a tracked app, otherwise at the 3 s tick (±0.3 s),
          and longer if a pass fails, the tick rests, or the cache changed mid-read (up to the 30 s backstop). No hard bound
          is promised. Until then a press is refused (`resolvedForClick`), and a drag or a move writes only that app's key.
        - **A host's restart:** MenuBarAgent's own quit, and a PID that quit and started again in one change, are left out
          of `purgeItems`, so those items stay listed until the tick. Since #283 nothing of the host's leaves at the tick
          either: a pass that reads the new host publishes each unwalked item with no process, and a pass that reads no
          host drops it for that pass only.
        - **A record change between passes:** a profile or reset that assigns a retained key to a section shows it one
          pass later.
        - **A snapshot whose PID another app took after the last pass** isn't listed (the old main-actor read kept it).
      - **What stays a read of the running apps:** the Layout editor's "Running" line (`LayoutItemAppDetails`, which asks
        the item's own application, or an ownerless copy's app by bundle) and the Layout tiles' icons
        (`LayoutOpaqueSlot`, which `LayoutBarContainer` refreshes when the running list changes). Neither decides what is
        listed.
    - **A press** gets items from the published cache, so a reused PID reaches it already cleared: `ItemOwnerLookup`
      resolves the app's one running process, or none, which a click refuses (`resolvedForClick`). The press doesn't
      check the namespace again. The race left is between the publication that listed the item and the press: its app
      quits and another app takes the exact PID, which needs the PID counter to wrap.
    - **Not covered:** a PID reused by another copy of the same app passes the check, since the app at that PID files
      its items under the same namespace. That's #231's condition 1 (`ownerless(for:runningPIDs:concealed:)`): the
      copy at that PID is the app's running process.
  - **An app the walk didn't ask.** The walk's reads take slots (`MenuBarItemAXProvider.walkSlots`, ThawConcurrency's
    `OwnerSlots`): 8 shared, and 2 kept for the required owners of a move, a click or an appearance read. A slot is held
    until its read returns, and an app has one read at a time. An app that gets no slot before the walk's deadline, or
    whose last read hasn't returned, isn't asked (`ProbeOutcome.notAsked`): no strike, no late answer, nothing recorded,
    and it keeps its place in the rotation.
    - **Its items** stay listed with the geometry they had, and are never purged.
    - **Unless it's required** (a control, or an app the request names), it's excused as a slow owner is: the move
      inventory and the pass's completeness pass it, and coverage counts it skipped. With items, the pass is steady but
      not fresh, so it's observation-only, and nothing writes the saved-order mirror or the record because of it. A
      required app that isn't asked leaves the pass incomplete, as one that wasn't read always did.
    - **A read that outlives its lease** (its 400 ms budget and 2 s more) gives its slot up once and is parked, up to
      16. Its app is in flight in the slow-responder ledger, so no walk reads it until the parked read returns.
- **⌘-drag.** Within a section, the order the bar was seen in is adopted
  (`adoptObservedOrder`). Across a divider, the grabbed item takes the section on the side
  of the Hidden divider it was dropped on (`ObservedMembership.dropMoves`), read against
  Rebrab's own divider keys. Thaw's other readings of sections from positions (Manual's
  adoption without a drag, strand repair, the move-landing weight check) are off under
  Rebrab's controller (`MenuBarItemManager+RebrabRules`). On a full notched bar the
  divider can sit under macOS's overflow button during the drag; Layout and Move to
  change the section there (ADR 0014, M1 notes).
- **Restore.** "Restore Original Layout and Quit…" (Layout options, the icon’s menu and the
  empty-space menu) asks for confirmation before removing Rebrab's hides and putting the
  order back from the journal. Both menus use `MenuBarControlSession.restoreMenuItem()`.
  They check for journaled work and idle maintenance both before and after confirmation. Restoring
  the order can undo subsequent manual moves. The host checks coexistence after confirmation and
  again under the lock before restoring tracked switches and order, including retries. Unresolved
  tracked entries keep the app open so the user can review the settings and retry. Only that
  action runs this restore; a plain Quit leaves the journal as it is. The order part
  needs a bar read that lists items (#55): while macOS auto-hides the menu bar, or on a
  failed read, it writes nothing and keeps the journal (`RestoreReport.barUnreadable`),
  and Rebrab stays running and says how to show the bar. The journal is cleared only
  once AX confirms the drawn order, a retry with nothing left to write included: it
  checks the snapshot's keys against the table first (#65). A previous
  session's Per-app hides are replayed at launch. `--restore-per-app-hides` forwards to
  a running instance of the same build (`RestoreFlag` accepts only a separate non-child
  process of this build or same-team `rebrabctl` with a non-empty team ID and an exact
  single `build` query item).
- **Coexistence.** While Bartender, Thaw or another Rebrab build (or the mechanism
  CLI's holder) runs, Rebrab stands down: no writes, no assertion, and Layout says
  why and offers to quit the other app. Those three share Rebrab's mechanism and order
  table, so this is the whole rule (`ConflictingAppDetector.sharesMechanism`). Every other
  known manager (Ice, Hidden Bar, SaneBar and the rest of `knownConflictingApps`) gets only
  the launch alert: its "Continue Anyway" is the person's explicit choice, and Rebrab keeps
  hiding. Bartender (any edition, Setapp's included) and every Thaw build are in both lists.
- **Permissions.** Accessibility is the one required grant. The table grant is asked
  for with it but is optional; Control Center's file is asked for only in Per-app.

### Resilience (M2 S2)

- **MenuBarAgent restarts.** `MenuBarAgentRestartWatcher` treats a MenuBarAgent PID it
  hadn't seen as a restart. That covers launchd and **Troubleshooting → Repair → Restart Menu Bar…**. Overlapping
  processes count once, and the first agent after a start with none counts. The PID is read again
  right after the observer is installed, so a restart between the first read and it isn't missed.
  - One detector, `AgentProcessDetector`, decides for both watchers: this one and
    `SpaceMenuBarKeeper.liveAgentRestarts()`. They watch separately because the Spaces keeper
    lives with the app's state and this one with the session, which stops it on quit.
  - The session handles one restart at a time.
  - It calls off drift correction, then installs the Standard assertion again
    (`StandardAllowListHider.reinstall`). That is answered only by an activation that starts
    after it, and is retried up to three times while the new agent starts. An attempt that lands
    after a failed one clears the hiding error the failure left.
  - It then awaits the layout's apply and reads the bar.
- **Drift correction.** The item cache can't show drift, because it lists Visible in the
  record's order, and an order-only change alters no window or item set. So `DriftCorrector`
  looks itself.
  - **Cadence:** every 10 s through `IdleGate`, which pauses the ticks while every display sleeps
    or the login session is inactive (a fast user switch). IdleGate doesn't track the screen lock.
    The corrector also subscribes to IdleGate: when it closes, a pending correction is called off
    and the baseline forgotten, and a closed IdleGate is a gate of its own. A locked screen is a
    separate gate (below): the look happens, but reads and writes nothing. It stops when stood
    down, without a table grant or in Manual arrangement, and starts again when that changes.
    Quitting, Restore and Quit, and the restore flag stop it and the other resilience work
    (`stopResilience`); starting again replaces what was running.
  - **Cost:** a look reads the order table, one preferences read; a table that can't be read is no
    look and isn't walked for. It walks the bar only when the rank order of every keyed item's key
    on the bar (Apple's and unrecorded ones too, so one of them moving refreshes the baseline), or
    the record, has changed since the last walk,
    whatever that walk found. MenuBarAgent renumbering values while keeping their order doesn't
    count. So a bar that disagrees with the record, or couldn't be read, is walked once and then
    left until something on it moves. With fewer than two recorded Visible items it does nothing.
    The walk is `getFreshMenuBarItemsForMove`, which fails closed when an app doesn't answer.
  - **Reading the bar:** by leading edge, on one bar, without control items, Apple's items or
    parked items, and only items the store places on the bar (`barPlaces`, `.bar`): neither
    macOS's overflow nor an item concealed in a section. Nor the untitled items of an app that
    draws two or more (#309, `untitledSiblings`): the walk names them by their order among the
    app's untitled children, so their names can swap with nothing moved, and correcting by name
    would move icons to match. Their order isn't judged, so their real drift isn't corrected, and
    since the agreeing look doesn't have them, a correction that would put a moved item beside one
    is refused. The look logs this once per app per launch, with the bundle ID and the count. It
    compares canonical identifiers (`DriftCorrection`). A look counts only when at least two
    recorded items are drawn; an empty or failed read counts as nothing, not as agreement.
  - **Baseline:** the last look that found the recorded items in the recorded order, kept whole:
    every item drawn then, Apple's and unrecorded ones included, with each one's table value. Drift
    is the recorded items seen then leaving the recorded order, so an older record is never
    imposed, and an item that wasn't drawn at that look is left wherever it appears.
  - **Which items moved:** read against that look, not the record. Of the items both draw, every
    one outside a longest run still in the look's order moved; of runs as long, the one keeping the
    most unchanged table values wins, so the item that was moved is taken, not a neighbour that
    stayed. When one of them is Apple's or unrecorded, the pass writes nothing. Nor does it when one
    has no sign of moving: every item made writable must have a table value now and at the
    agreeing look, and the two must differ. A look whose items repeat an identifier is no look.
    **Known limit:** when MenuBarAgent renumbers every value after another writer moved an item,
    every value differs and the evidence can't tell which one moved. The correction still writes
    the recorded order, and the give-up limits repeats.
  - **Writing:** after 1.5 s, and again once it holds the lane, it reads every gate, both orders
    and the drifted items anew. It writes the drawn order with only the moved items put back
    beside their neighbour from the agreeing look (`DriftCorrection.correctedOrder`), never beside
    an item that look didn't have, and not the record alone: given the record, the section apply
    fits each unrecorded item in after its live neighbour, and one that follows a drifted item
    pushes it along (live, GA1 was aimed past WiFi and Battery). An item in that order paired with
    its key by its place on the bar (`needsFreshWalk`) is paired from a fresh walk taken inside the
    write, as an explicit edit's is (`SettledEdit`, `WalkedScope`): drift correction writes the
    user's keys, so it pairs as an edit does. It writes in one automatic
    lane turn (`.driftCorrection`, cause `.driftDetected`, layout reason `.driftCorrection`,
    within `AutomaticWriteBudget`). It counts as written when a scope key's value in the table
    changed, even if the pass was called off meanwhile, and as possibly written when the table
    can't be read back. A refused pass, an ambiguous key or a table already in order counts for
    nothing; a pass the lane or the budget turns away is logged as that.
  - **Scope:** `DriftCorrectionScope` makes only the drifted items' keys writable. Every other
    item is planned as a fixed anchor, and an item the bar doesn't draw is never written. So a
    write that would respace another key is refused, and the overflow stays closed. Nor may a
    change pass any key it didn't plan with, an undrawn item's or an app's `Item-N` keys
    (`passesUnplanned`): a planner spread that would is set aside for the placement next to the
    kept neighbour, and a fallback that would is refused. The scope also carries what the pass
    prepared, and the store checks it right before writing (`DriftCorrectionScope.refusal`): each
    moved item has the same key and owner, resolved among the write's own walk, and the same
    anchor neighbour, and sits next to no item the agreeing look didn't have. The pass hasn't been
    interrupted, no user work waits (`RepairOrchestrator.userWorkIsWaiting`) and every gate is
    open. Anything else writes nothing: an item arriving between the two, say, or a sibling taking
    a moved item's key. The store checks again on the result the changes would give
    (`driftCheckedChanges`): its own table with the changes applied and every drawn peer of its
    walk ordered by those values, so each moved item ends beside its planned anchor with both
    neighbours from the agreeing look. An item that first appears in the write's own walk, or an
    anchor the planner dropped, writes nothing. So does a drawn item that can't be placed there (no
    key or no value) standing right where a moved item would land, beside its anchor. One elsewhere
    can't come between a moved item and the keyed neighbours this checks, and refusing for it
    stopped drift correction live on a bar with an app's unnamed items. A change to any key outside
    the scope, Rebrab's own dividers included, writes nothing, so a fallback respace can't move a
    divider. A moved key must still show a sign of moving on that table, the re-read under the
    lock: a value, and not the one it had at the agreeing look. The section apply skips its
    structural control-item restore for drift correction (`reason != .driftCorrection`), so the
    prepared order goes only through the guarded write and no divider key is written. Keys are resolved among everything the walk listed, overflowed and
    concealed items too, not only what the bar draws. The scope
    ends when its pass returns (a token), and automatic work spawned inside it
    (`ExplicitLayoutEdit.automaticTask`, `AuthoredOrderApplySlot`, so `LeftOutMemberWatch`)
    starts without it.
  - **Gates:** a reveal, a drag in progress or not yet mirrored, an edit, a profile apply or
    hold, a reset, a recent move by Rebrab, settling, a locked screen, a closed IdleGate, a
    MenuBarAgent restart still being handled, Manual arrangement, or a table that can't be
    written or that MenuBarAgent ignores. One look at a time: a tick that comes while a walk runs
    skips. A generation that `callOff()` and `stop()` bump keeps a look or pass suspended across
    either from publishing a baseline or writing. A ⌘-drag that ends is checked for after every
    read of the bar, the pass's own included.
  - **Auto-hide:** while macOS has the main bar slid away (global auto-hide, M2 S4, or the user's
    own setting), the gates are closed (`Eligibility.barHidden`, from `HiddenBarGate`): the
    corrector doesn't look, take the lane or ask for work. A read then would list nothing, which
    is no look, and the store would skip the write anyway (MB-SEC-074).
  - **Calling off:** a record change, a reveal, a drag starting or ending, or a MenuBarAgent
    restart calls a pending correction off and forgets the baseline.
  - **Give-up:** only a pass that changed a key counts. An item corrected three times in ten
    minutes is let stand: the pass logs that it gave up, and the bar is then left until it moves
    again. The count is per item and kept in memory, so a relaunch allows three more, still
    within the budget.
- **Retained snapshot prune.** `RetainedSnapshotPrune` dates each snapshot when its item is
  drawn, and clamps a future date to now.
  - **When:** at least two minutes after launch, once the bar is settled, read steadily and the
    screen unlocked, the prune runs once. It dates what is drawn first.
  - **What:** it drops a snapshot whose app is no longer installed, unseen for 30 days, and named
    by no saved profile (its orders, map or item groups) and no item group. The item keeps its
    section.
  - **Fails closed:** the prune keeps every snapshot and date if live item groups or any saved profile
    can't be read, if ProfileManager failed to load its manifest, or if the current manifest can't be
    read or names different IDs from the profiles ProfileManager holds. A missing manifest with
    existing profile files counts as a load failure. The default also keeps everything. It also skips
    while the snapshot store is refused (below).
  - **After a Set Aside that left no groups (#478):** the prune still runs while profiles' groups are protected
    (`MenuBarItemGroupManager.setAsideLeftNone`). That protection withholds `readableSnapshot` only so no profile is
    saved with no groups, and the prune saves nothing over a profile. It reads the groups in use, which are none until
    the first change (which ends the protection), and keeps every item a saved profile's groups name. An item named
    only in the Set Aside copy isn't kept, as after that first change.
  - **The store (#460):** `RetainedSnapshotStore` reads the snapshots entry by entry.
    - **An entry this build can't decode** is carried. It's never listed, published or pruned, and
      it keeps its date. It's written back at every save until a fresh snapshot of the same key takes
      over, or the record stops assigning the key.
    - **A store that isn't an object of item keys to objects** isn't split, a newer build's
      wrapper included. The same goes for dates that aren't a map of dates. The controller sets
      either aside as it starts: a binary copy of both keys goes to `SetAside`, is read back, and only
      then is the unreadable key cleared. The newest three such copies are kept.
    - **Without that copy,** no snapshot or date is saved and the prune doesn't run this launch. A test
      run that names no folder makes no copy either.
    - **Only the controller saves the store** (`saveRetained`, `saveRetainedDates`), so every save carries
      what it can't read and honors the refusal. Tests seed it through a helper of their own.
    - **A second reason (#474):** while the saved section layout is held (below), the store is refused as well
      (`refusedLayoutHeld`, beside #460's `refusedNoCopy`): the stale rule still drops from memory the snapshots
      the record in use doesn't assign, but nothing is saved or pruned, so the stored list stays whole. Set Aside
      lifts only this reason.
  - **Ends:** once it has run, when the session's controller is gone, or after ten looks a minute
    apart find no items at all (no Accessibility, say). The next launch tries again.
  - **Known limit:** an app on an unmounted volume, or a helper LaunchServices doesn't index, can
    lose its snapshot after 30 days unseen. It keeps its section and is listed again once it
    draws.
- **A saved section layout this build can't read (#474).** `SectionLayoutRecord.loadState` tells `absent`, `loaded`,
  `newerVersion` (a top-level `"version"` key above `formatVersion`, 1) and `unreadable` apart; a string value spelled
  `"version"` isn't a key. Every save writes the version beside the record's fields, which builds before #474 skip;
  `formatVersion`'s doc comment says when a later build must raise it. A newer or unreadable record is held
  (`RebrabSectionController.recordHold`): the controller runs on the record made from the saved order, which it reads
  from its own defaults as stored (the app builds it before the item manager loads its copy), and nothing writes the
  record's key, or the saved order's (`MenuBarItemManager.persistSavedSectionOrder`), until the user sets it aside. A
  launch with no record at all still seeds from the context's saved order, as before.
  - **Four layers, outermost first:**
    1. **The gate:** `RevealGate.withMoveAuthorization` returns nil, and `authorizingMove` runs `refused`, before
       anything is asked (`layoutIsHeld`).
    2. **Entry points**, each before its prompt, backup, bar write, undo step or group edit, with its own text
       (`HeldLayoutText`), naming nothing:
       - Search's Move to, and rebrab:// moves (`LayoutBatchMoveError.layoutUnreadable`, with the held text).
       - Layout's own moves, each first through `LayoutHeldRefusal.refuses`, which posts Layout's line: a drop of an
         item or a group handle on a bar (`LayoutBarPaddingView.performDragOperation`, once the bar takes the drag at
         all, 06#4), Sort, Organize (`LayoutDashboardModel.organize`), the keyboard's moves, a tile's Move to (its menu
         and VoiceOver actions), and the selection's moves (the bars' menus and drags, the Layout window's list), at
         `LayoutSelectionActions.performMove`. Under them `LayoutBatchMoveExecutor.run` refuses first, quietly
         (`.layoutUnreadable`), so a caller outside these files writes nothing to the bar either.
       - The drags that carry a token (06#4) are refused before it's read or taken, so a refused drop leaves it unused:
         a bar's `draggingEntered` (no drop marker) and `performDragOperation`, the list's `LayoutItemListDrop.finish`
         (after the mouse-up and #419's target check), and a Groups row's drop on a folder, which would move the joining
         items' apps to its section (`LayoutGroupNavigation.refusesDropWhileLayoutHeld`, with the folders' text). A plain
         group's drop moves no item and still lands. `LayoutHoldScanTests` pins each entry.
       - Group moves (`MenuBarGroupMoveRefusal.layoutUnreadable`), and folder edits that move members or carry notes
         (GroupFolders+LayoutHold).
       - Restore, Rebuild and Reset Layout (`RestoreError.layoutUnreadable`).
       - Profiles: the keeper's target is none (and none without the app's state), the page's layout update throws
         `ProfileUpdateError`, the preflight refuses with `.layoutUnreadable`, and an automatic apply's refusal is
         logged once per profile, not shown.
       - The swap: a swap and a swap back are refused before the lock asks (`requestSwap`), and first in
         `SwapController.toggle`, before a swap left on from before settles, prepares or writes its memory. The trade
         back for Reset Settings, Restore Original Layout and Rebuild keeps a saved swap first (`tradeBackAndClear`).
         Each names Set Aside, or for a newer record the newer version first, with what Set Aside costs.
       - Forget Missing Items, the stand-in merge, and new icons (below).
    3. **The store:** `SectionLayoutRecord.save` refuses over a value that isn't data, isn't a JSON object, or names a
       newer version, read with one pass over the bytes and no decode. Object-shaped bytes that don't decode pass it;
       layer 4 keeps them.
    4. **The controller:** `commit` returns the record unchanged and saves nothing; `setSection` refuses before its
       hide request and snapshot; `start()` and `SwapEnvironment.saveRecordIfUnsaved` save nothing;
       `SwapController.replacementCommitted` reads false; and `LayoutBackups.makeBefore` and `makeBeforeWaiting` take
       no backup, so neither ring rotates.
  - **New icons:** one that arrives while held is neither assigned nor asked about. It waits
    (`NewIconSectionFollower.heldArrivalsKey`, at most 200), kept across a quit, and is placed as on arrival once the
    hold ends: at Set Aside, or at the next launch that reads the layout, once the follower's first listing has the bar
    (a new app's first icon goes to the New Items marker only while it's listed). One the record in use assigns by
    then was placed meanwhile, as by another build, and stays where it is. A question kept from before shows no dot,
    and its lapse clock stands still from the first launch that saw the hold (`ArrivalTriage.clockHeldSinceKey`) until
    it ends. Answering one is refused with the held text (`ArrivalPlacement.blocker`).
  - **The HUD:** only a ⌘-drag adoption after a person's drag raises it, once per launch. Launch and mode-switch reads
    and routine mirrors refuse quietly.
  - **Set Aside** (Layout's `UnreadableSectionLayoutNotice`, only on the user's click, through its confirmation):
    `setAsideHeldRecord` copies the key's bytes, the saved order (its own value, and as read at launch) and both
    retained keys to `SetAside` (part `sectionLayout`), reads the copy back, then saves the record in use over the held
    one, ends the hold and lifts the retained store's layout reason. `MenuBarManager.setAsideHeldLayout` then clears the active profile (its
    layout comes back only by applying it), places the new icons that waited and lets the kept questions count down.
    Both notices follow the hold (`MenuBarManager.layoutHold` reads the gate's layout revision), so Set Aside in one
    hides the other, and a second Set Aside does nothing. A copy that fails and a save that's refused each say so and
    leave the held record. Refused in the Settings process.
  - **Outside Layout:** Profiles and Tools' layout backups show `HeldLayoutElsewhereNotice`, with Open Layout, in either
    process; in the Settings window's own process it reads the saved bytes. Nothing there writes.
  - **Lists:** with no controller (the Settings process), held bytes put every item behind every lock that is on
    (`RevealGate.lockSections(of:)`), for the global reads and each host's (`isScreened(_:for:)`, `screened(_:for:)`)
    alike: a section one host's own Unlock opened stays locked in every other host's list and in every list with no
    host. In the app, an item the record in use doesn't assign is behind every lock while
    held, for lists and screening only; hiding and moves go by the record in use.
  - **Known limit (N6):** in the app, hiding and the reveal lock's move and press checks go by the record made from the
    saved order: an item the held record put in a locked section, which the saved order lists elsewhere or not at all,
    isn't hidden by it while held, as before #474.

### Privacy edits and Menu Bar Access

The running app owns Add, Remove, the "Let apps change settings" switch and End Menu Bar Access Now from Privacy
(#414, #415), one at a time (`PrivacyTransactions`): an action started from another's write observer is refused as busy
before any effect. For Add, Remove, Off, End and Reset it advances the issuing Menu Bar Access epoch and clears sender and
Intent grants, then checks that clear's receipt (the epoch, its off-main mirror and both empty sets) before the first
preference write. It acknowledges the action only after reading back the effective switch, membership and pins through
admission's readers and checking the receipt again, and publishes only after accepting that result. Reset All Settings
runs the same revocation once, before its first write, checks it after its last, and reports a typed failure to
Troubleshooting when it can't confirm it. Privacy shows the switch only from the app's snapshot and never writes it.
Add is refused while the app's switch is off.

An ordinary approval dialog is owned by one attempt (`SettingsURIOrdinaryConsent`) from just before it shows until its
route is handed off. Off and Reset withdraw every attempt; Remove only the one whose identifier equals the removed row
by admission's equality. A withdrawal, a quit and a deputy dialog's epoch change are settled before the gate records
the answer. Each ordinary write and the handoff check the attempt and the switch again, and a registering route is
admitted again by the stored approval. The approval dialog is stopped only while its own window is the modal one
(`SettingsURIApprovalAlert.stopOwned`). A read-only refresh of an unconfirmed edit preserves
the uncertainty and the current grant state. Settings coalesces app reload notices into a fresh snapshot once any active
request settles. Both ends of the Settings pipe cap each JSON line at 64 MiB before decoding and resume at the next newline
after dropping an oversized incoming line. The sender checks a request before it starts waiting. An oversized app reply
becomes a small failure for that request. Privacy refuses an edit before revoking grants or writing if its committed reply
would exceed the limit.

The epoch is checked at the deputy's protected read, response and press boundaries. Ordinary routes already admitted
keep their own lifetimes. Effects already handed to macOS may still be delivered.

Remove, Off and Reset also withdraw ordinary registrations (#416, `PrivacyRegistrations`): item holds, the hidden
section's hold and Spaces watches, read live from `HeldItemReveals.current`, `HeldSectionReveals.current` and
`SpaceReporter.shared`, never created. Remove selects owners whose key equals the removed row by Swift `==`; Off and Reset
select every ordinary owner. Built-in senders (`claimsToBeRebrab`), Now Playing and End are untouched. The logical
withdrawal comes before the first write. Its physical step runs once on every exit, before the readback, and conceals only
what nobody holds by then. The readback confirms that no owner in scope is registered. A Remove of a row no longer stored
does the full Remove only while a live ordinary owner of its family is registered. Without one it still takes away what
is left, as #425 did: it ends a live Menu Bar Access grant of the family and clears its orphan pins, writing no row and
leaving the dialog gate alone. With nothing left to take away it is refused (`notListed`) with nothing changed.

A hold's presentation is its own: an item hold keeps the section controller's token it began (`HeldItemReveals.Handle`,
with the controller's installation, `MenuBarManager.sectionControllerGeneration`, never its address) and ends only that,
so an independent open keeps its token, timer and grant. The hidden section's last release closes Hidden only while the
reveal on show is a hold's own (`RevealAttribution.holdOwnsReveal`,
numbered per reveal) and only through the controller (`MenuBarManager.withdrawHoldOwnedHidden`): Always Hidden, the
Rebrab Bar, its rehide and every grant stay. A reveal someone asks for over a hold's Hidden becomes theirs once it passes
the reveal lock. A held Hidden is kept from the automatic rehide whoever opened it, Visible's close included, which
closes Hidden too (`HeldSectionReveals.mayConceal`); only what the last release closes depends on who did. The rehide
still closes an inline Always Hidden, which closes the held Hidden with it (`MenuBarSection.hide` drops every revealed
section); `concealUnlessHeld` then shows Hidden again through `revealAgainIfHeld`, an automatic reveal the reveal lock may
refuse, but only if the held Hidden showed when Always Hidden opened (`alwaysHiddenOpens`) or the hold began, so a Hidden
the person closed by hand stays closed (#482). Two more automatic closes of an inline Always Hidden do the same through
`RevealGate.hideLockedPresentations(showingHeldHiddenAgain:)`: a grant that ran out (`expire`), and every relock that
ends all grants (`relockAndHide`: the screen locking, the Mac or its displays sleeping, a user switch, a reveal lock
turned on). The reshow runs at once, so a locked Hidden stays dark and nothing asks on wake, and an unlocked one is back
as it would be had Always Hidden not been open (#485). It uses the same apply as the hide beside it; the order restore a
reveal runs after it refuses its moves while the screen is locked. A section's own hide (`relock`, which a close by hand
runs) passes no reshow. The rehide and these closes show Hidden again through `showAgainAfterAlwaysHidden`, and the
reshow is the holds' own only if the Hidden Always Hidden opened over was the holds' or not showing
(`alwaysHiddenOpens`): one the person or Rebrab had open comes back as theirs, so the last release leaves it open
(#491). A reshow a panel or Zen holds back gives its later return, at the panel's close or Zen's end, to the person the
same way (`givesNextReturnAway`, #494). A return the reveal lock refuses, or one that finds Hidden already shown, spends
that; a close by hand, the last release, a withdrawal or Always Hidden opening again ends it. A panel or folder closed
by hand during Zen is the person's own act too, so Zen's end then brings Hidden back as the holds'. The reshow is still
the holds' in two cases: Zen turning on and off while Always Hidden is open over the person's Hidden, since Zen's end
opens Always Hidden again over a closed Hidden; and the first section hold since launch begun while Always Hidden is
already open, since the holds didn't exist when it opened. While a
section panel shows Hidden or Always Hidden, a folder is open, or Zen's end is restoring a panel, a hold is parked: its
show is withheld, or a panel displaced a held inline Hidden, whoever opened it (`presentInRebrabBar`), and it waits behind
the panel (`waitsBehindPanel`), which keeps its own rehide. The brake is lifted only while the hold waits and a panel is
still up (`mayConceal`); `revealAgainIfHeld` ends the wait when the section is already shown, as after an inline show
closed the panel. When the panel closes on its own (its rehide, a click elsewhere, or a
newer presentation replacing it), `MenuBarManager.reconcileParkedHold` shows the waiting hold again on the next turn
through `revealAgainIfHeld`, which does nothing while Zen holds reveals back, another panel is up, no holder is left or
the reveal lock refuses it. A close by hand clears the wait before it closes anything, so the section stays closed until
another hold begins; a hold the person closed inline never waits. The closes by hand: Esc (`ThawBarPanel.hideByHand`);
`MenuBarSection.hideByHand`, through `toggle` (the toggle, its hotkey and Rebrab's icon), `revealSection`'s hide branch (a
second click or Option-click on empty bar space), a scroll down, the icon's double-click that hides Always Hidden and the
snippet's Hide intent; `MenuBarSection.hideByHandOnNextTurn`, a click on empty bar space that puts the Rebrab Bar or
Hidden away (`HIDEventManager+ShowOnClick`), marked at once because the Bar's outside-click close may queue the return on
the same press; and a second click on an open folder's icon (`GroupFolders.closeIfShowing`).
Zen's end restores only reveals recorded with independent proof (`ZenRestoreRecords`: section, inline or panel, controller,
security generation), section panels first, with the restore's identity fencing that restore's own presentation at its
install and order-front beside `ThawBarShowing`'s binding; then the holds from the holders registered then. A stale restore
installs nothing, and one found stale as it arms closes only its panel, keeping every grant. A record's controller is its
installation (`MenuBarManager.sectionControllerGeneration`, #480), which a later controller never shares even at a freed
one's address. A Zen started during a drag's wait keeps the owed records only while nothing was opened since;
otherwise what is open then replaces them whole, since the bar shows one thing at a time.

### Zen and manual actions

`setZenConcealment` retires temporary presentations, remembers eligible live Visible
items and schedules a new plan. In Standard, `zenRoom` adds only temporary targets.
Dedicated Siri and Weather owners may participate even when Standard switch control
is enabled. Shared hosts and unknown indicators are excluded. The return path drops
these targets and recomputes the current record. Users can keep Clock and Control
Center. Hiding Rebrab’s own escape requires an enabled, registered Toggle Zen shortcut.

Zen withdraws folder icons temporarily and retains their preferred positions.
Dissolving a folder or pruning a missing group removes just its two publication
flags, even if Zen has already withdrawn the icon. Undo publishes both flags
again. Unreadable groups keep their data. `GroupFolderIconDefaultsTests` and
`GroupFoldersTests` cover the stored state and cancellation of the observers.

Per-app can opt into a separate temporary assertion. `perAppZenRoom` works on a
copy. `applyPerAppWithZen` drops those targets before computing any persistent switch
writes. It installs the overlay only after checking the current revision, mode, grants,
consent and live trust. Stand-down, cancellation, changing methods and exit retire the
assertion. No Zen-only target enters journal replay. See `PerAppZenTests`,
`RebrabSectionControllerTests`, `PreferenceModelsTests` and `ZenRestoreProvenanceTests`.

[AppleScript](APPLESCRIPT.md) and the Show Menu Bar Item shortcut enter the existing
screened list, reveal and action paths. Showing an item starts a timed presentation
without a press. A list requires its own approval. Scripts identify the signed sender
and unlocked session before dispatch. A request cannot write an arbitrary layout
key or silently change a privacy option. The URL routes retain independent approval.

The twelve interactive Shortcuts actions and four snippet intents require device
authentication. The system Focus filter independently accepts an optional profile
and **Quiet the notch** (off by default). `NotchFocusQuiet` reads the active
filter from macOS. A notification only schedules a fresh read. `ThawIntentTests`,
`FocusFilterIntentTests` and `NotchFocusQuietTests` cover the app behavior.
`scripts/check-localizations.py` checks the compiled Focus parameters, action
policies and all ten App Shortcut registrations against their localized phrases.

A manual rule in Search needs a current invitation on the authenticated Triggers
connection. It starts the actions without the initial delay. The host sends the
current menu bar display width and serves bounded image requests only while needed.
A previous-image change lasts ten seconds. An expired sample cannot trigger a
delayed action. Reference comparisons require an available picture. An unknown
Wi-Fi name never counts as a match outside the selected networks. See
`TriggerPauseHostTests`, `ShowMenuBarItemIntentTests` and the Triggers package tests.

### Triggers during Zen Mode

`MenuBarManager` tells `ProfileSwitchAnnouncer` about each Zen transition. The
authenticated Triggers socket gets a new epoch. Entering Zen or losing the connection
ends that module’s holds, retires pending profile requests and asks Scripts to cancel
trigger hooks. Other senders’ holds remain registered and suspended during Zen.
The Triggers module stops condition sources, discards stale readings and waits for
the host’s acknowledgment before sampling again. Resumed timed holds retain their
original deadlines. A macOS Focus by itself leaves Triggers running.

After the ordinary URI sender checks, `AppDelegate.dispatchAuthorizedRoute` calls
`ProfileSwitchAnnouncer.triggerAdmission`. `TriggerPauseHost` verifies the Triggers
process, connection and epoch. A hold also needs the current revision and an eligible,
unexpired target. A socket update can only retain, shorten or release a hold. An
addition still goes through the reveal route and is acknowledged only after the host
finds the sender registered in `HeldItemReveals` or `HeldSectionReveals`.

`ProfileApplication` rechecks the trigger epoch before admission, including for retries.
An admitted apply can finish. A stale epoch suppresses the profile-name confirmation
and further hooks. Cancellation can’t undo a script’s effects. Other switches can
still run their scripts. `TriggerPauseHostTests`, `TriggerPauseChannelTests`,
`TriggersPauseIntegrationTests`, `TriggerEnginePauseHoldTests`, `ProfileSwitchRunnerTests`
and `ProfileSwitchConfirmationTests` cover these transitions.

`TriggerProfileOwner` binds a switch back to the committed trigger request, including
a settings-only outcome. A spacing or settle reapply preserves the owner of that same
profile. A manual pick, create, delete, undo or other independent selection ends ownership.
`ProfileApplyCoordinator` gives a newer preflight or admission priority over a restore.
If an admitted switch finishes after reconnect, the replacement gets the selection
without the old request tag. Zen on the same connection keeps the correlation.

When Triggers quits on its own, `stopForQuit` stops sampling and keeps only a confirmed,
active and restorable switch. `TriggerQuit` waits 300 ms for a simultaneous host quit,
checks the original connection and epoch, and waits at most two seconds for an active
profile event. The request omits the callback URL so it cannot reopen the module.
Disabling the module revokes enrollment immediately. Neither a disconnected client nor
a saved session can restore later. `TriggersHostBridgeRoutingTests` and
`ProfileApplyRoundThreeTests` cover maintenance, manual choices and quit timing.

A signed Debug run on 2026-12-15 used an app-running condition, a windowless test
app and two profiles with no order or section changes. A fresh launch selected the
saved startup profile. Zen blocked both activation and restoration until new readings.
Quitting Triggers on its own restored the prior profile outside Zen and left the
active profile in place during Zen. This check did not run scripts or move real icons.

### Reveal lock (M2 S8, MB-SEC-056)

`RevealGate` (`Thaw/MenuBar/RevealGate*.swift`) asks for Touch ID or the login password before Hidden or Always
Hidden is shown. It uses `LAContext` with `.deviceOwnerAuthentication`. `MenuBarManager` owns it and attaches it as it
is made. It's a privacy screen, not a security boundary: quitting Rebrab shows every item.

- **One coordinator, in the app.** It raises one dialog at a time. A request for the same purpose (a reveal, or turning
  a lock off) shares the dialog that's up; another purpose waits its turn. The Privacy pane runs in the settings
  process, so it changes a switch through the app (`RevealLockSettingsLink`): turning one on ends every grant and closes
  what's shown at once, and turning one off asks through the app's dialog and puts Always Show back.
- **Grants.** A grant is for a section, or for one item opened on its own. Each grant is good in the lock epoch it was
  given in (`RebrabRevealLockEpoch`, bumped each time a lock is turned on), until its own deadline, at most 5 minutes.
  The wake-up is for the earliest deadline.
  - A section hiding, a section presentation (the Rebrab Bar) closing, a folder replacing one and a swap ending end the
    section grants, and every Layout or preview's own grant for the sections they end (a benign relock: no new security
    generation), in the settings process too (`RevealLockSettingsLink.relocked`). They close what needed a grant. A Layout or preview closing ends only its own grant (below).
  - Screen lock, sleep, a session switch and a lock turned on (`relockAndHide`) end every grant and bump the security
    generation, so an answer that comes after them grants nothing; a section merely hiding or a single grant expiring
    does not bump the security generation (`expire()` removes only elapsed grants).
  - Coalesced requests for the same purpose join a pending prompt only when both security generation and Zen epoch match,
    and share one monotonic completion timestamp (`authenticatedAt + 5m`). Settings previews (`RevealLockSettingsLink.confirm`)
    receive `RevealGate.UnlockConfirmation` carrying that exact absolute monotonic deadline and lock epoch (checked and sent
    in one main-actor turn with no `await` between them) and stamp the installed grant with `confirmation.lockEpoch` without
    re-reading defaults. Every app-side security generation, Zen start, or lock-epoch change synchronously sends an ordered
    `RevealLockSettingsLink.revoked` message on the existing link; the Settings child bumps `appRevocationCount` and drops
    every presentation grant at once, and `unlockForPresentation` refuses if the counter changed across its `await`.
    The child cuts the reply's deadline to a full unlock from its own now (`min(deadline, now + longestUnlock)`, 06#8).
  - Item opens own independent grant IDs and token-scoped temporary reveals (`beginTemporaryItemReveal(_:grantID:)`,
    `endTemporaryItemReveal(_:token:)`). Ending the last stored item grant (`endItemGrant`) schedules a plan refresh via
    `sectionController.refresh()` even if the removed record was already past deadline before `expire()` ran.
  - On `.granted`, everything the target shows that a lock is on for is granted.
  - A capture lease (#499) is the sixth kind: one batch of a host's Capture, under that host's own grants (Presentations).
- **Presentations (wringer 06#8).** A Layout or Rebrab Bar preview's Unlock is that host's own grant, not a section
  grant.
  - Hosts register themselves and inject `\.revealLockPresentationID`: the Settings Layout pane, Simple Mode's page and
    the Rebrab Bar preview's page through `.revealLockPresentation(gate)` at the page's root, so a lazy list unloading a
    row can't close it (`RevealLockPresentationHost` opens on appear and closes on disappear); the Layout window
    (`LayoutDashboardWindow`, at `show` and `windowWillClose`) and the Layout popover (`MenuBarLayoutEditorPanel`, in
    `makePopover` and at every close, `popoverDidClose` included unless it's an earlier popover's late close,
    `closeEndsPanel`) explicitly. `RevealLockPresentationHostScanTests` pins the hosts, every mount of a view that draws
    a locked section, and the reads below; `RevealLockPresentationHostTests` checks the host type and the popover's
    close with no window.
  - `unlockForPresentation(_:presentationID:confirm:)` keeps the grant in `RevealGate.presentations`
    (`RevealLockPresentations`), under the serial of the host's opening. Only the `(_:for: presentationID)` reads count
    it: `isLocked(_:for:)`, `lockedSections(for:)`, `lockedSections(revealing:for:)`, `isScreened(_:for:)` and
    `screened(_:for:)`, which `LayoutBar`'s placeholder, the Layout window's list and the
    preview's listing (`ThawBarItems.items(…, presentationID:)`) read. The global reads (`isLocked(_:)`, `lockedSections`,
    `isScreened(_:)`, `needsItemGrant`, the `PressCommitGate` mirror and so the hiding plan, presses, swaps, Search,
    gestures and automatic reveals) never read it, except the plan's one read of the capture lease (below).
    `Grant.fromPresentation` (#429's interim flag) is gone.
  - Without an ID that's open (none, one never opened, or one that closed), Unlock is disabled
    (`RevealLockPresentations.isOpen`) and the gate asks nothing. An answer for an opening that has
    closed, or closed and opened again, grants nothing, as does one across an app-side revocation, a changed epoch, a
    local relock or Zen's start.
  - **The capture lease (#499, council rounds 1–4).** Capture Hidden Items pressed in a host reveals what that host's
    own Unlock opens, one batch at a time, on a sixth kind of grant (`RevealGate+CaptureLease.swift`). The button carries
    `CaptureHost` (the host and its opening's serial; serials start at 1, so a host with no opening carries 0, which
    nothing accepts); `isPressing` stops the pass at the slot, each section, each batch and the mint, and a result for an
    opening that has gone is neither shown nor announced. A nil result for a current opening still gives the Screen
    Recording message.
    - Per batch the session mints one lease (`beginCaptureLease`, its only caller `captureRevealBatches`) for the keys
      whose coverage, `RevealLockOwners.coveringLockSections` over the unheld record, the host's current grants cover;
      a key that needed one and got none isn't revealed. It refuses in the settings process, while terminating, while a
      lease is stored, for another opening, or with nothing to lease. It lasts until the batch is concealed, at most
      `revealCaptureLeaseCap` (15 s), and ends at once when its host's grants change (`RevealLockPresentations.grants`'
      `didSet`, before `onGrantsChange`), with a re-plan through `onLeasesChanged`. Termination, a global lock change, a
      held record or a changed assignment fail its read at once.
    - It reaches only `unlockedPresenting` and `protectingLockedOwners` (`isCaptureLeased`), and its own batch's `admit`
      and `commit`, which keep a pair on that lease's basis (by its id, with the live item capturable for the host) when
      the requested key was leased, and on the global one otherwise. Never `isOpenedItem`, presses, swaps, moves, lists,
      the screening revision or the security generation.
    - The host's lists and its locked-section line go by its own reads; an item its Unlock can't lease is left out, with
      "Some items couldn't be captured yet." naming nothing. A name or count shows only while none behind it is screened
      for the host.
  - It ends with its host's close (that host's alone: another host's, the bar's and Search's stay), a benign relock for
    the sections it ends, `relockAndHide`, a lock turned on, Zen's start (`clearAllGrants`), the app's ordered
    revocation and its deadline, read each time; the wake-up waits for it too. None of these but `relockAndHide` and a
    lock turned on bump the security generation, and a presentation's unlock or close never moves `swapRelockRevision`.
  - Layout edits run in their host's `RevealLockPresentationScope` (task-local; `automaticTask` strips it): a drop on a
    bar, a tile's keys and its VoiceOver moves (`RevealLockPresentationScope.run(in:)`, which finds the host through the
    bar's selection), a tile's menu (`RevealLockPresentationScope.track`: each item's action runs in the host, and the
    menu tracks in none, so nothing its nested run loop starts inherits it), and a selection's move from a bar, the Layout window's list or a menu (`LayoutSelectionActions.performMove`,
    under `LayoutSelectionModel.presentationID`, which `FoldedMenuBar` and the Layout window stamp). `allowsMove`, and
    only it, reads locked sections as that host sees them, at the commit: an edit in an unlocked host moves out of its
    section while the host stays open and unlocked, and is refused once it closes, runs out or relocks mid-seating.
  - Layout drags (06#4, Q4=A) carry a one-use token, never item IDs: `rebrab-drag-v1:<UUID>`, kept by
    `LayoutDragSessionRegistry` with the dragged IDs, each one's unit, the selection model they were dragged in (weak)
    and the bar that made it (none for the list). A drop moves only the dragged items, taken from the token at the drop:
    the bars' `dropDraggedItems(_:at:)`, the list's `finish` after the mouse-up and #419's target check, and a Groups
    row. It refuses a token of another selection model, one whose items left the bars or changed group since the drag
    began, and one already used; a target that sees the drag's source (a bar, a Groups row) takes a bar's token only
    from that bar. A token lasts 30 s, at most 8 are kept (a new one drops the oldest), a bar's drag ending leaves its
    token 2 s for a list's late read, and a bar's token goes with the bar. The list writes its token for this process
    alone (`.ownProcess`); a bar offers other apps no drag operation. A bar takes a selection drag only from a bar of
    its own selection, and a bar's padding view a tile or a group's handle only from one, checked before it freezes, so
    a drag from another Layout view, the Settings process or another app freezes and moves nothing. A Groups row takes a
    token of its selection or one tile from a bar of it, lights up only for those, joins them in the selection's host,
    and still ends the drag as no move. A drag of an unselectable list row carries nothing. The commit is the same as
    any selection move's (`performMove` in the host, then `allowsMove`), so a host that relocks mid-drag moves nothing
    and asks nothing.
  - When the app's end of the settings link closes, `SettingsChildFeature.linkClosed` runs
    `relockAndHide(because: "settings link disconnected")` before the process's own close, so no grant outlives the app and
    an answer still on its way grants nothing. The link pairs each reply with its request by ID
    (`RevealLockReplyPairingTests`); the app's hard relocks reach the child as the ordered `revoked` message, ahead of
    any later reply, and its benign relocks as `relocked`, carrying the sections kept, on the same link and in the same
    order. The child ends its presentations' grants for the rest (`noteAppRelock(keeping:)`), with no new security
    generation and no revocation, as the app's own relock does. #424's `UnlockConfirmation` stays the reply
    (the design's typed request and reply with a session ID was not needed for these; see #469's PR 3).
  - Known limits, each failing closed (it asks again, or shows less):
    - Undo and Redo of a Layout move from the Layout window (its key monitor takes ⌘Z first) or a menu, and a single
      item's Move to from the Layout window's list menu, run outside any host. A focused tile's ⌘Z and ⇧⌘Z in the
      popover, the Settings Layout pane and Simple Mode run in that host's scope, so the undo of any move in the shared
      history uses the host's grant; it can move only what that host shows.
    - Sort A–Z and Z–A and the Groups tab's folder switch run outside any host. The group handle's menu (Show as a
      Folder, Ungroup) and the Layout window editor's group menu name and refuse for their host; only the moves they make
      ask outside it.
    - The inspector's sibling list, Layout's out-of-room warning, its untitled-drift notice (#501), the Groups tab's
      member names and a folder icon's name (its tile, list row, inspector and icon picker, like its label) screen by
      the global lock inside an unlocked host, so they show less there.
    - Capture's lease (above): Simple Mode's footer offers Capture by the global answer (`hiddenItemsNeedPictures`), so
      it can offer it where only its own Unlock would capture, or hide it where that Unlock would. While the record is
      held (#474) and any lock is on, a host's Capture leaves every item out, even one the global lock would let it
      capture.
  - Exposures Capture's lease keeps (they show more, within the host's own grant):
    - A show already handed to the backend when a lease ends may land once; the follow-up apply conceals.
    - A leased app shows on every display's bar, and adjacent batches can keep an app on the bar between them.
    - A physical click on a leased item reaches its app.
  - A known limit that the lock's checks cover, but that is not refused (06#4, Q4=A): SwiftUI doesn't show the Layout
    window's list a drag's source, so the list takes a bar's token from any drag. Another process can read that token off
    the system drag pasteboard while the bar's drag runs; dropped on the list during that drag or the 2 s after it ends,
    it moves the dragged items, through the same commit checks. A list drag's token has no end signal: it goes when a drop
    uses it, after 30 s, or when 8 newer drags push it out.
- **Lists, editors and labels (01#5, 06#1, 06#3, 02#2).** Every list, editor, label and notice reads the screened
  inventory, `DisplayedItemInventory.screenedCache(appState:presentationID:)` or
  `LayoutDisplayedItems.screenedItems(in:appState:presentationID:)` (`RevealGate.screened(_:for:)` over the published
  listing), or screens what it read itself. `RevealLockSurfaceScanTests` walks `Thaw/Panels`, the Settings panes, the
  intents, the notch, hotkeys, the settings link's features, spacers and folders, `Thaw/UI`, three Capture files and the
  URI handler, and allows each remaining unscreened read (moves, geometry, counts, observation keys, the trusted mirror,
  the Rebrab Bar's published IDs and geometry, whose listing is screened where it's built, and Capture's targets and
  tags) by file, exact count and reason. It counts reads of the cache, of one
  item by tag or window, of its tags and of the listing, inside string interpolations too.
  - `screeningRevision` (`RevealLockScreening`) moves at once for a switch, a section grant, a Layout or preview host's
    own grant (its Unlock, its lapse, a benign relock that ends it, its close) and a relock, taking in a bump still
    waiting, and once on the next turn for any number of commits of the installed controller while a lock is on;
    `lockedSections` and `lockedSections(for:)` read it. In the app `isScreened` reads the live record
    (`layoutRevision`) at once; in the settings process it reads the saved record, and an app-side move reaches the
    panes through `settingsRevision` (the follower's `noteSettingsChanged()`). Search, Hotkeys and Out of Room key their
    rebuilds on it; folder labels follow it.
  - Layout bars draw no tile, and a section's bar no stand-in slot (`LayoutBarContainer.opaqueSlots`), for an item
    behind a lock for their host (`RevealLockPresentationScope.id(of:)`). A screening change that leaves a screened tile
    on a bar held by an inspector or a drag closes the inspectors and thaws the bar; a drag that fails then rebuilds the
    bar rather than putting the tile back, and a tile leaving its window closes its inspector. A bar replaced by its
    placeholder takes its items out of the selection and drops a reselection waiting for them (`pruneScreened(in:)`).
    The Layout window's editor reads the screened inventory (`LayoutItemEditor.content`), a rename for a screened item
    is dropped with no undo step (`LayoutEditUndo.rename(_:to:in:gate:undoManager:)`), the icon picker closes when its
    item is screened (`ItemIconPicker.closeWhenScreened`), and group names leave out screened members
    (`MenuBarItemGroupManager.displayName(for:in:isScreened:)`, falling back to a count).
  - Screening changes what is shown, never what is stored. Group edits (a tile's and a group handle's menus, the list
    row's and Search's, the editor's group row and the selection's grouping) take their members from every item,
    screened or not; what they name is screened for their host. An automatic cluster made a group (Add to Group, as
    `materialize` does) stores no name, so its name is derived where it's shown and screened for each host (N1). An
    edit that involves an item behind a lock for its host is refused before it writes (`LayoutGroupEditScreen`): no
    dialog, no undo step, and a refusal that names no item.
  - Search builds its candidates again whenever the screened inventory changed, a row for a screened item draws nothing,
    and opening one does nothing: checked before the panel closes, after it closed and before anything names the item
    after an ⌥-click (`MenuBarSearchPanel.activate`). A rename or a ⌘1 to ⌘3 move finds its item through `cachedItem`, which
    drops one behind a lock, so a rename typed before a move behind the lock is dropped.
  - A folder's label (its icon's tooltip and VoiceOver label and the name its `MenuBarItem` reads back) screens members
    by the global lock, falling back to "Folder", and is refreshed on each screening change, written only when it
    changed (`GroupFolders.refreshFolderLabels`; `reconcile()`'s pruning follows the groups alone). A folder icon's
    Layout tile, list row, inspector header and icon picker title name it from its group as they are drawn
    (`GroupFolders.shownName`), so they never wait for that write, which the settings process reads later still; the
    picker's title follows while it is up. `MenuBarItemDisplayName` reads the saved label fresh, never from its memo, so
    no reader keeps a label for the session (a folder rename on main had the same staleness). The Groups tab shows no
    "not running" badge for a screened member.
  - Known limits:
    - A reader of `MenuBarItem.displayName` gets a folder's saved label, which the app writes on the main-actor turn
      after a screening change; the settings process reads it through `cfprefsd`, with no order against the link's
      `state`. One that draws in between keeps the old label until it draws again. The Settings Layout pane's
      out-of-room warning (`OutOfRoomSync`) names a folded folder icon through `GroupFolders.shownName` instead.
    - The Groups tab's drop of items on a group (`LayoutGroupNavigation.add`) isn't refused for a locked member: it adds
      only items a bar drew to a stored group, from every item, as on main, and its undo name and section refusal are
      screened.
    - A group main already stored under a derived name, from an automatic cluster, keeps it, because it can't be told
      from a typed name. A person can clear the name in the Groups tab.
  - The settings process follows the app's gate through the observed status `RevealLockSettingsLink.state`
    (`LinkState`: lock epoch, security generation, screening revision). The first is a baseline; a later one whose epoch
    or generation moved relocks it, and one whose revision alone moved has its lists read the saved record again
    (`RevealLockLinkStateFollower`). None grants. The design's session ID isn't carried: a host restart closes the link,
    which relocks.
- **What a relock takes down (06#5, 06#10, 03#4, 04#1.3; H-LOCK PR 6a).**
  - Tooltips. Each custom tooltip asks its owner before it shows (`CustomTooltipController.canShow`): a Layout tile's
    shows nothing for an item behind a lock for its bar's host, a stand-in slot's nothing while its bar's section, or
    the item it stands in for, is locked for that host (`LayoutBarArrangedView.mayShowTooltip`,
    `LayoutOpaqueSlotDescriptor.itemIdentifier`), and a Rebrab Bar item's nothing for an item behind the lock, or with
    no app state to ask. Its text is worked out as it shows (`textNow`; a tile stores none), so a folder icon's tooltip
    in a bar held through a relock, or the Rebrab Bar's before its saved label is written again, names no member behind
    the lock. A relock dismisses the shared tooltip (`hideLockedPresentations`, the settings process's included), as
    Zen's start does when it ends a grant (`clearAllGrants`) and the Layout window's close does, and an owner that leaves
    its window or goes cancels its own. Debug builds alone carry the test presenter
    (`CustomTooltipController.panelForTesting`).
  - The Rebrab Bar's folder panel. A relock closes it while a member is behind the lock, as each is while Hidden, where
    they live, is locked (`RevealGate.closesFolder`); the sections keep their state. The rule is a member behind a lock
    now, not newly: a folder with one already locked closes on any later relock, which fails closed. A folder opening
    over a Hidden presentation stays: the relock that ends Hidden's grant runs before its members are set
    (`adoptPresentation`), and its listing is screened. A press from the folder panel, by pointer, keyboard or
    Accessibility, closes the folder rather than hiding Hidden, and ends no grant (`ThawBarItemView.pressClosesFolder`,
    `closeBeforePress`).
  - Recent Moves. A move's record carries its item and the item it was put beside (`MoveRecord.itemIdentifier`,
    `anchorIdentifier`). The Troubleshooting page and the settings link's `moves` status list only records whose item and
    anchor aren't behind the lock, and none missing either identity while any lock is on (`mayBeShown`). Once logging
    goes off, or with no gate to screen by, the link sends an empty snapshot if it had sent moves.
  - The Hidden items snippet. While Hidden's lock is on, granted or not, it lists nothing and says "Hidden is locked.
    Open Hidden from the menu bar to see its items."; otherwise it lists the screened inventory without any item behind
    a lock that's on (`RevealGate.isConfiguredLocked`), since the system keeps a card past any grant. It lists no folder
    icon (`isUserActionable`), so no saved label, which follows grants, reaches a card. Each
    `screeningRevision` bump asks the system once, on the next turn, to build a card it shows again
    (`HiddenItemsSnippetReload`; Debug builds alone carry the test reload, `reloadForTesting`).
  - The icon picker's title and lock tasks end when it closes (`ItemIconPicker.Tasks`).
  - Known limit: source can't settle whether macOS builds again a card it archived before a lock was turned on. A live
    check is flagged.
- **What a refusal or a capture tells a person (02#1, 2.2, 2.3, 2.7; H-LOCK PR 6b).**
  - Every Layout refusal that names an item, an app or a group carries what it names
    (`LayoutBarFeedbackCenter.ScreenTarget`, set by `Refusal.naming`): the item's own refusals (it can't move, its app
    isn't responding, a missed drop, a menu move that failed, a new item's placement, answered or not, the out-of-room
    warning's), Move to Hidden's that names the app, and a group's by its members (a blocked move, a regather, a folder
    that ended, a drop from another section, a folder edit refused during a swap). `RevealGate.screenedRefusal` puts the
    target's title in place of the refusal's own while what it names is behind a lock, and its message where the
    message names the app or, for a blocked group move, a member, when it's announced and as `LayoutRefusalNotice` shows
    it, so a notice up after a relock names nothing it covers. A group's screened title, "About a group with locked
    items", stands in for one that names a member and says nothing of why. A group move the lock or a held layout
    refused names nothing, so `naming` leaves it be (`Refusal.namesNothing`) and it keeps its own title, which says
    why. It answers by the global lock, inside an unlocked host too, which shows less there. Only a swap's landing
    refusal also fails closed for an owner it can't resolve. `RevealLockRefusalNamingScanTests` pins `naming` in the
    source (#501): each call of a maker with a parameter called `name(s)` or `…Name(s)`, each interpolating `Refusal(`
    outside one, and each other function returning a `Refusal` that interpolates, has `.naming(` on it or on a group
    around it, or is allowed by file, count and reason. It reads text, so it misses a name built elsewhere (the menu
    move's), `.init(`, `Self(`, a maker returning `Self` and a convenience `init(itemName:)`.
    A move's HUD (`MenuBarSearchItemActions.showMoveResult`, for every move through `move` or `performMove`: Search's
    menu, Layout's tile menu, list row, keyboard and Move to action, the out-of-room warning's and the notch's) names
    nothing of an item the global lock screens as it posts, as `announceMissingItem` does, a move into a locked section
    included ("Moved a locked item to Hidden"). It shows once, so it isn't screened again.
    Layout's untitled-drift notice (`UntitledDriftNotice.rows`) names no app with an item behind the global lock: such
    apps fold into one pill that names and counts none, says to unlock to see whose they are and offers no Forget
    Missing Items, which is refused again at the click (`UntitledDriftNotice.forget`, #501), as its redo is: a refused
    redo changes nothing, is used up and says to unlock first, naming nothing.
    Unlike the HUD, the notice is worked out again on each screening change (`screeningRevision`), so a relock takes an
    app's name off while it's up.
  - A group edit refused from Search shows Search's HUD while Search is up (`LayoutGroupEditScreen`), as its other
    refusals do. A tile menu disables Group With's partners, Add to Group's targets, Remove, Show as a Folder and
    Ungroup while an item one involves is behind a lock for its host (`LayoutGroupEditScreen.mayEdit`), and the
    selection menu its Group, Make Folder and Add to Group's targets (`mayGroup`, `mayMakeFolder`, `mayAdd(to:)`), each
    given its state as it's made, which `ClosureMenuItem` answers AppKit's validation with (#502); `admits` still
    refuses one chosen after a relock. A bar an inspector or a drag holds thaws and redraws once a stand-in slot's item
    goes behind a lock for its host, as it does for a tile (`LayoutBarContainer.screens`).
  - Capture Hidden Items' prewarm reveals and tallies only the screened inventory. A batch's pairs are checked again,
    by the requested and the live item, right before its screenshot, keeping only the open ones and taking no
    screenshot if none is left, when the next batch goes on (`MenuBarItemImageCache.admitRevealedBatch`), and once
    more before anything of it is published, its pass kept to them (`commitUnscreenedBatch`). The session's `defer`
    conceals everything it revealed, and a pair taken out doesn't use up its item's retake. The result says whether a
    hidden section was locked (`HiddenItemCaptureResult.hasLockedSections`), never how many items or which, and the
    button says "Unlock your locked sections first to capture their items.", asks again after the capture, dropping
    the names of a result a lock came on after, and works its message out again on a screening change, naming nothing
    while any lock is on.
  - The opened-item capture photographs an item a press opened, once its menu closes. A press on an item behind a lock
    opens it on an item grant, which outlasts the press's own hide of its section (a benign `relock()` keeps item
    grants), so its commit publishes only while no lock screens the item or a current item grant opens it, by the
    requested and the live item (`MenuBarItemImageCache.mayPublishOpened`). One whose grant ended (a full relock,
    Zen's start, the grant's expiry) before the commit gets no picture.
- **Where it is checked.**
  - `MenuBarSection.show(…, origin:)`: showing Visible (the Rebrab icon) counts as revealing Hidden. A `.request` asks
    once, then reveals: a click, hotkey, menu, URL, App Intent, search or the Settings page's open-bar button. A
    `.gesture` (hover, scroll) or `.automatic` reveal (module holds, Always Show, alerts, the Zen restore) is refused.
    Unclassified callers default to `.automatic`. Before the lock, the Zen gate (MB-REV-016,
    `MenuBarSection+Zen.swift`): during Zen a `.gesture` returns at once, before it owns anything, so it never asks.
  - A dialog raised before Zen starts and answered after it grants nothing: `activateZenMode` calls
    `RevealGate.noteZenStarted()`, which `unlock`, `unlockingItem`, `confirmsUnlock` (the settings process's Unlock) and
    `authorizeSwap` (a swap's own dialog) check like the security generation. The dialog that's up records the Zen start
    it was raised in: a reveal asked for after Zen began doesn't take its answer and asks for itself, and one asked for
    before Zen began that is still waiting raises none. A dialog to turn a lock off isn't affected. A move out of a
    locked section asks through `unlock` too, so its dialog answered after Zen began moves nothing; the move can be made
    again.
  - Zen's start also ends every reveal grant (`noteZenStarted` → `clearAllGrants`), which re-plans the hiding at once
    (`sectionController.refresh()`), so an item opened on its own grant goes back behind the lock; a press admitted
    before it stops at its next commit check (`PressAuthorization`, `.zenStarted`). `ZenGrantRevocationTests` drives it
    through `activateZenMode`.
  - During Zen the menu bar deputy stands down (MB-REV-016b). No Menu Bar Access dialog comes up:
    `SettingsURIHandler.admitDeputyForDispatch` and `IntentDeputy.admit` refuse a sender that would be asked, after the
    built-in and kept-grant arms and before the dialog (`.zenActive`; the HUD in `AppDelegate`, `zenModeIsOn` for the
    intent). Both check Zen again once the dialog has closed, so an Allow that crosses Zen's start is void and keeps no
    grant, and the intents' dialog closes when Zen starts (its `withdrawn` check). `ZenRefusalHUD` shows the HUD at most
    once per sender in 10 s. A press that begins during Zen: `RevealGate.admitItemPress` refuses an `.external` trigger (the launcher,
    intents, `proxy-press`) whose item `MenuBarManager.zenRefusesOpen` (not on show), and an `.interactive` one keeps its
    rule; `processOnlyAuthorization` returns nil, so `proxy-press` goes through `admitProxyItemPress` and presses one
    candidate only if it is on show. `activate-item` checks `zenRefuses` before it presses and again after an
    `activationFailed`, and answers `zenModeOn`. `capturedZenStarts` covers a press that crosses Zen's start.
  - While Zen's end waits for a ⌘-drag, every automatic reveal waits too: Always Show (`standsDownForZen`) and both
    holds read `MenuBarManager.automaticRevealsHeldForZen` (Zen on, or `zenRestoreWaitsForDrag`). A monitoring pause
    unwinds a drag (`unwindMenuBarItemDragForSuspension`) but leaves that restore held; it runs on the next left release
    (`handleMenuBarItemDragStop`) or when monitoring resumes with the button up (`reconcileDragAfterResume`).
    `ZenDeputyStandDownTests` covers both.
  - `requestSwap()` refuses to enter a swap during Zen before it asks, then authorizes each swap or swap-back with a
    per-operation `RevealGate.SwapAuthorization` captured by value in `SwapEnvironment` (bound to the
    grant's `Grant.id`, minted per grant and unique within the gate, `securityGeneration`, and `swapRelockRevision` captured at mint, never writing global `sectionGrants` or
    accepting presentation grants). A presentation's Unlock lives apart from the global grants (06#8), so it never
    overwrites or extends a live global grant and never mints or ends a swap token. Intentionally departing from the blanket "any benign relock ends `.whileUnlocked`" rule (H-LOCK design
    §3.1), `SwapEnvironment.live`'s `prepare()` runs its own `section.hide(using:ownSwapHide:)` inside
    `RevealGate.consumeSwapGrantDuringOwnHide` with an explicit one-shot `RevealGate.OwnSwapHideToken` (forwarded only
    through `MenuBarSection.hide` -> `RevealGate.relock` -> `hideLockedPresentations` ->
    `ThawBarPanel.close(ownSwapHide:)`, never ambiently; ordinary `hide()` / `close()` pass `nil` and nested consumes
    are refused), transitioning the token to `.consumedByOwnHide` bound strictly to that own hide (preserving original
    epoch, `securityGeneration`, and deadline while rejecting any unattributed relock/hide/close or item-grant change
    inside `hide()`, or any subsequent relock, targeted `endItemGrant` revocation, live item-grant replacement in
    `giveReturningID(item:)`, Zen's `clearAllGrants`, section-grant change, hard relock, or expiry) so a Swap Back started while Hidden is revealed does
    not self-invalidate at its own hide. Forward `commitSwap` and `commitBack` recheck `revealLockAllows()` before
    preparing, after async reads, and again synchronously inside `SwapEnvironment.commitIfAuthorized` ->
    `commitProfileEditIfAllowed` after `profileEdit`'s position-table scope read and immediately before persisting
    `SwapMemory` and publishing controller membership (`record = next` written synchronously before return, before any
    `Task` or `DispatchQueue.main.async` relock can run; known limit: the deadline is checked once per synchronous
    commit turn on the main actor). `prepare()`'s moved IDs are staged until an authorized commit; a paused pending
    explicit Layout apply stays owned in `AuthoredOrderApplySlot.suspended` (preserving its authored order and
    physical-apply guard across routine cache mirrors via `adoptMirroredOrder`) until either a superseding layout
    commits (`noteSupersedingLayoutCommitted`, with profile apply, backup restore, reset, and Rebuild cancelling any
    pending Layout apply via `cancelPendingSectionOrderApply()`, and user ⌘-drags superseding it via
    `recordExternalMoveOperation`) or the swap/stopping operation leaves the lane idle (`RepairLane.onIdle`, covering
    normal `leave` and cancelled-after-admission leaves), reconciling with current Visible membership on resume
    (treating an empty Visible list from an installed operational controller as authoritative and removing the empty key
    like the mirror does, clearing the physical-apply guard without scheduling an apply). Known limits: a Layout drop
    made while a stopped swap's edit is paused can be reverted when that edit resumes, and after a stale lane takeover
    (`expireIfStale`) a paused edit resumes at the next ordinary lane idle rather than at once. `mayCommit` reports
    `"Hidden is locked"` on lock refusals. Late swap feedback screens locked items and apps as data before formatting
    (including unread confirmation items by ID) into at most one generic locked outcome per message (never revealing
    counts or distinct reasons across buckets), `SwapWriteScope` landing refusals (including `ArrivalPlacement`'s shared
    `SwapWriteScope` writes) carry verified pairing/allowance target identity (comparing live PID bundle IDs only
    against a captured bundle ID, never inferring a bundle from a location string, and failing closed when unresolved
    while any lock is active) and screen dynamically at announcement and render (observing `layoutRevision` from the
    installed controller's `layoutChanges` for all target shapes; every other refusal that names something carries its
    target too, above), and recovery (`tradeBackAndClear` via `tradeSwapBack`) stays separate and exempt. The swap's
    commit checks Zen
    again (`SwapEnvironment.zenAllowsSwapIn`, in `SwapController.mayCommit`, in the same main-actor turn as the final
    `commitIfAuthorized`), so a swap pressed before Zen began, or queued behind a swap back, never commits during it; a
    swap in force stays, and swapping back runs. `presentAlwaysShowTarget` never presents a locked section.
  - Zen's end during a ⌘-drag (MB-REV-016): `deactivateZenMode` reads `HIDEventManager.isDraggingMenuBarItem` and,
    during a drag, sets `zenRestoreWaitsForDrag` instead of restoring; the gestures are allowed again at once.
    `HIDEventManager.handleMenuBarItemDragStop` first records whether Always Hidden was out at the drop
    (`MenuBarItemManager.noteDragStopped`, read once by `noteUserMenuBarDragEnded`), then runs the held restore
    (`finishZenRestoreIfPending`), once, and only while Zen is still off.
  - Item opens: `clickConcealedItem`, the URL `reveal-item`, the reveal-item intent and search's Show Without Clicking
    ask for the item. So does an item whose app has another item behind a lock, which per-app hiding keeps off the bar
    until it's opened on its own. Every press and synthetic click carries a grant-bound `PressAuthorization` checked
    synchronously against the mirrored `PressCommitGate` right before every OS submission (`AXUIElementPerformAction`
    and `makeEntryEventTap` mouse-down).
  - **Exhausted external triggers (R5):** when every open method fails for an external trigger (`rebrab://activate-item`,
    Launcher, Activate Menu Bar Item App Intent, or `rebrab://proxy-press`), `clickConcealedItem` still records `nil` in
    `LearnedOpenMethods` while authorization is valid, then conceals and cleans up its reveal and grant immediately
    rather than leaving the item shown for the temporary interval (interactive triggers still leave the item shown briefly).
  - **AX timeouts, positive identity, and synthetic delivery (R1-R4):**
    - The process-wide system-wide AX messaging timeout is configured once at launch (`0.25 s`, in the app, Settings process,
      and `RebrabAXHelper`) and never mutated per call. Accessibility trust and `AXUIElementCopyElementAtPosition` run only
      in the aim and post-settle phases (off the event tap), requiring a confirmed `AXMenuBarItem` / `AXMenuBar`-child
      container passing `AXStatusItemMatch.matchesHitTest` and `CFEqual` container continuity between aim and post-settle.
      Unanswered or unconfirmed hits refuse (Rule A sole-item fallback is removed from PR 1 until identity continuity can be
      proved independently).
    - Inside `makeEntryEventTap`'s mouse-down gate, `AXStatusItemMatch.verifyContainerInTap` runs ONLY per-element reads
      under ONE absolute 50 ms deadline (no system-wide hit-test and no trust query), re-arming
      `AXUIElementSetMessagingTimeout` to the remaining time before every AX message (declining below the 5 ms floor without
      rounding up and failing closed on setter error; reading `AXFrame` in one message and falling back to re-armed
      `AXPosition` + `AXSize` only when `AXFrame` is unsupported). It verifies owner PID, current AX frame containment of
      the frozen point in both X and Y, confirmed container status, live `CFEqual` bar membership, and explicit-first
      labels. AX error statuses (`AXReadResult.error`) stay distinct from benign attribute absence (`.noValue` /
      `.attributeUnsupported`) and always fail closed on press paths, while menu-bar listing retains lenient per-field
      `AXRawElementLabels.extract`.
    - Every present explicit stable AX identifier across expectation/aim-pin, container, matched bar member, and leaf is
      compared before volatile-title canonicalization or title comparison so conflicting IDs refuse even on volatile owners
      while valid live-text changes with consistent IDs still pass.
    - Synthetic mouse-up releases post synchronously on the mouse-down submission path (`afterPost`, independent of the
      exit marker), followed by a bounded routing settle before `withPointerParked` restores the cursor. A barrier
      acknowledgment failure after mouse-down submission throws `EventError.clickSubmittedAcknowledgmentLost` and never
      retries the submitted click or dispatches a subsequent fallback method in the concealed-open plan.
  - `proxy-press`: while any lock is on, the app's one listed item asks if it needs a grant. A press with several
    candidates behind a lock, or with no item listed, is refused for any app, so a parked item of an unrelated app
    can't be pressed then either. After asking, only the checked item is opened, through the shared activation path.
  - `move-item`: a move out of a locked section asks. Both are checked again right before acting.
- **The backstop in the plan.** `SectionControlContext.lockedSections`, `isOpenedItem(_:)` and `isCaptureLeased(_:)` are
  requirements, with defaults of none and false. `RebrabSectionController.currentPlan()` (`+RevealLock`):
  - drops a revealed section that would show a locked one;
  - leaves out a presented item behind a lock, unless it was opened after asking or the capture lease covers it (#499,
    Presentations above);
  - keeps an app hidden while it has an item behind a lock, unless it has an item assigned to Visible.

  The lock only ever adds hiding: an app the plan hides stays hidden. Owners come from the record's assignments, never
  from the last applied plan. An unassigned item follows its app's assigned sections and never counts as Visible.
  Lists use the same rule (`RevealLockOwners.lockSections`).
- **Clock and Notification Center.** The Privacy switch allows an ordinary completed
  click or matching shortcut to lift an active Standard assertion. This can expose even
  locked items while the panel opens or closes. On a November 2026 setup a roughly
  0.4-second lift left an icon drawn for 1.9 to 2.1 seconds. That observation predates
  the current release. The 1.2-second lock limit caps the requested lift, never the
  time macOS takes to draw the change. Users can disable the bridge. Neither Zen mode
  lifts its assertion, even if the clock is kept on screen.
- **Lists.** These leave out every item behind a lock, by assignment, whatever bucket it is drawn in (Always Hidden
  switched off, say):
  - search;
  - the Layout item list, the inspector's Same app list and the Groups tab's member names;
  - Hotkeys' item rows and Advanced's alert-reveal list;
  - the profile preview;
  - the Rebrab Bar, its Settings preview and folders, macOS's folded Visible items in Hidden's list included;
  - Layout's out-of-room warning: its names and its Move to Hidden;
  - Shortcuts' suggested items, the hidden-items snippet and the launcher's `list-items`;
  - the missing-item notice, which turns generic.

  A Layout bar shows a placeholder until its own host unlocks it. The item list (`MaintenanceTools.writeItemList`, used by Troubleshooting and `dump-items`)
  writes nothing while a lock is on. Moves read the whole inventory, not the screened one, but it is still what publication published (`DisplayedItemInventory`, #282).
- **Moves.** A move out of a locked section asks once and runs under a `MoveCapability` for exactly that move
  (RevealGate+MoveCapability, wringer 01#10): its keys, with the keys it strands and, under Per-app, its apps' absent
  items; the locked sections each key leaves; and the sections each goes to. It writes no section grant, so lists,
  reveals, presses and swaps never see it. It's task-local (`MoveCapabilityScope`, which also keeps the live ones, by
  id, so `RevealGate.swift` holds none of it): the move's seat and commit inherit it, `ExplicitLayoutEdit.automaticTask`
  strips it, and it ends when the move returns, in a cancelled task, at a hard relock (`relockAndHide`), when a lock is
  turned on, and at its deadline, read each time. A move inside one it covers runs at
  once. Move All, Search's Move to, Layout's undo and redo, group moves, ArrivalTriage, `move-item`
  (`LauncherEnvironment.authorizedMove`) and the folders' restores all use it; `admitsMove` is gone. Its `refused`
  callback runs instead when it's cancelled or refused, so a group edit waiting on a folder's restore is dropped with it
  (GroupFolders+Dissolve, #300). An undo or redo registers its inverse at once (`DeferredInverse`): when the move asks
  first, it fills it only with what landed; when it asks nothing, it fills it whole at once, so an early Redo still runs.
  Folder on and Add to a folder are one transaction each (GroupFolders+Transaction, 02#10): worked out on a scratch copy
  of the groups, with the group edit fixed then over the items live at that moment, authorized once, and worked out
  again under the capability. A swap, changed groups, an Add to's folder no longer one, a waiting dissolve of the same
  folders, a plan that differs (the folders it ends, what it moves, a restore's destination, the section it moves to), a
  key the answer doesn't cover or the commit would skip, and hiding that can't take the items each refuse it before
  its first write. No folder restore inside it asks again: one its answer doesn't cover is refused
  (`GroupFolders.inTransaction`). A changed group or lost coverage posts the “groups changed” refusal.
  When Ungroup and Folder on share a prompt, either can resume first. A still-pending Ungroup blocks Folder on
  without a notice. A completed Ungroup changes the group snapshot and triggers the notice. In both orders only
  Ungroup writes. `FolderTransactionRevealLockTests` holds one task after the shared answer and before the
  gate rechecks it (`MoveCapabilityScope.afterPromptForTesting`, Debug only) to exercise both orders. A move
  refused even so takes back the group edit, the flag and the notes, but not another folder's dissolve: that folder
  stays ended, its members where the restore put them, its group plain. The commit works out its stranded keys again
  after the restore has rewritten the record, so one the lock keeps can still be skipped there: a commit that moved
  only some of the planned items counts as refused (`commitMove`), and what it did move stays where it went. The controller's commits check again (`SectionControlContext.allowsMove`)
  over every key they move, stranded keys included, before anything else they do (01#7): `assignGroup` returns
  `.lockedSection` (atomically; otherwise it skips the locked items), `setSection` returns false, and `setSectionOrder`
  holds out only a never-assigned item the lock keeps, so the rest of an order and Sort still land. A refused
  single-item move (an anchored system item's bar drop included, `LayoutDropCommit.recordAnchoredDrop`) schedules no order
  apply and no concealed write and isn't reported as moved, and an app's absent items go along only after a commit that
  landed, and only those of the items it put there (`commitKeepingAppsTogether`). A new item's join to its app that the
  lock refused is remembered on its own (MenuBarItemManager+ArrivalSiblings), apart from the mover's refusals, until the
  item leaves the bar. A ⌘-drag's adoption records a move out
  of a locked section only for an item whose own grab found it unlocked by a live global grant (`DragUnlockProof`, kept
  per grab; a later grab of the same item replaces it). A group move the lock refused is reported without the group's
  name (`blockedGroupMove`), and an undo step registered while a lock is on, an undo's or a redo's included, names no
  item or group. A step registered before the lock was turned on keeps its name until it's undone or redone.
- **Never gated:** Restore Original Layout, recovery, safe mode, quitting, and profile and Layout backup restores,
  including a trigger's profile switch. Profile exports, backups and diagnostics carry layout identifiers, locked items'
  included, in files the person chooses.
- **With #76 (merged first):** the presentation-level guard in `ThawBarItems.items` comes before #76's folded Visible
  items are added, so a locked Hidden lists neither. A grant lists Hidden's own items first, then the folded ones.
  `clickConcealedItem` asks first, then takes #76's fresh read, after any dialog. `pressConcealedItemInPlace` checks
  `mayStillPress`, then `HostedPressRule`. Tested in `RevealLockFoldedTests`.

### Floating Capsule menu-frame refresh (NS-CAP-001)

`NotchSuiteController.islandScreens` passes chosen displays with a crowded capsule to
`IslandController.waitingCapsuleScreens`. The Island's existing click and timer backstops use
`onMenuFrameRecheck` on those displays even before an Island unit can draw there.
`NotchMenuFrames.recheck` reads the frame and refreshes the screen geometry when it changes.
A missing frame keeps a waiting capsule hidden while those backstops continue to reread it.
The app also requests this read when status items move on a display where they crowd out the
capsule. Waiting-screen reads pause while the menu bar is hidden or a hidden section is revealed.
The display remains eligible when the section closes, even if its last frame is still missing.
See [ADR 0016](adr/0016-build-the-notch-suite-in-process-on-a-new-island-shell.md)
and `IslandEarsTests` and `NotchEarsTests`.

### The notch tray's display (NS-SURF-019's seam)

A shared NotchCore, NotchCoreUI and NotchIsland edit (ADR 0016 §7), shipped on its own before NS-SURF-019's page. It reaches no menu bar seam itself. It lets a tray page know
which Island draws it, and lets a page be offered only on some Islands.
- **`\.notchDisplayID`** (`NotchCoreUI/NotchSurfaceEnvironment.swift`): the display of the Island that draws the tray
  page, beside `\.notchSurface`. `IslandModel.displayID` holds it. `IslandUnit` sets it in `init` and
  `update(screen:)`, and `IslandView`'s tray puts it in the page's environment. It's nil outside an Island.
- **`NotchTrayPage.isAvailable`** (`NotchCoreUI/NotchModule.swift`): `(NotchSurfaceKind, CGDirectDisplayID?) -> Bool`,
  true by default. `NotchTrayPage.available(_:surface:displayID:)` filters a list in order. `IslandUnit.offeredPages`
  applies it with the unit's surface and display, and `apply` sets the open tray's pages from it.
- **Callers today:** NS-SURF-019's page (below) is the one page that sets `isAvailable`, offered only on the main
  display's notch. Every other page is offered everywhere, as before.
- **Tests:** `NotchTrayPageAvailabilityTests` (the pure filter) and `IslandTrayPageDisplayTests` (a unit's display, the
  page's environment, and the filter by display and surface).

### The notch's "Under the notch" page (NS-SURF-019)

An app-owned tray page (`Thaw/Notch/UnderTheNotch/`) that lists the
Visible items macOS folded behind its » on the main display. The page is available
in Release on the main display’s physical notch. The floating capsule omits it.
It asks for no permission, takes no picture, presses nothing and makes no Accessibility or event call of its own; a
source scan (`UnderTheNotchSourceScanTests`) holds its three files to that. Its calls:
- **`NativeOverflowPresence`:** the folded listing (`listings`, `matches(on:)`), `keyedMatches(on:)`, `isListing` and
  `isListingPending(on:)`, the observable `answer(on:)` and its `revision`. As it opens, `refreshAnswers(displays:controller:)`,
  which copies the section controller's last reported answers (`RebrabSectionController.overflowObservations`) and never
  calls `filteredOverflowState`, so the page warms no read, schedules no recheck and reports no change; then the open
  read's entry point `listNow(covering:items:store:)`. The main display stays covered by every listing until the page
  goes (`stopCovering(_:)`). State 4's evidence is the main display's own `ReadEvidence` (`read(on:since:)`,
  `hasCurrentRead(of:since:)`, `hasFailedRead(of:since:)`), dropped with the listings. The page never calls
  `refresh(displays:from:)`.
- **`RevealGate`:** `isScreened` for every row, `lockedSections` and `settingsRevision` read whole so a lock or a grant
  redraws the page, and `lockedSources(ofMoving:)` at the click.
- **The move's re-check:** `OutOfRoomWarning.stillFolded(_:keyed:appState:)`, factored out of Move to Hidden and shared
  with it, then `HidingPlan.concealsAlone(_:record:live:)` (#180's, shared with Layout's Move to Hidden), over the
  controller's `sectionAssignment` and every live item by canonical identifier, as Layout asks it.
- **`MenuBarSearchItemActions`:** `crossSectionGroupMembers` (a grouped item offers no move) and `move(_:to:appState:)`.
- **Pictures:** `MenuBarItemImageCache.image(for:onlyIfStable:)`, the in-memory picture only while Screen Recording is
  already granted (read once per body) and the item's look is `.stable`. It captures nothing and writes nothing to disk;
  a hit moves the item up the cache's in-memory access order.
- **Safe mode:** the shell's call marker `underTheNotchDraw`, held while the page shows.
- **Tests:** `UnderTheNotchRulesTests`, `UnderTheNotchPresenceTests`,
  `UnderTheNotchMoveTests`, `UnderTheNotchSuiteTests` and `UnderTheNotchSourceScanTests`.

### Live Accessibility trust, taps, startup recovery and Debug probes

- **Live Accessibility trust (`LiveAccessibilityTrust`):** `StandardAllowListHider.reapplyOnce` checks live
  Accessibility trust before and after `await assessment.activate` (and `AssessmentModeController.invalidate()`
  tears down in-flight assertions immediately); `MenuBarMechanism.unavailableReason`, `canWriteTable`, `apply`,
  `applyPerApp`, `replayLeftoverPerAppHides`, and `menuBarAgentRestarted` enforce live trust. `PositionTableStore.write`,
  `PositionTableStore.forget`, `PositionTableStore.restore`, `AppAllowanceStore.setAllowed`, and
  `MenuBarController.withAccess` accept an under-lock `authorizeBeforeWrite` / `authorizeBeforeRetry` check so
  trust and `AccessibilityTrustGeneration` are revalidated under `MechanismLock`, immediately before journal
  cleanup in `perAppPass`, and after bookmark-reactivation retries before `preferences.write` (rolling back any
  pre-write journal update if authorization lapses before writing preferences). `PermissionWatch` keeps an
  independent Accessibility baseline so direct `refreshPermissionsState()` calls cannot swallow a loss transition.
  A trusted watch read or ordinary apply can reserve pending Per-app replay. Each pass checks mode, concealment
  revision and live trust under the journal lock. Both use the tracked-switch state table below.
  Standard keeps existing Per-app hides until a confirmed assertion conceals the apps. While Control
  Center access, Accessibility or Standard's assertion is refused, apps have the same visibility as
  their section peers under ordinary apply, and the refusal is shown. Once access returns, the next
  trusted apply or pass verifies interrupted writes and applies the current plan. An apply superseded
  while waiting recomputes its plan before waiters return. Repeated plan changes yield to apply until
  it exits or the unclaimed settle window ends.

- **Active taps and Clock bridge (`HIDActiveTaps`, `NotificationCenterActivation`, `EventTap`):**
  For Standard hiding, `HIDEventManager.systemClockItem` uses the local clock’s width
  across the full height of the destination menu bar. It mirrors another display’s width
  and right inset only if there is no local clock frame. The hit area is clipped to the
  bar, so an oversized Accessibility frame cannot claim the app below. See
  `ClockActivationHitTests`. Top-edge clicks on displays with different clock widths
  still need a live check. `SectionHiding.requiresClockBridge(for:)` reads the live
  assertion. A switch-only plan or an absent target does not intercept a click.
  A held click, cancelled drag, modified press or changed target cannot trigger a
  plain synthesized click. After mouse-up, the queue waits for the minimum settle
  period, then checks release, current target and trust again before sending.
  `HidingPlan.isClockRelease` allows only a Standard assertion drop. Verified Apple
  items, presentation tokens and configured locks survive. Both replay providers use
  the ordinary plan. An expired lease, changed method or new Zen session cancels the
  release. Restoration follows the panel with a monotonic timeout. See
  `NotificationCenterTapRevocationTests`, `NotificationCenterActivationTests` and
  `AppleMenuItemsTests`.
  `HIDActiveTaps.tap(_:)` checks `!isStoodDown && isTrusted()` before returning a cached tap, `EventTap.enable()`
  checks `admitsCreation` (zero TCC reads for passive `.listenOnly` mouse taps), `standDownActiveTaps` immediately
  cancels `notificationCenterActivation` (restoring concealment), marks any swallowed Clock press balance-only
  through regain (retiring on its matching release or original press-token-keyed 2 s deadline without replaying
  or taking a new lease), `handleClockActivationTap` swallows the owed drag/mouse-up without replaying or
  claiming new presses, and `NotificationCenterActivation.replay`'s `send() -> Bool` immediately restores the
  concealment lease on final-send trust refusal.
- **Startup recovery (`AccessRecoveryState`, `OnboardingSequencer`, `RecoveryAutoFinish`, `OnboardingLink`):**
  The host opens startup recovery in its own process for returning users without Reduced Mode. It tracks the
  request and actual window visibility separately, and keeps the local window open until acknowledgement.
  A pre-appearance grant can start a finish. After a rejected or failed request, the surface rechecks permission
  preflight and retries while eligible up to its retry limit. The first send also preflights. Removing the surface
  cancels its request and retires the Settings transport waiter.
- **⌘-drag origin (`DragPressOrigin`, `DragOriginBridge`):** Drag admission requires a recorded press-time origin
  (captured on left mouse-down, never falling back to the live pointer), evaluates `drawnSeat(at:)` and
  `managedItem(appState:at:)` before a menu-bar-band-gated Window Server fallback, delivers immutable
  `DragPressOrigin` synchronously on `@MainActor` to `noteDragStarted(origin:)`, clears `pressLocation` on every
  release, and clears the press origin and unwinds any active drag when monitors are suspended.
- **Debug-only `OverflowSpacer`:** Compiled out of Release (`#if DEBUG` + `AppDelegate.shouldStartOverflowSpacer`);
  in Debug builds, `apply()` and the resumed `scheduleProbe` task check live trust, cancel on revocation/teardown,
  use a structural-only AX source (`OverflowSpacerAXSource` + `AXHelpers.structuralAttributes`) with per-call
  authorization boundaries that requests zero AX text attributes, allowlist standard AX roles, and log via a
  private `os.Logger` `.debug` sink (`privacy: .private`).

#### Tracked switch journal states

`AppAllowanceStore` applies the same discipline to every switch write: ordinary apply, automatic replay,
explicit batch restore (`restore`) and a temporary reveal (`present`). The journal lock covers the preference
write and its verification.

| State or event | Recorded transition | Caller behavior |
| --- | --- | --- |
| No entry | An observed switch value has no Rebrab write recorded. | Ordinary apply can hide it if the plan asks and no session opt-out exists. Replay and batch restore have nothing to restore. |
| Write requested | Save an unconfirmed write with the observed previous and intended values. Preserve the original restore value across repeated attempts. | Every caller stops before writing if the save fails. |
| Refusal before effect | Restore the preceding entry only when nothing was written: authorization refused before the write, the preference adapter's access check refused before it set anything (definitive, so no read is needed), or the preference write itself was refused and a read shows every switch still at its previous value. | A bookmark reactivation retries the same operation. A refusal from the write itself without such a read keeps the unconfirmed write, since its effect can't be determined. A write that completed is never rolled back: a read-back that doesn't show it is a failed verification (next row). |
| Crash or failed verification | The unconfirmed write remains. Either side of the intent can be Rebrab's value. | The next pass reads the switch and applies the current plan. Recovery can list an interrupted hide or reveal (`rebrabctl status` says an unconfirmed reveal's effect is unknown) and reads the switch before restoring it. The ordinary show leg puts an unconfirmed `rebrabctl show` of an app that was off before Rebrab's first write back off, its original; a confirmed one stays on. |
| Confirmed | Read-back makes the verified value Rebrab's latest value and clears the intent. A batch confirms each switch its read-back shows; only the others keep their intent, and the batch reports the incomplete write. | Callers compare later reads with this confirmed value, including when the requested value is already set; that no-op checks authorization before it changes the journal. |
| Resolved | The verified value equals the original and the restore is current. Remove the entry. | Ordinary apply resolves immediately; its show leg puts each entry's original back. Batch restore drops what it verified. Temporary reveals keep their recovery entry. Replay resolves only while its plan is current. |
| Plan moved | Keep the verified entry, even if the switch is back at its original value. | The superseded pass yields to the current plan. Per-app reapplies it: a confirmed-on switch the plan now hides is owed reconciliation, which, like an unconfirmed write, bypasses replay's backoff and probes a cached grant lapse. Standard conceals with its assertion when available. |
| External value | A present value outside the confirmed value or unconfirmed intent retires the entry. | Replay and ordinary apply record the session's opt-out. Publication discards opt-outs older than an explicit hide request for that app. Batch restore reports and drops the entry without an opt-out, unless forced. |
| Missing value or empty read | A missing switch keeps its entry. An empty list with tracked entries stops the pass and reports a refused read. | Ordinary apply, replay and batch restore leave those switches and their journal entries intact. Known behaviour: while an app is missing from the list, an unconfirmed write or an owed reconciliation for it keeps replay running at every apply and Accessibility watch read, without backoff, until the app returns or, for a reconciliation, the plan stops hiding it. Nothing is written, so nothing on the bar changes. |

Replay stops the whole pass for a trust loss, a stand-down, a plan change, an access refusal or an empty list. A
failure that belongs to one app, such as a malformed pair or an unverified write, is reported and the other entries
are still replayed. Under the Debug write scope (`TestingWriteScope`), replay switches off for the plan only scoped
apps, as ordinary apply hides only them. The journal is shared by every build, so it also holds the real app's hides:
replay, the Per-app pass (its show leg and its retirement of an externally changed entry), Restore Original Layout, the
restore of Per-app hides (the recovery screen's, the restore flag's own and the running instance's) and Restore and Quit
leave a journaled app outside the scope as it is, its switch and its entry, and owe it nothing (`TestingOwnerScope`).
A scoped restore switches back on only the scoped apps, so a scoped app whose original was off stays journaled, and it
doesn't put the order table back (its writer isn't limited to the scope's keys): the report says so and Restore and
Quit stays running, with no alert (a modal would block a scripted session) and a log line that the order table is left
to the unscoped app. The restore flag doesn't hand its restore to a running instance under a scope, so a scoped flag
doesn't make a running instance quit, and that instance's next pass hides the fixture again. A scope given as an
executable name resolves for an app that isn't running through LaunchServices (the app's bundle executable). A scoped restore with no
app in scope asks for no grant, and replay with only entries outside the scope asks for none either. The journal format
is version 5: an entry can hold only an unconfirmed write, and version 4 builds refuse a version 5 journal rather than
change it.

### Still off (not M1)

- System menu bar presentation per Space, hover reveal and the reveal strip (macOS has no public
  control; M2 S4 built the global hide and the reveal), MenuBarAgent item sessions, the chevron
  hit-test and the Control Center module directory keep their unavailable implementations.
  Spotlighting is M2 S4's `PresentationController`.
- With the Control Center grant, Layout can name running apps switched off in System Settings
  when that warning takes priority (`SystemSwitchWatch`, `SystemSwitchWarning`). Rebrab needs
  access to `trackedApplications` to tell which apps are switched off.
- Time Machine and Input menu stand-ins remain unavailable. The independently
  consented switch path above manages identified originals.

## Tests

### The fourteen test files that imported the closed package

| File | Outcome |
| --- | --- |
| `ThawTests/Items/DrawnOnlyItemsTests.swift` | Kept. Uses `MenuBarItemAXProvider.syntheticWindowID` and `PositionTableKeys`; reads the saved section from the order itself. |
| `ThawTests/Items/RecordingSectionController.swift` | Kept, against `MenuBarObservedOrderAdopting`. |
| `ThawTests/MenuBar/ReadOnlyPositionStoreSeatingTests.swift` | Kept, against `PositionTableKeys.statusKey(for:)`. |
| `ThawTests/Items/Manager/ThawExtraGlyphTests.swift` | Kept; only the import went. |
| `ThawTests/Items/Support/MoveTargetingTests.swift` | Rewritten: the divider-side test became a same-app cluster test. |
| `ThawTests/Items/TerminatedItemCacheTests.swift` | Rewritten: builds the resurrected cache directly instead of through the package's rebucket. |
| `ThawTests/Items/SystemExtraStandInIdentityTests.swift` | Rewritten: the takeover-item mapping test is gone. |
| `ThawTests/Items/Manager/StandInTestDoubles.swift` | Rewritten: the native-switch and journal doubles are gone. |
| `ThawTests/Items/Manager/SystemExtraStandInLauncherTests.swift` | Rewritten: expects `StandInLaunchError.bundleMissing`; the engine publish/remove test is gone. |
| `ThawTests/Items/Manager/SystemExtraTakeoverCoordinatorTests.swift` | Rewritten: native takeover and journal tests are gone; the module stand-in suite is kept. |
| `ThawTests/Settings/NativeHidingStartTests.swift` | Rewritten: the failure-notice test uses Rebrab's unavailable reason. |
| `ThawTests/System/NativeVisibilityRecoveryLaunchTests.swift` | Rewritten: there is no unreadable record and no bypass. |
| `ThawTests/Panels/LayoutBar/LayoutBarItemInspectorHeaderTests.swift` | Rewritten: with no module catalog, no item warns. |
| `ThawTests/Items/SystemExtraTakeoverCoordinatorStatusTests.swift` | Deleted: it tested the package's takeover engine. |

### Other test changes

- Deleted `ThawTests/MenuBar/RuntimeSectionContextAdapterTests.swift` and
  `RuntimeSectionContextAdapterFallbackTests.swift` with the adapter they tested.
- Deleted `packages/MenuBarModel/Tests/MenuBarModelTests/LegacyConstantsCompatibilityTests.swift`
  with `MenuBarModel.Constants`.
- `SettingsLinkToolsTests` no longer renders the backups list.
- `MenuBarManagerUnsetupTests.noEngine` now expects a group move to be refused with
  `.hidingUnavailable`.
- `ThawTests/Items/SectionControllerTestDefaults.swift` answers the new
  section-controller requirements for the test doubles.

### Re-enabled with M1

These tests exercise Thaw's GPL code over the planner, policy or table. They were
disabled while the stub stood in and run again against Rebrab's implementations;
none needed rewriting beyond the planner fixes they caught (section boundaries are
judged from the snapshot's geometry, and `canAssign` is policy, not availability).

| File (under `ThawTests/`) | Test |
| --- | --- |
| `Items/MoveLandingTests.swift` | A stored section order is recognised from the table, and an unsettled one is not |
| `Items/MoveLandingTests.swift` | An item's weight reads as the section it sits in |
| `Items/MoveLandingTests.swift` | The divider weights describe themselves for the log |
| `Items/RevealStrandDetectionTests.swift` | aPinnedControlCenterControlIsNeverStranded |
| `Items/RevealStrandDetectionTests.swift` | anItemTheRepairLadderGaveUpOnIsNotStranded |
| `Items/RevealStrandDetectionTests.swift` | hiddenMemberRevealedAmongVisibleOnesIsStranded |
| `Items/RevealStrandDetectionTests.swift` | visibleMemberLeftStandingInHiddenBandIsStranded |
| `Items/SectionMovePlanTests.swift` | A boundary move resolves against the dividers and says so |
| `Items/SectionMovePlanTests.swift` | Live planning keeps fixed system anchors between independent segments |
| `Items/SectionMovePlanTests.swift` | Section restores compare live geometry with authored order |
| `Items/SmallReadsTests.swift` | a stored weight is found by the item's own row, and a missing row gives none |
| `Items/StrandRepairPassTests.swift` | A busy bar, a missing divider or a wrapped application menu ends the pass before any write |
| `Items/StrandRepairPassTests.swift` | A cancelled drag aborts the pass and leaves the strands for a retry |
| `Items/StrandRepairPassTests.swift` | A failed drag that left the item where it was earns a trip, which suppresses it at the limit |
| `Items/StrandRepairPassTests.swift` | A pass for a reveal stops before writing once that reveal has ended |
| `Items/StrandRepairPassTests.swift` | A strand that is concealed right now waits for its section instead of being dragged |
| `Items/StrandRepairPassTests.swift` | A verified drag repairs the strand |
| `Items/StrandRepairPassTests.swift` | A write the bar confirms ends that strand's rungs |
| `Items/StrandRepairPassTests.swift` | An item owed a physical seat skips the store rungs and the seat is used up |
| `Items/StrandRepairPassTests.swift` | Cancellation after a write aborts the pass without asking for another |
| `Items/StrandRepairPassTests.swift` | Each rung writes, commits and reads the bar before the next, and the drag comes last |
| `Items/StrandRepairPassTests.swift` | Switching to Manual arrangement after a write aborts the pass |
| `Items/StrandRepairPassTests.swift` | The pass stops picking strands once it has spent its budget |
| `Items/StrandRepairPassTests.swift` | The visible ladder is respaced only for a strand that already failed a pass |
| `Items/StrandRepairPassTests.swift` | Without preferred positions only the structural write and the drag run |
| `Items/StrandSelectionTests.swift` | A Hidden divider whose frame stopped following the bar is judged from its weight |
| `Items/StrandSelectionTests.swift` | A strand still failing after the trip limit is suppressed and seeded; a repaired one is cleared |
| `Items/StrandSelectionTests.swift` | A visible item left of the Hidden divider is a strand, one right of it is not |
| `Items/StrandSelectionTests.swift` | An item owed a physical seat is a strand wherever it stands |
| `Panels/LayoutBar/LayoutBarPaddingViewTests.swift` | Dragging an item across its own bar previews the move and puts the bar back when the drag ends |
| `Panels/LayoutBar/LayoutBarWrapTests.swift` | Dragging an item onto a lower row moves it there |
| `Panels/LayoutBarSelectionTests.swift` | A right click on one of several selected items offers moving them all |
| `Panels/LayoutBarSelectionTests.swift` | A selected item shows it, and VoiceOver reads it and offers the selection's actions |
| `Panels/LayoutDropCommitTests.swift` | anAppItemMovesToAnotherSection |
| `Panels/Search/MenuBarSearchItemActionsTests.swift` | A refusal that system item hiding would lift names that setting |

35 tests in all, all passing.
