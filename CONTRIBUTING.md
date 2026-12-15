# Contributing to Rebrab

Rebrab is a menu bar manager for Apple silicon Macs on macOS 27.2 or later. You can help by
documenting a workaround, reproducing a bug on a different display setup, improving the
English text or submitting code.

## Report a problem or suggest a change

- For security or privacy vulnerabilities, follow [SECURITY.md](SECURITY.md) and keep the
  details private.
- For a bug, check [Frequent issues](FREQUENT_ISSUES.md) and search
  [existing reports](https://github.com/amanthanvi/rebrab-macos/issues?q=is%3Aissue).
  [File a report](https://github.com/amanthanvi/rebrab-macos/issues/new/choose) with steps, the
  expected result, Rebrab and macOS versions, and relevant display or hiding settings.
  Logs, item lists and screenshots can contain private text. Share only redacted excerpts.
- For a feature, describe the task you want to do and where you get stuck. For a large change
  or a new dependency, an issue is a good place to discuss the approach before writing code.

## Make a change

1. Fork the [repository](https://github.com/amanthanvi/rebrab-macos) and create a branch from
   `main`. Keep the change focused on one problem.
2. Read [Development](docs/DEVELOPMENT.md) for setup, an unsigned build that doesn’t launch
   the app, and tests. You’ll need Xcode 27.2 or later for app code. The project and scheme
   are still named `Thaw` to ease upstream merges.
3. Follow the [coding standards](docs/CODING_STANDARDS.md) and
   [package boundaries](docs/ARCHITECTURE.md). Add a regression test for a fix where practical.
   If you change a menu bar control interface, update the
   [menu bar boundary](docs/MENUBAR_CONTROL_BOUNDARY.md). For changes to user-facing text,
   follow the [string catalog instructions](docs/DEVELOPMENT.md#strings).
4. Use a [Conventional Commit](https://www.conventionalcommits.org/) title such as
   `fix(layout): preserve item order after wake`. Open a pull request against `main` and
   explain what changed, how you checked it and any limits.

## Check your work

For documentation, check relative links, commands and UI labels. For code, run the relevant
[app and package tests](docs/DEVELOPMENT.md#tests). These checks run from the repository root.

```sh
sh scripts/lint.sh --strict
sh scripts/check-string-catalog.sh
./scripts/check-license.sh
python3 scripts/check-bundled-notices.py
```

The app tests run inside a host. Use the documented Debug test command to skip onboarding and
menu bar setup. For a live check, [prepare the menu bar first](docs/DEVELOPMENT.md#run-on-your-mac).
Rebrab can change system-wide settings. A development build shares the recovery journal and
profiles with the release build.

## Licensing and provenance

Contributions are licensed under [GPL-3.0-only](LICENSE). Preserve existing copyright headers
and [attributions](NOTICE). Identify the source and license of any code or assets you add.

For menu bar control, use Rebrab’s
[research](docs/adr/0014-fork-thaw-3-with-our-own-macos-27-mechanism.md)
and the `MenuBarModel` protocols. Keep Thaw’s closed runtime out of the project.
Never inspect it, search for it in build caches, run or trace Thaw, or use findings from that
runtime. Bartender’s behavior may
be observed, but its code, icons, assets and strings may not be copied. See the
[license decision](docs/adr/0015-license-rebrab-under-gpl-3.0-only.md).
