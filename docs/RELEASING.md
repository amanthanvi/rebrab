# Releasing Rebrab

The release process runs locally on a trusted Apple silicon Mac. Public CI uses the isolated
unsigned test identity. It cannot sign or publish. The distribution scripts never push a
commit, create a release or launch Rebrab.

## Prepare one revision

1. Update the app and helper version, build number, minimum system, bundled [changelog](../CHANGELOG.md),
   scripts under [release](../scripts/release), website, README, download names and verification guide
   together. CI and the release scripts check the supported SDK, package pins, notices, identifiers,
   entitlements, executable inventory, signing team and revision. Review inventory changes by hand.
2. Use a fresh, clean checkout of the reviewed public commit. Avoid ignored or generated files inside
   the Xcode synchronized folders. Preserve the workspace lockfile. Use Xcode 27.2, the pinned
   SwiftLint and a Developer ID Application certificate for the release team. Store notarization
   credentials in Keychain using `xcrun notarytool store-credentials`. Only pass the profile name.
   Forks should use their own identities, groups and download addresses.
3. Follow [Development](DEVELOPMENT.md). Run all CI jobs, the isolated Debug hosted tests, package
   tests with the adapter framework, the unsigned Release build, catalog extraction and site checks.
   Read the known issues and skips. Repeat affected checks for changes to the candidate.
4. Keep a record of manual checks and omissions. On a dedicated test Mac, follow the
   [live session rules](../AGENTS.md#the-live-menu-bar) for launch and quit. Check first-run grants
   and denial, Standard and Per-app visibility, a two-item layout move, Search, the Bar, profile
   switch, module restart, and **Restore Original Layout and Quit…**. Verify the saved layout and
   visibility after quit. Do not run a live test beside a different menu bar manager.

## Archive and package

From the clean checkout root, use one build at a time. On a shared machine use the existing
derived-data path and build lock. Choose fresh destinations. The second command submits the
app and disk to Apple and writes exactly three assets in a new directory.

```sh
mkdir -p dist
sh scripts/release/archive.sh .build/xcode-derived dist/Rebrab-1.2.0.xcarchive
python3 -B scripts/release/distribute.py \
  --archive dist/Rebrab-1.2.0.xcarchive --output dist/1.2.0 \
  --notary-profile "YOUR_KEYCHAIN_PROFILE"
```

The archive uses arm64, hardened runtime and secure timestamps. The script checks every nested
Mach-O and the standalone helpers, including code outside standard locations. It verifies all
licenses and notes against the checkout, rejects unexpected build paths and metadata, and
compares the app and XPC service's Git stamps with HEAD. The original archive stays intact.

The packaging command [bundles source](SOURCE_DISTRIBUTION.md), verifies a copy of the app,
and checks the exact compiler file inventory and symlink layout of ThawAXCore and
AgentHookProtocol. It removes their Swift modules from the copy, then re-signs both
frameworks before signing the app. The signed MediaRemote adapter and standalone helpers
stay intact. Both the archive and staged app must let each helper load its own framework
when launched directly. The distribution audit rejects leftover compiler metadata.
The script submits a zipped copy, staples the accepted ticket to the app and runs Gatekeeper and
`syspolicy_check distribution`. It creates a compressed read-only disk with an Applications link,
signs and notarizes that disk separately, validates its ticket and checksum, and mounts it
read-only to verify the installed payload. Only complete results are moved into the output folder.

Failure leaves no uploadable output folder. Use the private notary history to diagnose a rejected
or timed-out submission. A timeout can leave Apple processing an earlier upload. Check its status
before retrying. Correct the cause and use a new archive and revision for any source change.
Keep the archive, debug symbols and logs private.

## Publish and check

1. From the same clean checkout, run the independent disk audit and [user verification](VERIFYING_RELEASES.md).

   ```sh
   python3 -B scripts/release/audit.py dist/1.2.0/Rebrab-1.2.0.dmg
   (cd dist/1.2.0 && shasum -a 256 -c SHA256SUMS)
   ```

2. Tag the verified commit `v1.2.0`. Check that the tag and source manifest agree. Attach
   **Rebrab-1.2.0.dmg**, **Rebrab-1.2.0-source.tar.gz** and **SHA256SUMS** to the release.
   Include setup, recovery, supported macOS and known limitations in the notes. Keep the source
   available wherever the binary is distributed. Do not replace an existing release with new bytes.
3. Download every asset without authentication, compare bytes and recheck the signatures. Enable
   GitHub Pages with Actions as its source. Start the [Pages workflow](../.github/workflows/pages.yml)
   on main, verify the live download and documentation links and check the demo on a narrow screen.
   Check that the GitHub release API supplies a SHA-256 digest for the uploaded disk.
   The in-app verifier requires this digest and a matching notarized Developer ID signature.
