Prefix: STUF
Next: 160

New tickets use STUF. RPMD tickets were filed in repomod before it moved into stuff; they keep their IDs.

Review priorities are reviewer-assigned; existing owner-assigned priorities are retained.

## On hold

- **Shadowdriver**: `joshuarli/shadowdriver` went public on 2026-11-30, lifting the private-git-dependency hold. bctl's pinned git revs fetch anonymously (`cargo fetch` exit 0), so CI no longer needs a read secret. Remaining: publish the shadowdriver Python package to the mirror, then move toolbox off its sibling-path editable install (override reason updated); the `h12tiny-client-sync` 0.9.0 publish and the laputa-rustix migration on top stay blocked on the Cargo 403 hold below. Shadowdriver itself is now subject to fleet policy and carries a fresh finding backlog (python-standard pins, typescript-stack, platform-support); its `grab` help landed (joshuarli/shadowdriver#13), but `ig` still has no help contract and stays the STUF-89 gap.
- **Cargo publish 403** (`PUT .../crates-io/gi/ml/gimli: HTTP 403: forbidden`): the owner authorized the write path on 2026-12-03. A retry no longer hit the 403. It conflicted on a stale local promoted-generation pointer instead, fixed in 175586bed1b. The mirror backlog (435 crates, 87 npm, 4 pypi as of 2026-11-14) is being published.
- **Mirror pollution**: 2006-era packages remain on the mirror, unactioned.
## Tickets

### STUF-75 · P1 · Add integrity-verified S3 backup copies and isolated restore proof

- **Area:** Native host durability
- **Where:** deploy/native/store.openrc, deploy/replica-sync.sh, docs/native-host.md; the store's data and version directories are one recovery unit
- **Problem:** Fenced backups and known off-host Mac copies are manually made. The native store unit installs log rotation but no recurring backup scheduler. There is no recurring independently verified S3 copy or restore freshness guarantee. Host or disk loss can lose writes after the latest independently verified off-host fence. The owner explicitly defers S3 backup implementation as P1.
- **Recommendation:** Use existing fenced artifacts for protected recurring S3 copies, complete manifests, integrity checks, retention and freshness monitoring. Add a non-production full restore rehearsal measuring RPO/RTO. Keep store data and versions together, distinguish backup storage from the store backend, and resume scheduling and credential work when the owner resumes this P1.
- **Fix with:** durable-state
- **Effort:** M

### STUF-135 · P1 · Qualify the macOS package for the Xsh fleet release

- **Area:** Fleet release
- **Where:** https://github.com/laputa-systems/xsh/actions/runs/46276492878, https://github.com/laputa-systems/xsh/commit/9fbe430f9b4a85b7ebb23575e1597fb253ca48a4, docs/roadmap.md
- **Problem:** Release 804bd06c969b passed both Linux musl targets by attempt 2. The macOS packaging job still failed, so GitHub skipped prerelease creation. The August release predates this attempt and supplies no evidence for the current revision.
- **Recommendation:** Inspect the remaining macOS packaging failure. When the default-branch tip passes CI with the private device fixture, dispatch uv run repomod release --repo laputa-systems/xsh and verify the published tag, checksums, and macOS products.
- **Fix with:** fleet-release
- **Effort:** M

### STUF-136 · P1 · Give Chromium an eligible macOS release runner with enough disk

- **Area:** Fleet release
- **Where:** https://github.com/laputa-systems/chromium-build/actions/runs/46216129122, https://github.com/laputa-systems/chromium-build/blob/master/TODO.md (CHB-38)
- **Problem:** The Apple Silicon runner had 5.4 GiB free on the work volume after fetching locked inputs. The native macOS release needs at least 80 GiB there and stopped before building or publishing.
- **Recommendation:** Resolve CHB-38 by providing an eligible runner with at least 80 GiB free after input fetch. Once default-branch CI is green, dispatch with uv run repomod release --repo laputa-systems/chromium-build and verify the resulting archive and SHA256SUMS.
- **Fix with:** fleet-release
- **Effort:** M

### STUF-148 · P1 · Remove OpenSSL from fleet products, images, and ordinary CI

- **Area:** Fleet dependencies / TLS
- **Where:** docker/musl/Dockerfile; fleet/dependency-roles.toml; fleet/dependencies/; big-pile-of-zig .github/workflows/scripts/select-openssl.sh and tests/gates/linux/container-inner.sh; python-build product targets; cmake-build qualification
- **Problem:** The fleet's products, owned images and ordinary CI must use the owner's `laputa-systems/graviola` fork rather than OpenSSL. As of 2026-12-05, the graviola musl toolchain image is merged (Stuff #235) and qualified on both architectures, and the ordinary-CI migrations listed in [the ledger](docs/evidence/stuf148-openssl-ledger.md#progress-after-the-audit) are merged. Stuff #236 published that image (`sha256:5f6f992e…`); its srv and tm canaries passed on both architectures, and all twelve consumer digest PRs are merged. Stuff #237 republished the fleet Alpine root (`[alpine_image]` `sha256:2d75a801…`) with Rustls/Graviola libcurl and wget and without mbedTLS or GnuTLS, and its ten consumers are repinned.
- **Recommendation:** Remaining, in order:
  1. Substitute the remaining non-OpenSSL providers. AWS-LC's `aws-lc` runtime package was Cargo's libcrypto in the previous toolchain image, and the Graviola Cargo links none. xsh #66, ish #70, tansu #62 and kache #218 dropped it. It remains in crabc's two Dockerfiles, which still copy Cargo from the older toolchain image `sha256:f088acc1…`, so repin them to `[image]` first, and in cmake-build's `bootstrap.lock.json` ("Cargo Git and SSH runtime"). Then drop the `aws-lc` approval from `fleet/policy/musl-toolchain.toml`. LibreSSL remains in the Asterinas tooling.

  Third-party interop peers are exempt (owner decision, 2026-12-05): a reference server the code under test talks to may keep the crypto library its own build needs, when the code under test links none and substituting it would lose interop coverage. This covers hickory-dns's BIND (`ede-dot-com`) and unbound conformance peers, which keep `libssl-dev` in ordinary PR CI, and big-pile-of-zig's OpenSSH 10.2p1 peer, which keeps LibreSSL because it is the only independent peer that negotiates AES-GCM; an OpenSSH built `--without-openssl` offers only chacha20-poly1305 and AES-CTR.

  Keep OpenSSL comparisons in explicit reference workflows. node-build, with the OpenSSL bundled in its Node artifact, and Tansu's pinned WebKit r2388 stay exempt. Finish when in-scope releases, owned images and ordinary CI use the graviola fork and keep their interoperability coverage.
- **Fix with:** upgrade-the-world
- **Effort:** L

### STUF-91 · P2 · Upgrade all Solid consumers to stable 2.0 using the changelog

- **Area:** Fleet · frontend dependencies
- **Where:** fleet/catalog.toml; affected Solid consumer manifests and lockfiles
- **Problem:** The owner reports Solid 2.0 left RC on 2026-11-17 and explicitly requests upgrading every consumer on campaign resumption. Existing consumers and migration requirements have not yet been inventoried. P2 assumed for the requested fleet upgrade; no production defect is claimed.
- **Recommendation:** Remaining: bctl's VM acceptance, which needs a smolvm runtime and a Hydrogen image built with a Chromium archive (bctl#10 moved its web UI to Solid 2.0.4 with typecheck, build and browser specs passing). Done on 2026-12-04: laputa-ui-dashboard 0.12.0 (#22), smolrunners (#2), stats (#55) and bctl (#10) are on solid-js 2.0.4. discover stays on 2.0.0-rc.20 during the owner's rearchitecture; stonks, niceforge and agentctl are IGNORE in the catalog. Stable dev builds throw PRIMITIVE_IN_EFFECT_CALLBACK when an effect is created in a ref callback.
- **Fix with:** upgrade-the-world
- **Effort:** L

### STUF-128 · P2 · The owned-tools image lacks a pip/venv cpython, other Python minors and an sshd

- **Area:** producers · owned-tools image
- **Where:** stuff `docker/owned-tools/Dockerfile`, `fleet/policy/owned-tools-image.toml`, the python-build and ssh-build exemptions in `fleet/policy/owned-substitutes.toml`
- **Problem:** The published image (v8) ships cmake, cpython, fd, ffmpeg-runtime, git with HTTPS, gluon, jaq, kache and kache-engine, llvm, mold, oxish, rg and ssh on linux/amd64 and linux/arm64, and apk git, ccache and sccache now map to it. Still missing: (1) a pip/venv-capable cpython, which python-build excludes by product decision (its docs/product-targets.md); (2) any Python minor besides 3.15.1, which python-build does not release; (3) sshd: oxish-server is a pre-production server, not an OpenSSH sshd replacement, so xsh's interop fixture and asterinas's kernel-dev image keep openssh-server.
- **Recommendation:** Track pip/venv cpython and other Python minors in python-build and drop the python-build exemptions only when it releases them. Drop the ssh-build exemptions (xsh, asterinas) only when an owned OpenSSH sshd exists.
- **Fix with:** none
- **Effort:** M

### STUF-134 · P2 · Give each native reader its own Lisa tunnel

- **Area:** Operations · Ingress
- **Where:** deploy/native/oo-stuff-native-tunnel.openrc; Lisa's `recovery-routes.json` (`stuff` upstream 18493, standby 18494)
- **Problem:** One SSH process carries both reader forwards, so if it dies both upstreams fail together and the health-checked standby cannot help: detection takes up to 45 s (ServerAlive 15 s x 3) plus the 3 s respawn, and public requests get 502s.
- **Recommendation:** Run one tunnel instance per reader. Moving a forward means restarting the current tunnel or reloading Caddy onto new ports, and either closes live connections, so stage it: start a second tunnel on new local ports, add them as further standby upstreams in one planned reload window, then drop the shared tunnel.
- **Fix with:** none
- **Effort:** S

### STUF-147 · P2 · Finish the live native host naming cutover

- **Area:** Native host · naming
- **Where:** Threadripper guest stuff-primary and Lisa; deploy/native/, deploy/test-native-units.sh, docs/native-host.md
- **Problem:** The guest rename landed in d1dadbccf53. The cutover record 5edb1a088ab verifies the renamed store, data, IAM, and native services. The canary publication and R2 replica copy passed in ed3d84ea3c1. The Lisa unit and header rollout, guest reboot, observation window, and cleanup still need live confirmation.
- **Recommendation:** Inventory active units, old paths, containers and listeners on both hosts. Verify Lisa uses the checked-in edge units and ingress header with the deployed native artifact before disabling old units. After a clean 24-hour window and an authorized reboot, confirm stuff-store starts ahead of both readers and the publisher. Check public reads, tailnet publishing and R2 replica sync. Keep rollback units, old data paths and the Engine depot archive until acceptance. Retire only confirmed obsolete paths and units, and get an explicit decision on the archive. The original cutover and rollback plan is in TODO.md at 92d7845b240.
- **Fix with:** none
- **Effort:** L

### STUF-150 · P2 · Decide catalog policy for remaining fork workflow actions

- **Area:** Fleet policy / GitHub Actions
- **Where:** fleet/policy/actions.toml; laputa-systems/hickory-dns, leveldb-rs, rg, buildlib
- **Problem:** The deterministic workflow-pin sweep cannot finish several fork repositories because their workflows use actions with no approved catalog entry or require cross-major replacements: hickory-dns uses baptiste0928/cargo-install and codecov/codecov-action; leveldb-rs uses deprecated actions-rs/toolchain and actions-rs/cargo with actions/checkout v2; rg uses azure/login, azure/trusted-signing-action, actions/attest-build-provenance, and older artifact action majors; buildlib uses cachix, nix, and Slack actions. Repomod correctly refuses to invent pins or perform unapproved major migrations, and coexistence of those manual findings currently prevents a partial pin PR.
- **Recommendation:** Decide each action's owner-approved disposition: approve exact pins, replace the action with an already approved owned/approved alternative, or record an exemption. After the policy exists, rerun the deterministic fixer; consider separately whether repomod should publish partial pin fixes when only manual unpinned actions remain.
- **Fix with:** gardening
- **Effort:** M

### STUF-154 · P2 · Native Cargo publishes leak the loopback index through registry dependencies

- **Area:** registries · cargo
- **Where:** crates/stuff/src/publish/cargo/run.rs, server.rs, lock.rs
- **Problem:** A dependency declared with `registry = "<the registry being published to>"` packs `registry-index = "sparse+http://127.0.0.1:<port>/index/"` into the packaged Cargo.toml and the same URL into Cargo.lock, so the archive checksum varies per run and the crate names a server that no longer exists. Reproduced with the `a_native_crate_depending_on_a_published_native_crate` setup after STUF-152 fixed the crates.io patch case.
- **Recommendation:** Serve the registry being published to under its own distinguishable index path, rewrite that source in the packaged Cargo.toml and Cargo.lock to the public registry URL (as STUF-152 did for crates.io patches in lock.rs), and extend the two-server byte-identity regression to a registry dependency.
- **Fix with:** none
- **Effort:** M

### STUF-89 · P3 · shadowdriver's ig lacks the design-cli help reference, examples, and footer

- **Area:** Owned-tool help
- **Where:** `fleet/policy/owned-tools.toml` (`joshuarli/shadowdriver` declares only `grab`), shadowdriver's `ig/` project (the `ig` command, `~/.local/bin/ig`), usr `dotfiles/base/.agents/skills/design-cli/SKILL.md`
- **Problem:** Every other owned command now has the contract: `uv run repomod tools coverage` reports no gap, tm (laputa-systems/tm#62) and shck (joshuarli/shck#49) landed theirs, and shadowdriver's `grab` has it. `ig` is not declared in the policy, so coverage cannot flag it; it prints no reference, examples or footer, and from a shell `ig --help` currently fails with uv's "recursively invoked 101 times" error (likely because the wrapper's `uv run --project .../ig ig` resolves `ig` back to the wrapper on PATH).
- **Recommendation:** Repair the wrapper recursion, give `ig` the design-cli contract the way `grab` has it (`grab/src/grab/help.py`, `grab/tests/test_help.py`), declare it under `joshuarli/shadowdriver` in `fleet/policy/owned-tools.toml`, and close this ticket. Shadowdriver is on hold (see On hold), so take it with that work.
- **Fix with:** design-cli
- **Effort:** S

### STUF-95 · P3 · Qualify repomod performance comparisons and attribution

- **Area:** repomod · benchmarks
- **Where:** bench/deps_perf.py, bench/suite.py
- **Problem:** The isolated preview workload verifies content and reports single-process resources, but has no reference comparison, regression gate, process-tree attribution, or isolated coverage of sync, snapshot and live status. Existing live workloads can access canonical checkouts and external services.
- **Recommendation:** Add isolated representative workloads and process-tree attribution, then qualify interleaved comparisons and a regression gate on an appropriate host. Keep Full manual-only.
- **Fix with:** bench-pyramid
- **Effort:** M

### STUF-96 · P3 · Qualify and retain a small hosted publication mutation check

- **Area:** repomod · publication
- **Where:** repomod/fix.py (push_fix_branch); tests/repomod/test_fix_push.py; tests/repomod/test_fix_safety.py
- **Problem:** The hosted publication mutation check was once called required but no job, selection or retention was ever qualified, so it is advisory. Publication is protected only by the ordinary suite; six of 127 push_fix_branch mutants survive as recorded equivalence dispositions.
- **Recommendation:** Only if wanted: choose an explicit list of publication functions and a critical regex naming them (push_fix_branch and its refusal checks), never a whole file or the whole inventory. Accept when (1) a hosted job runs the shared gate with that declared scope and fails on a missed mutant, (2) negative controls fail it: delete a refusal test and weaken one refusal branch, (3) the 3x timeout replay selects exactly one mutant, (4) runner cost and wall time are recorded and within a stated budget, and (5) the job is retained by registering the repository in fleet/policy/retention.toml [mutation-lane]. Run it first as advisory, then block only after those controls pass.
- **Fix with:** test-audit
- **Effort:** M

### STUF-115 · P3 · Verify repomod mutation scope beyond the eight protected decisions

- **Area:** Fleet tests
- **Where:** tests/repomod/mutation_gate.py; .github/workflows/repomod-mutation-trial.yml; docs/repomod-mutation.md
- **Problem:** The mutation check protects checkout refusal, upstream fetch, workflow matrix, snapshot entry, fixer publication, checkout path, catalog loading and policy selection decisions (each of the last three added with negative controls); the snapshot beyond entries, the catalog writers, the ignored-rule filtering in lint and fix, and whole-file scope are unverified, so the hosted workflow runs only on its trial branch, its two new shards have not run on a hosted runner, and it is not registered for retention.
- **Recommendation:** Choose the next bounded decision set (the snapshot beyond entries, the catalog writers, or the ignored-rule filtering in `lint_repositories` and fix), add its witness tests and shard, prove it with a negative control, run the shards on the hosted runners, and only then decide whether to register the workflow in fleet/policy/retention.toml.
- **Fix with:** test-audit
- **Effort:** M

### STUF-133 · P3 · Return the Stuff guest's idle memory to the host

- **Area:** Operations · Host
- **Where:** threadripper's Stuff VM unit (`qemu-system-x86_64 ... -m 8192 -drive file=os.qcow2 ...`)
- **Problem:** QEMU keeps every page the guest has touched, so the host holds about 8.2 GiB for the guest regardless of its use; the Stats guest showed the same pattern (4.1 GiB held, under 300 MiB used) until it got a balloon with free page reporting on 2026-11-26 (Stats `e41da366`).
- **Recommendation:** Add `-device virtio-balloon-pci,free-page-reporting=on` and size `-m` to measured need. The change needs a VM restart, which interrupts public reads; do it only with a second serving guest or in an announced window.
- **Fix with:** none
- **Effort:** S

### STUF-138 · P3 · Finish auditing terminal version output across owned commands

- **Area:** Owned-tool CLI
- **Where:** `fleet/policy/owned-tools.toml`; usr `dotfiles/base/.agents/standards/design-cli.md#owned-tools`; audit in this TODO's introducing commit
- **Problem:** The inventory covered 141 command registrations, including 33 exemptions. The first macOS pass probed 28 owned commands. Eighty in-scope commands still need a runtime probe, and mactop timed out under the tested selector. The introducing commit lists all remaining commands and their evidence status.
- **Recommendation:** Audit both required entry points, `--version` and the `version` subcommand, in each verified producer build. Record missing forms, exact footer matches, redirected machine output, and exit behavior separately. `-v` is optional and must keep its established meaning, including verbose. Record Git's terminal `version` subcommand as a follow-up to its qualified terminal flags. File confirmed gaps in producer backlogs and reuse the existing tickets listed in the audit commit.
- **Fix with:** none
- **Effort:** L

### STUF-139 · P3 · Confirm bctl's terminal version entry point and footer

- **Area:** Owned-tool CLI
- **Where:** [bctl help source](https://github.com/joshuarli/bctl/blob/main/crates/bctl/src/help.rs), [help tests](https://github.com/joshuarli/bctl/blob/main/crates/bctl/tests/help.rs), and BCTL-44 in [bctl's backlog](https://github.com/joshuarli/bctl/blob/main/TODO.md)
- **Problem:** The provenance-verified macOS installation exited 2 for bctl --version in a pseudoterminal and under capture. The producer's backlog tool rejects the existing Status field in BCTL-44, so this finding is recorded here.
- **Recommendation:** Implement both `--version` and the `version` subcommand. Show the same maintainer footer once in both terminal responses. Preserve the existing redirected and structured version formats. Keep `-v` as an alias only where it already means version, and preserve verbose or other meanings elsewhere. Test both required forms on a PTY and under capture. Move the record to the producer backlog when it validates.
- **Fix with:** none
- **Effort:** S

### STUF-142 · P3 · Aincrad2 lock is unverified after inventory extraction fixes

- **Area:** dependency inventory
- **Where:** fleet/dependencies/v1/; joshuarli/aincrad2
- **Problem:** The extraction errors for big-pile-of-zig (pip hash options), the rg fork and Asterinas (fuzz and template lock mismatches), and Turso (package-lock links, omitted optional dependencies, uv workspace members) are fixed and those four repositories are now partial, so upgrade ordering no longer skips them. The catalog excludes Aincrad2, so its stale failed inventory entry (npm package-lock parse errors at an old tip) is unverified.
- **Recommendation:** Recheck Aincrad2's package-lock and its inventory entry before returning it to the managed fleet, then close this ticket.
- **Fix with:** root-cause
- **Effort:** S

### STUF-155 · P3 · Run the docs-refresh blinded ablation evaluation across the fleet

- **Area:** fleet · docs
- **Where:** ~/usr docs-refresh skill (references/ablation.md); every active managed repository's residual agent instructions
- **Problem:** The fleet docs refresh (closed 2026-12-04) finished maintenance for all 100 active managed repositories, but blinded ablation evaluation ran for none of the 94 that keep repository-resident agent instructions (6 had none, so evaluation was vacuous). No isolated harness exists that runs fresh solvers with an auditable record of injected instructions and tool access, plus blinded grading. The Buildlib pilot on Threadripper verified only the filesystem control: a git-archive seed mounted read-only in image 334e2a27ea1a, networking off, no capabilities, read-only root, private tmpfs; an unprivileged process could not read the original checkout, global usr tree or Docker socket. Residual agent text stays provisional until evaluated. Per-repository receipts: each repository's refs/notes/docs-refresh, or the deleted inventory via `git show <close commit>^:fleet/docs-refresh-inventory.toml`.
- **Recommendation:** Build the harness in usr: fresh solver inside the pilot container with exposure records, a separate judge model grading anonymized diffs. Preregister the nine-slot A/B/C matrix on Buildlib first, then apply the locked prune rule repository by repository.
- **Fix with:** none
- **Effort:** L

### STUF-156 · P3 · Route the docs-refresh residual findings to their owning repositories

- **Area:** fleet · docs
- **Where:** the repositories named below; each repository's refs/notes/docs-refresh receipt
- **Problem:** The docs-refresh lanes recorded findings outside their docs-only slice that no owning backlog tracks yet. Product defects: zstd-rs ruzstd-cli compress defaults to an unimplemented level and panics; vpn CLI usage text may misdescribe server external-ip and a missing pipe; leveldb-rs `cargo test --workspace` fails at base with asyncdb feature-unification E0252; pi-build 9 of 72 tests fail locally; img webpkit comments cite a missing docs/benchmarking.md. Partly audited docs: crabc scope.md, lanes.md and completion-requirements.md still call D23 current; stats operations.md and roadmap.md; xsh SPEC, TESTING, ARCHITECTURE and reference docs; zig-build, python-build and manganese roadmap/evidence docs; kache docs/*.mdx and campaigns/; tf campaign/ reports and roadmap body; usr TODO.md and skill bodies (sampled); bctl unrouted root research.md; laputa-ui-dashboard suite not run (Node 26.12 vs pinned 26.13.1); big-pile-of-zig Z2 tickets BPOZ-21/22/24 and BPOZ-135's ~30 KB problem field, roadmap lines 200 and 867 and bun-supplement.md still calling native x86_64 deferred, and architecture.md's unverified x86_64 host rows and possibly stale host-OpenSSL test entry. Catalog: 19 public repositories with empty tags were never classified and so were not refreshed.
- **Recommendation:** File each product defect in its owning repository's backlog (doas-rs and pi-build already have entries). Audit the remaining docs when their owning campaigns resume. Classify the 19 pending-tag catalog entries, then refresh any that become active.
- **Fix with:** none
- **Effort:** M

### STUF-157 · P3 · PyPI publish integration tests fail on musl Linux hosts

- **Area:** registries · pypi · tests
- **Where:** crates/stuff/tests/pypi_publish.rs and pypi_first_party.rs (FAKE_PYTHON, PYTHON env); crates/mypypi/src/platforms.rs (host_linux_libc, libc_of_executable)
- **Problem:** The harness points PYTHON at a shell-script fake python. On Linux, mypypi decides the host libc from that executable's PT_INTERP, so a script falls back to glibc and every publish exits 2 with `pypi publish requires a supported host platform for wheel validation: linux-x86_64`. 8aec1235 ignores these tests only on glibc Linux, so on a musl host such as threadripper (Alpine x86-64) they run and fail: on 2026-12-04 at 6268d582, 11 pypi_publish and 9 pypi_first_party tests failed, all with that message. The supported Linux publish host therefore cannot run the PyPI publish suite; only macOS exercises it.
- **Recommendation:** Make the harness's python an ELF that declares the host's musl interpreter (for example a symlink or wrapper whose target is the real musl python3), or let the harness pin the host platform explicitly, then run both suites on a musl Linux host and keep the glibc ignore.
- **Fix with:** none
- **Effort:** S

### STUF-159 · P3 · Mirror index 404s crates present upstream

- **Area:** Cargo mirror coverage
- **Where:** crates.17166969.xyz/current/crates-io sparse index; fleet consumers replacing crates-io
- **Problem:** The mirror 404s index entries present upstream, so a consumer with [source.crates-io] replace-with = stuff cannot resolve ordinary dependencies. Reproduction (2026-12-04): https://crates.17166969.xyz/current/crates-io/3/c/clx returns 404 while https://index.crates.io/3/c/clx returns 200; same for us/ag/usage (ripgrep, at ri/pg/ripgrep, resolves), while se/rd/serde and to/ki/tokio are 200. Found benchmarking hk 1.56.1 (clx required) in the mr-boxington shootout lanes; worked around with direct crates-io. Likely the same root as the cargo publish 403 hold blocking the mirror backlog (435 crates unpublished); if the mirror is curated rather than complete by design, the replacement-source contract needs that documented because any uncached crate breaks resolution fleet-wide.
- **Recommendation:** Publish the missing backlog once the publish-403 hold resolves, or document the curated-mirror contract and the supported fallback; acceptance: clx and usage return 200 from the mirror index.
- **Fix with:** durable-state
- **Effort:** S

