# MenuBarControl

Rebrab's macOS 27 menu-bar mechanism (ADR 0014, Decision 3). GPL-3.0-only. No third-party dependencies.

- **MenuBarControlCore** (pure, unit-tested): item keys and location rules (`ItemKey`, `ItemLocation`); the
  position table and planner (`PositionTable`, `PositionPlanner`: whole numbers ≥ 0, never at or below
  Control Center, minimal changes); the `trackedApplications` codec (unknown keys and fields kept); the
  journal (original table snapshot plus recorded ranks; exact Booleans for trackedApplications); and
  `ItemResolver`, which maps MenuBarAgent's drawn items to keys by rank and by the width chain from the Clock.
- **MenuBarControl** (system): container CFPreferences resolved with `dlsym`; security-scoped bookmark grants
  and the open panel; the rank-checked journaled writers; the MenuBarAgent AX reader and press; assessment mode
  through runtime lookups; Standard hiding; and an explicit ⌘-drag. A missing private symbol or class is
  reported as unsupported, never a crash.
- **rebrabctl-mechanism**: the CLI (`help` lists commands). `Support/build-tool.sh` builds, bundles and signs
  it (hardened runtime plus the two bookmark entitlements) and prints the executable path. Run that executable
  directly so it inherits the terminal's Accessibility permission.

## Rules the writers enforce

- **Lock.** Every write, restore, forget and journal update holds `~/Library/Application Support/Rebrab/
  mechanism.lock` (shared by all Rebrab processes); it is released before AX confirmation.
- **Order.** Plan, re-read just before writing (re-plan up to 3 times if another key was added, removed or
  re-ranked), write. Neighbours and the no-tie check count every key, drawn or not; respacing keeps every
  key's order. Only the raw dictionary's planned entries change; a read without `module:Clock` is refused.
  Drawn moves are confirmed by AX (up to 3 rounds); undrawn entries must read back exactly ("recheck on
  reveal").
- **Identity.** Keys with an `Item-N` name when the app has several, or a location shared by two running
  processes, are never moved or pressed.
- **Journal.** Entries record the writing build. Restore puts the bar back to how it was before Rebrab first
  changed it, undoing later moves: trackedApplications first, then every surviving snapshot key back to its
  snapshot value (shifted up if Control Center's value rose) in one write; keys not in the snapshot go after
  their nearest snapshot predecessor, never tying. The journal is cleared once AX confirms.
- **Hiding.** Two backends, and only one is active at a time. Standard (default) uses an assessment-mode
  assertion, held by a detached `_hold` process for the CLI; each change activates a new assertion and then
  invalidates the old one. Per-app (`--per-app`) uses journaled `trackedApplications` Booleans. Switching from
  Per-app to Standard first replays the Per-app journal.

## Observed on macOS 27.2.1 (2026-11-23)

- **Order without normalization.** A granted write moves items within 30–50 ms. MenuBarAgent does not
  renormalize values after a preference write; it does after a ⌘-drag, rewriting untouched drawn items too.
  Items match by rank when values are stale.
- **The grant is what makes MenuBarAgent act.** A process launched from the terminal could read the plist, and
  even write it through cfprefsd, without a grant. MenuBarAgent ignored that write until a bookmark grant existed.
- **Panel needs a launched app.** The CLI calls `finishLaunching()` before `runModal()`; without it the panel
  answers no AX.
- **Bookmarks go stale.** cfprefsd writes replace the plist file, so bookmarks go stale and are refreshed on
  resolve.
- **AXPress blocks.** Pressing a status item blocks until its menu closes, so the press uses a 0.25 s timeout. The
  open menu is the owner's layer-101 window; `AXCancel` on the item's `AXMenu` closes it.
- **Handover.** Switching assertions (activate the new one, then invalidate the old) showed no hidden-app or
  Apple-item flash at about 13 ms AX sampling.

## Tests

`swift build && swift test` runs in memory with anonymized recordings and no live writes.
`Support/fixture/make-fixture.sh` builds the status-item fixture apps used for physical passes.
