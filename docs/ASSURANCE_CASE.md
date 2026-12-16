# Rebrab security model

Rebrab is a local utility for a person signed in to their own Mac. It can change system-wide
menu bar preferences and act on other apps through Accessibility. The app uses the hardened
runtime and runs outside the App Sandbox. The controls extension is sandboxed. No account or
Rebrab server is involved.

[Report a problem privately](../SECURITY.md) · [Permissions](PERMISSIONS.md) · [Network access](NETWORK.md)

## What crosses each boundary

| Boundary | Protection and limitations |
| --- | --- |
| Person to app | Setup checks Accessibility before completing. Screen Recording and the two menu bar file grants are separate. Grant only what you need. |
| App to macOS | The mechanism serializes writes, journals originals and checks the outcome. **Restore Original Layout and Quit…** retains the record when it cannot confirm a restore. Failure to read the bar can require turning off macOS auto-hide temporarily. |
| Other apps to Rebrab | URL handling checks the route, caller and requested action. Settings changes require approval. Reading or pressing other apps’ items needs separate Menu Bar Access. See [URL schemes](URI_SCHEMES.md) for the few ungated actions and the exact rules. |
| Rebrab to bundled modules | Profile changes, Zen state and quit events use a local authenticated channel. A module receiving a profile change still needs approval to run a configured script. A file path in saved or imported settings is insufficient. |
| Rebrab to the network | The release reads bundled release notes. A widget can fetch an HTTPS page if you turn on web requests. Links open in other apps. Programs you run have their own access. |
| Rebrab to disk | Profiles, layout backups and recovery records live under your account. Optional file logs, item dumps and pictures can identify apps and reveal content. Exports stay local until you share them. |
| Project to installer | Check Developer ID, notarization and the disk image checksum. The release includes matching source and dependency pins. No update service installs code in the background. |

## Where trust ends

**Your login session.** A program running as you can change user defaults, profile files and
ordinary URL approvals. A saved approval is a convenience, not a defense against that program.
Menu Bar Access for item reads and presses is held in memory and scoped to the operation.
A program that already has access can relay actions. Shortcuts may be invoked by other software.
See the [approval design](adr/0017-accept-a-same-user-writable-approval-list-gate-the-menu-bar-deputy-in-memory.md).

**Programs you select.** Automatic script choices expire on module restart. The module checks
the selected regular file's identity and SHA-256 content before each use. Changes require a new
selection. This does not authenticate a program's dependencies, prevent concurrent replacement
between checking and launching, or restrict what the program can do. Treat it as code running
under your account with potentially sensitive permissions. A separate process does not guarantee
that macOS attributes its privacy permissions separately. A program run from a menu action is
also trusted code. See [Automatic scripts](PERMISSIONS.md#automatic-scripts).

**Screen visibility.** macOS can briefly show hidden items during system transitions. One app’s
items can reappear together. Quitting, restoring a backup or changing profiles can reveal items.
[Zen Mode pauses Triggers](URI_SCHEMES.md#how-zen-mode-pauses-triggers). A switch that has
already started can finish. Manual actions, Focus changes and approved external requests
can still switch profiles and run scripts. For confidential work, close sensitive apps or
share just the intended window. See [screen sharing limits](../FREQUENT_ISSUES.md#zen-mode-and-screen-sharing).

**Local diagnostics.** The logger marks message bodies private in the unified log. macOS logging
configuration can affect what is retained. Detailed file logging still includes message text,
and an exported archive can include pictures. Review copies before sharing. Avoid including raw
diagnostics in a public issue.

**OS compatibility.** The menu bar mechanism relies on private system behavior, which can change
between macOS updates. A successful signature check does not certify compatibility. Keep a layout
backup, keep the shared recovery journal, and follow [uninstall](RESET_AND_UNINSTALL.md#uninstall)
before removing the last copy of Rebrab.

## Verification for contributors

- The [menu bar boundary](MENUBAR_CONTROL_BOUNDARY.md) maps the control paths, the tests and
  the remaining live checks. Run hosted tests and the package suites as described in [Development](DEVELOPMENT.md).
- The network inventory and public log privacy tests check the source for changes in logging
  and network access. They are regression checks with explicit allowances, not a security audit.
- Script selection, caller identity, restore refusal and recovery tests use disposable state.
  Real permission attribution and visual behavior still need a controlled Mac session.
- Release builds use the [packaging checks](RELEASING.md) and the [user-facing verification steps](VERIFYING_RELEASES.md).
  Additional entitlements, runtime exceptions, network destinations and permission requests need
  review when a feature adds them.
