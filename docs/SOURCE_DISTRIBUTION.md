# Release source archives

Every binary release includes a `Rebrab-<version>-source.tar.gz` GitHub release asset.
It carries Rebrab's source and the source of the eight Swift packages resolved by its Xcode
workspace. The release tag identifies the same Rebrab commit.

## Contents

| Archive path | Contents |
| --- | --- |
| `Rebrab-<version>/Rebrab/` | The tracked files of the release commit, with their executable bits, relative symbolic links, build scripts and notices. The vendored MediaRemote adapter source and license are in `packages/NotchNowPlaying/Adapter/`. |
| `Rebrab-<version>/Dependencies/<identity>/` | Each package's tracked files at its exact SwiftPM revision, including upstream license and notice files. |
| `Rebrab-<version>/SOURCE-MANIFEST.json` | Rebrab's commit, each dependency's URL, version and commit, the Git tree IDs, SHA-256 checksums and paths to the main license files. |

Rebrab is licensed GPL-3.0-only. See the included `Rebrab/LICENSE`, `Rebrab/NOTICE`
and the dependencies' own license files for their terms and attribution.

## Build from source

Download the archive and `SHA256SUMS` from the [same release](https://github.com/amanthanvi/rebrab-macos/releases).
For v1.0.0, compute the archive's checksum on macOS.

```sh
shasum -a 256 Rebrab-1.0.0-source.tar.gz
```

Compare the hex digest with the entry for the archive in `SHA256SUMS`. Unpack only if they match.

```sh
tar -xzf Rebrab-1.0.0-source.tar.gz
cd Rebrab-1.0.0/Rebrab
```

The [developer build guide](DEVELOPMENT.md#build) gives the Xcode build command and
prerequisites for the extracted Rebrab tree. An ordinary SwiftPM build uses the
workspace's package URLs and resolved versions. It requires access to those upstream repositories
on the first build. The adjacent dependency trees preserve the source for inspection and reuse.
The archive carries no Git metadata, so a build directly from it may display an unknown commit
in About. Build a checkout of the release tag if you need the build to report that commit.

Some upstream source trees include binary test fixtures.
The separate SwiftPM lockfiles used by package-level development tests may select different
versions. The source archive pins follow the application workspace.

## Generate the archive

Run this from a clean checkout of the release commit, with Git, Python 3 and network access
to the reviewed public SwiftPM repositories. Place the output outside the checkout or in
an ignored build directory. Use an existing output directory.

```sh
python3 scripts/release/bundle-source.py \
  --version 1.0.0 \
  --output /path/to/output/Rebrab-1.0.0-source.tar.gz
```

The script reads tracked bytes directly from Git, verifies the upstream commits against the
workspace lockfile and preserves both main and upstream tree contents. It uses temporary
public dependency repositories and writes the new output only when the archive is complete.
The archive has a stable member order, timestamps from the Rebrab commit and a gzip header
with no timestamp or output filename. With the same input trees, release version and
Python/zlib implementation, two runs produce identical archives.

The manifest's `treeSHA256` hashes the UTF-8 byte sequence below for each tracked file or
symbolic link, concatenated in ascending order of the relative path's UTF-8 bytes.
Use Git's six-digit file mode and the lowercase hex SHA-256 of the file's bytes. For a
symbolic link, hash its stored target text with no trailing newline.

```text
mode <NUL> relative-path <NUL> content-sha256 <LF>
```

The manifest also records the SHA-256 of the application workspace lockfile. The release
`SHA256SUMS` file covers the compressed artifact as a whole.
