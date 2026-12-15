## What changes

<!-- Describe the problem and what changes for users. Link a related issue if there is one.
For a vulnerability, follow SECURITY.md privately before opening a public pull request. -->

## How it was checked

<!-- List the commands and results, any manual checks and what remains untested.
See CONTRIBUTING.md and docs/DEVELOPMENT.md for the safe Debug test command.
Remove checks that don't apply. Review screenshots and logs for personal information. -->

- [ ] App tests with the Debug preview flag and signing disabled
- [ ] Package tests for changed packages (`sh scripts/test-packages.sh <Package>`)
- [ ] `sh scripts/lint.sh --strict`
- [ ] String catalog checks for UI changes
- [ ] `./scripts/check-license.sh` and `python3 scripts/check-bundled-notices.py`

## Notes for reviewers

<!-- Include known limits, permission or migration changes, and sources and licenses for new dependencies or assets. -->
