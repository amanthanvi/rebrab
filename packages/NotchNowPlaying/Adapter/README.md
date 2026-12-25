# MediaRemote adapter

Now Playing reads and controls media through
[ungive/mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) v0.8.0 (commit
`65714990277cb4d0415ebaf7fff6be3229362b28`, BSD-3-Clause), run in `/usr/bin/perl`, because
macOS 15.4 and later give MediaRemote only to entitled clients
([ADR 0016 §4](../../../docs/adr/0016-build-the-notch-suite-in-process-on-a-new-island-shell.md)).

- `mediaremote-adapter/` holds the upstream files at their upstream paths, unchanged except
  `src/adapter/stream.m`. Its stream loop now exits when stdin reaches EOF, so the adapter
  can't outlive Rebrab; the file's header says so. The license is
  `mediaremote-adapter/LICENSE`.
- Only what the framework needs is vendored: the framework sources, its header, the Perl
  script, the license, and `src/test/NowPlayingTest.h` (it defines the test client's bundle
  ID). The test client and the CMake build are not.
- `UPSTREAM` pins the repository, tag and commit, lists each file's blob ID at that commit,
  and for a modified file also the blob ID of Rebrab's version.
  `sh scripts/check-mediaremote-adapter.sh` fails on any file in this folder other than
  `README.md`, `UPSTREAM` and the listed files, on a symlink, and on any change from the pin;
  `--upstream` also fetches the commit and checks the pin itself. CI runs it with
  `--upstream`.
- The `MediaRemoteAdapter` framework target in `Thaw.xcodeproj` builds this folder, with
  `mediaremote-adapter.pl` and `LICENSE` as resources. The app embeds it in
  `Contents/Frameworks` and signs it with the app's identity. The app never loads it. The
  Now Playing module runs, with only `PATH`, `HOME`, `TMPDIR`, `NO_PERL_PREPENDTOPATH=1` and
  `NO_PERL_APPENDTOPATH=1` in the environment:

  ```sh
  /usr/bin/perl -f -e 'BEGIN { @INC = grep { !ref && m{\A/System/Library/Perl/(?:Extras/)?\d+\.\d+(?:/darwin-thread-multi-2level)?\z} } @INC } my $s = shift; -f $s && -r _ or die "cannot read $s\n"; do $s; die $@ if $@' \
    -- <framework>/Resources/mediaremote-adapter.pl <framework> stream
  ```

  [AdapterProcess.swift](../Sources/NotchNowPlaying/Adapter/AdapterProcess.swift) says why each
  part is there. [AdapterCodeCheck.swift](../Sources/NotchNowPlaying/Adapter/AdapterCodeCheck.swift)
  checks the command and both signatures before each launch (ADR 0016 §4).

To update: fetch the new tag, copy the same files over, reapply the stdin change, rewrite
`UPSTREAM` from `git ls-tree` at the new commit and `git hash-object` of each modified file,
and update ADR 0016 §4 and §6 and `NOTICE`.
