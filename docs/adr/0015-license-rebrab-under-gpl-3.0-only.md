---
status: accepted
date: 2026-11-23
revised: 2026-12-15
---

# License Rebrab under GPL-3.0-only

Rebrab derives from Thaw and Ice. Its settings library ThawUI is also free software
under version 3 of the GNU General Public License. The modified work uses **GPL-3.0-only**.
The owner relicensed the earlier Rebrab code carried into this version from Apache-2.0.
Contributors’ changes use the same GPL-3.0-only terms as the project.

- [LICENSE](../../LICENSE) contains the GPL text. Preserve copyright notices in inherited
  files. [NOTICE](../../NOTICE) gives the upstream authors, modifications, dates and
  additional third-party license terms. Keep the About credits and acknowledgements.
- Preserve original licenses and required notices for compatible dependencies.
  Do not copy proprietary code, assets or UI strings. Rebrab excludes Thaw’s closed
  runtime and its exception as explained in [ADR 0014](0014-fork-thaw-3-with-our-own-macos-27-mechanism.md).
  [The license check](../../scripts/check-license.sh) enforces this exclusion in tracked code.
- Make [complete corresponding source](../SOURCE_DISTRIBUTION.md) available with every
  binary distribution. Keep the build and packaging scripts with it. Developer ID signing
  does not restrict the right to modify or rebuild Rebrab.
