# Copy-on-write worktrees: practical options

Reviewed 2026-11-19; measured 2026-11-30. Keep Git's linked-worktree model and `usr`'s ownership/retirement boundary. The implemented allowlist seeds only explicit caches; it cannot establish that an old checkout or build has stopped.

## What is shared

[Git worktrees](https://git-scm.com/docs/git-worktree) already share repository history and objects. Each checkout still has its own working files, index and HEAD. Native `git worktree add` does not expose a general reflink checkout option in the current documented command. Large per-lane build directories and ignored dependencies are another source of duplication; measure their actual contribution before changing the checkout algorithm.

APFS supports independently writable clones sharing unchanged extents. [Apple's APFS guidance](https://developer.apple.com/documentation/foundation/about-apple-file-system) describes clone behavior; [Apple DTS](https://developer.apple.com/forums/thread/743665) confirms `cp -c`. Linux exposes [FICLONE](https://man7.org/linux/man-pages/man2/ioctl_ficlone.2.html) on supporting filesystems, with both files on the same filesystem and subsequent writes kept private. Filesystem support, not musl versus glibc, is the determining feature. Btrfs and reflink-enabled XFS are useful Linux targets. Do not assume ordinary ext4 offers reflinks.

## Current tools

| Tool | Actual approach | Assessment for usr |
| --- | --- | --- |
| [Worktrunk](https://worktrunk.dev/step/#wt-step-copy-ignored) | Ordinary Git checkout plus per-file CoW for ignored dependencies/caches where supported | Useful cache-seeding implementation. Use explicit allowlists; the default copies all ignored files, and unsupported filesystems fall back to full copies. Adopting the whole manager overlaps lifecycle ownership. |
| [josharian/git-cow-worktree](https://github.com/josharian/git-cow-worktree) | Narrow `git worktree add` replacement. Git creates metadata first; matching tracked files are cloned and hashed, index stat data is reconstructed, and ordinary checkout fills missing/stale paths | Best small add-only comparison candidate. Go; the maintainer warns that it is generated code and should be treated cautiously. Correctness and crash handling need qualification. |
| [gabrielkoerich/git-cow](https://github.com/gabrielkoerich/git-cow) | Rust CLI/library, maintained template checkout, selected ignored-directory seeding and ordinary Git fallback | Interesting Rust candidate. Linux invokes `cp --reflink=always`; verify the actual Alpine tool, not just Rust dependency count. Template warming and expiry add lifecycle obligations. |
| [simgit](https://github.com/abendrothj/simgit) | Cached baselines, reflinks or Linux FUSE overlays, managed ephemeral/persistent worktrees, GC and repair | Directly targets many agents, but adds another state/lock/mount lifecycle. Evaluate as an alternative manager, not another cleaner layered onto usr. |
| [git-worktree-apfs](https://github.com/dannolan/git-worktree-apfs) | Clone a clean source checkout at the requested source HEAD | Useful macOS reference. A Linux build is not Linux CoW support. |

No wrapper was installed or benchmarked on the user's machines for this review. README support claims are not proof of a musl release, source isolation or a production-ready lifecycle.

## CoW is not automatically a speed win

Worktrunk's [tracked-file CoW investigation](https://github.com/max-sixty/worktrunk/issues/3150) reports about 3.5 seconds for Git checkout on an APFS `rust-lang/rust` checkout with roughly 60,000 tracked files. Serial per-file clones took about 6.25 seconds; parallel clones plateaued around 3.2–3.7 seconds. These are upstream reported measurements, not usr measurements. Large tracked binaries benefited more; small source files were dominated by metadata work.

Worktrunk also [reverted atomic directory cloning](https://github.com/max-sixty/worktrunk/pull/640) because it made the interactive shell unresponsive. Whole-directory cloning may look excellent in a single elapsed-time number while hurting the host. The related tracked-CoW [issue #4238](https://github.com/max-sixty/worktrunk/issues/4238) is closed; it is not a shipped Worktrunk tracked-checkout feature.

The likely first target is explicitly allowed, quiescent build-cache seeding, provided those caches dominate measured duplicated storage. This is an engineering hypothesis. Source-only CoW can still be worthwhile for disk savings even when checkout latency is unchanged.

## Removal cost

Removing a worktree unlinks every file, and each unlink is a filesystem event that `fseventsd` and endpoint-security agents process. Several large checkouts removed in parallel can hold `fseventsd` near a full core until they finish (observed 2026-12-11: eight CPython-sized `git worktree remove` runs at once). macOS cannot exclude a directory from FSEvents. `.fseventsd/no_log` works only per volume and still delivers events to clients, so remove large worktrees one at a time instead. `host/macos/fsevents-diag` separates this burst from a stuck `fseventsd`.

## Required boundaries

- Keep one lifecycle owner. A new template is another retained checkout; record who owns it and when it is safe to reclaim. Do not enable a wrapper's independent GC alongside usr.
- Let Git allocate the new worktree's metadata. Copying a linked checkout's `.git` pointer can make two directories share one HEAD/index. A naive `--no-checkout` plus copied files plus `reset --hard` can rewrite the files and destroy sharing; index reconciliation matters.
- Never hardlink mutable worktree files or build outputs. Hardlinks share writes; reflinks isolate them.
- Seed only an explicit allowlist of relocatable caches. Exclude secrets, `.env`, agent/session state, sockets, locks and active scratch. A per-file clone is not a consistent snapshot of a concurrently changing build directory. Python virtualenvs and other build artifacts may embed absolute paths.
- Require CoW for large cache seeds. GNU [`cp --reflink=always`](https://www.gnu.org/software/coreutils/manual/html_node/cp-invocation.html) fails when sharing is unsupported; `auto` can allocate a full copy. Skip optional cache seeding when unavailable or under pressure, rather than unexpectedly filling disk. Plain Git checkout remains the portable source fallback.
- Measure controlled filesystem available-space deltas and exclusive/shared accounting where available. Summed directory `du` values can count shared extents more than once. Include edits and real builds after creation; initial savings can erode.
- Check requested HEAD, clean status, file contents/modes, source isolation, branch identity and supported fallback. Never infer these from a fast clone or an exit code alone.

## Implemented allowlist seeding

`worktree-create` now runs `worktree-prepare` after `git worktree add` (and
therefore after Git's `post-checkout`) when the source worktree has a
`.worktreeinclude`. The file is a gitignore-syntax allowlist; Git selects the
intersection of paths ignored by the repository and paths listed by the file,
so tracked files are never candidates. The helper takes its source from the
invoking worktree unless `--source` names another registered worktree of the
same repository, excludes every other registered worktree, and refuses to
replace an existing destination or write through a symlinked parent.

Each file is cloned with `clonefile` on APFS or `FICLONE` on Linux, published
under a deterministic temporary sibling with a no-replace rename, and checked
before and after the clone for an inode, size, mtime or ctime change. The
source worktree is authoritative: preparation does not invent a cache or judge
reuse from modification times. A skip is explicit when copy-on-write is
unavailable; a full byte copy happens only when `.worktreeinclude` contains
`# worktree-copy-fallback: always` or `--copy-fallback always` is passed. The
helper reports cloned, copied, skipped and failed paths on stderr and exits 1
only when an entry failed. A clean worktree left by an interrupted run is
resumed, and leftover temporary entries are removed on the next attempt.

This implements the allowlist boundary and interruption behavior. The
measurements below qualify it.

## Measured results

Qualified 2026-11-30. `defuddle-rs` at `c5ab6736` built an 816-file,
238 MB `target/`; `bctl` at `b118527b` supplied a 5,895-file, 289 MB tracked
checkout. APFS ran three interleaved rounds on the Mac. Linux ran in an
Ubuntu 24.04, kernel 6.8 VM over loop-mounted 8 GiB Btrfs and XFS images, with
the ext4 root as the fallback lane. Physical deltas are `df` changes after
`sync`; summed `du` would count shared extents more than once.

| Cache seeding lane | Create | Seed | Physical delta |
| --- | --- | --- | --- |
| APFS native Git | 0.13–0.18 s | — | 4.3 MB |
| APFS `worktree-prepare` | 0.13–0.18 s | 0.69–0.83 s | 4.3 + 0.3–0.5 MB |
| APFS full copy | 0.14–0.16 s | 0.42–0.44 s | 4.3 + 229.9–230.2 MB |
| Btrfs, 285 MB/4,160-file cache | 3 ms | 388 ms | 4 MB |
| XFS, same cache | 2 ms | 389 ms | 2 MB |
| ext4, same cache, default | 3 ms | 304 ms | 0 MB, 4,160 skipped |
| ext4, same cache, `--copy-fallback always` | 3 ms | 539 ms | 272 MB |

A first build without a compiler cache took 7.76 s cold and 3.47 s in an
APFS worktree seeded from a built `target/`; touching a crate then rebuilding
took 1.19 s in both. On Btrfs the same comparison was 4.31 s cold and 2.13 s
seeded, with 0.71 s and 0.76 s incremental rebuilds. Cargo fingerprints embed
the workspace path, so some crates rebuild after seeding; the gain is
partial, not a guaranteed checkout-speed improvement. A warm compiler cache
such as `kache` makes the cold build faster and narrows the margin further.

Eight concurrent seeds on APFS completed in 4.59 s while a `git status` probe
stayed at p95 32.4 ms against 24.7 ms idle (max 37.7 ms). On Btrfs eight seeds
completed in 2.87 s at p95 2.2 ms against 1.2 ms idle (max 3.3 ms). Per-file
cloning did not freeze interactive work.

The add-only adapter (`josharian/git-cow-worktree` at `0f6852c`) cloned the
tracked tree correctly but did not create the checkout faster:

| Tracked checkout lane | Native Git | Adapter |
| --- | --- | --- |
| APFS, 5,895 files / 289 MB | 0.92–1.28 s, 295 MB | 0.95–0.98 s, 7.4 MB |
| Btrfs | 934 ms, 273 MB | 1,064 ms, 10 MB |
| XFS | 843 ms, 274 MB | 1,046 ms, 4 MB |
| ext4 | 874 ms, 275 MB | 279 ms, 275 MB (normal checkout) |

Its index and HEAD were correct for the same and a different requested HEAD,
a dirty source did not leak, and a killed creation was recoverable with
`git worktree remove --force`. Eight concurrent APFS adds took 1.82 s with a
p95 probe of 54.8 ms against 29.0 ms idle (max 100.6 ms). It still handles only
tracked files, so it does not address the ignored build caches that dominate
duplication, and it adds a second checkout/index implementation.

The earlier Python implementation's 23-case `worktree-prepare-test.xsh` passed on
APFS, Btrfs, XFS, ext4 and Alpine musl on overlayfs. The XSH port (tools/worktree-prepare)
runs 26 cases and has passed on Linux ext4 and tmpfs; the APFS, Btrfs and XFS runs
of the port are pending, since this host cannot clone. On ext4 the default run exits 0 after skipping every
cache path without writing bytes; only the explicit fallback copied 272 MB.

**Decision:** keep the implemented allowlist seeding as the CoW backend. It is
a disk optimization with a positive but path-dependent first-build effect, and
it stays opt-in per repository. Do not adopt `git-cow-worktree`, a retained
template, a daemon, a mount, or a host filesystem migration. Ext4 hosts skip
seeding unless the policy or caller explicitly accepts a full copy.

For a dedicated Linux workspace pool, [Btrfs subvolume snapshots](https://btrfs.readthedocs.io/en/latest/btrfs-subvolume.html) offer tree-level snapshots, but require an intentional subvolume layout and separate Git metadata setup. Nested subvolumes are not recursively snapshotted. [OverlayFS](https://docs.kernel.org/filesystems/overlayfs.html) adds mount/upper/lower/work lifetime and filesystem identity considerations. Do not make that the default ext4 workaround while lifecycle reliability is being repaired. Switching to Jujutsu is unnecessary solely for CoW; [jjCoW](https://github.com/Cyberistic/jjCoW) labels itself experimental.

## Adoption rules

A backend must preserve source isolation and Git metadata, recover from
interruption, and show a measured disk or build-time benefit. Never assume a
checkout-speed improvement. `worktree-retire` and explicit campaign ownership
remain the only lifecycle owners, so do not add a daemon, a retained template,
a mount, or a host-filesystem migration. A future backend repeats the
comparison above, including the unsupported-filesystem and dirty-seed cases,
rather than relying on a README support claim.
