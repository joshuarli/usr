Prefix: USR
Next: 185

### USR-100 · P2 · sync uninstall refuses to remove anything once managed trees have been used

- **Area:** Sync · ownership and uninstall
- **Where:** tools/sync/uninstall.py:40; tools/sync/ownership.py:176; tools/sync/installer.py:3155, 3166, 1477, 3211, 3195; tools/sync/companions.py:197; tools/sync/main.py:375
- **Problem:** Uninstall verifies every recorded path before removing any and aborts on one unverified or changed proof. Whole-directory (D) proofs hash entire trees that normal use rewrites: the managed Python writes __pycache__ into its release tree, companions-mcp writes archives and SHA256SUMS into the shared Pi cache without re-recording its proof, and records older than the proof file never get one. A read-only replay of uninstall's check on this Mac's live dl-owned reported 9 drifted and 106 unverified paths (Pi cache, Node.js and pnpm-npm roots, two python-build releases, ish, srv, stuff, opencode); a unit reproduction with merge_claims, capture_new and _uninstall_locked raised unverified or modified managed path for the Pi cache. sync doctor reports none of it.
- **Recommendation:** Stop proving runtime-mutated trees by whole-tree hash: verify each release payload against its own manifest, or record caches as disposable. Give companions their own cache or re-record its proof. Add a doctor row counting paths uninstall would refuse, and a supported way to record proofs for existing records. Acceptance: an integration case that installs python3, runs it once, installs pi and companions, then uninstalls removes every managed path, and doctor reports drifted and unverified counts beforehand.
- **Fix with:** durable-state
- **Effort:** M

### USR-101 · P2 · Alpine wget-pipe bootstrap fails when USER_NAME is unset

- **Area:** Alpine provisioner
- **Where:** host/setup.sh:163; host/alpine/provision.py:1150, 992; host/alpine/README.md:48, 79, 104, 159
- **Problem:** setup.sh always exports USER_NAME=${USER_NAME:-}, so provision.py's os.environ.get("USER_NAME", "josh") returns an empty string and resolve_user('') fails with user does not exist. The documented one-liners therefore fail unless USER_NAME is set, contradicting README:104 (defaults to user josh); setup.sh:47 defaults to josh while provision.py sees empty. The VM journey always sets USER_NAME, so no check covers this path. Proven by code trace, not on an Alpine host.
- **Recommendation:** Own the default in one place, for example os.environ.get("USER_NAME") or "josh" in provision.py, and stop exporting an empty value. Acceptance: a test running provision main with USER_NAME='' resolves the user josh.
- **Fix with:** single-source-of-truth
- **Effort:** S

### USR-105 · P2 · A worker that leaves a background process stays running and cannot be cancelled

- **Area:** pi-subagent-bridge · process lifecycle
- **Where:** tools/pi-subagent-bridge/src/command.ts:73, 150; src/codex.ts:67; src/hybrid.ts:148
- **Problem:** workerAlive treats a Codex or Command Code run as alive while any member of the leader's process group lives, but cancel verifies only the leader's identity and refuses to signal once it has exited. The worker prompt tells workers to detach slow commands, so one leftover server or sleep & keeps the session running with a success receipt on disk, holds the worktree lease, and worker_cancel returns interrupted false. A scratch test spawning sh -c 'sleep 20 & exit 0' with a success result printed state after leader exit: running and cancel signaled: false.
- **Recommendation:** While the recorded process group still exists, let cancel signal the group (a pgid cannot be reused while the group lives), or report a distinct state for a leader that exited with a receipt while descendants remain, so the lease and the parent's next step are clear. Acceptance: that fixture can be cancelled through worker_cancel and status then leaves running.
- **Fix with:** lifecycle-concurrency
- **Effort:** M

### USR-114 · P2 · Core tools install the newest prerelease with no pin, signature or hold

- **Area:** Sync · installers and release trust
- **Where:** tools/sync/installer.py:428, 384, 1115, 1133, 2180, 2218, 2349, 2528, 1453
- **Problem:** build_release installs the newest of five release tags from releases.atom for python3, node, git, ssh, oxish and ffmpeg, and SHA256SUMS comes from the same release as the archive, so it proves only transport integrity: whoever can publish to the laputa-systems build repositories can ship a matching archive and sum, and sh sync hosts apply rolls it to every host, including ssh and python3. Only the Pi runtime has a tracked pin (tools/pi/runtime.pin.json), while fx (1028) and player (2841) check signatures. No tool can be held on its current build: rolling back a broken release means repointing current by hand, which the next sync undoes. Code facts proven; exploitation unproven.
- **Recommendation:** Pin git, ssh, python3 and node like Pi, with a tag and sha256 per target in a tracked pin file, so a bump is a reviewed commit and a revert is the rollback; at minimum add a per-tool hold. Acceptance: sh sync tools git installs exactly the pinned digest, and a test shows a newer release is ignored.
- **Fix with:** security
- **Effort:** M

### USR-115 · P2 · Changed-file check selection passes Python with lint only and omits five suites

- **Area:** Tests · change-selected gate
- **Where:** tools/sync/checks.py:228, 229, 309
- **Problem:** The per-file ruff and ty checks count as covering every .py file, so unmapped never fires for Python: tools/todo/src/todo.py, tools/usage/src/usage.py, tools/close-stale-prs/src/close_stale_prs.py and tools/sync/checks.py select only ruff and ty, tools/pi/test_runtime_profiles.py does not select itself, and tools/sync/test_checks.py, tools/todo/tests/test_todo.py, tools/usage/tests/test_usage.py, tools/close-stale-prs/tests/test_close_stale_prs.py and tools/sync/test_kache_archive.py are in no registry entry. On 2026-11-20 a checks.py edit broke test_checks.py while sh sync check --changed selected only lint for it.
- **Recommendation:** Stop per-file lint checks from counting toward coverage and register the five suites with covers patterns. Acceptance: in test_checks.py, an edit to todo.py selects test_todo, checks.py selects test_checks, a changed test selects itself, and a Python file with no behavior check is reported unmapped.
- **Fix with:** test-pyramid
- **Effort:** S

### USR-116 · P2 · Tracked sh shim overrides test fixtures' XDG directories with the host's

- **Area:** Tests · host contamination
- **Where:** dotfiles/base/.local/bin/sh:4; dotfiles/base/.config/sh/config.sh:19; dotfiles/dsh-launcher-test.sh
- **Problem:** Checks invoke sh from PATH, which on synced hosts and in CI is ~/.local/bin/sh; it sources config.sh, which re-exports XDG_CONFIG_HOME, XDG_CACHE_HOME and XDG_DATA_HOME, overwriting a test's inline values when XDG_CONFIG_HOME is already exported. dsh-launcher-test.sh fails through the shim at HEAD (exec: .../home/.local/share/dsh/bin/dsh-tui: not found although the test set XDG_DATA_HOME) and passes with /bin/sh and the shim off PATH. Twenty test files set XDG variables. The shim also writes "sh: /.config/sh/config.sh not readable, continuing without shared environment" to stderr whenever HOME and XDG_CONFIG_HOME are empty, which a test that clears its children's environment always hits: on 2026-12-05 the xsh native suite on m1-max failed test-gnu-env env_S_script_log, test-uu-nohup's pseudo-terminal case and test-gnu-misc nohup_log, which compare a child sh's stderr exactly, and all three passed with /bin/sh ahead of the shim in PATH.
- **Recommendation:** Run registry sh checks with /bin/sh or with ~/.local/bin removed from PATH, and have config.sh keep XDG values that are already set. Acceptance: sh dotfiles/dsh-launcher-test.sh passes through the shim on this host, and a fixture proves a preset XDG_DATA_HOME survives a shim-invoked child, and env -i through the shim writes nothing to stderr.
- **Fix with:** isolate-effects
- **Effort:** S

### USR-127 · P2 · Live Codex bridge workers die silently on this Mac

- **Area:** pi-subagent-bridge · test isolation
- **Where:** tools/pi-subagent-bridge/test/ (npm test); test/codex.test.ts:126-132; test/command.test.ts:195-269
- **Problem:** On 2026-11-20 on this Mac, Codex bridge workers started after about 18:02 local exited mid-run with no turn.completed, turn.failed or error event and stderr only Reading additional input from stdin; the bridge reported interrupted with no fallback. Affected: usrw_de2f41eb, usrw_ae450e43, usrw_b0273670, usrw_593cd847 and usrw_47289e45 in another checkout, and usrw_ff4bc30e and usrw_32520f9d here. The first deaths overlapped a bridge test run (pid 25124), but usrw_47289e45 died at about 02:08:50Z after 21 completed items with no node --test process running, no jetsam or memorystatus log entries, 71% free memory and 686 of 8000 user processes. Workers started before 18:02 ran for an hour. The cause is unestablished: candidates include a test or tool signalling a process group it did not create, an external reaper, and Codex CLI itself exiting.
- **Recommendation:** Reproduce with a long Codex worker while recording the exit status and signal of the codex process (for example by having the bridge launcher record wait status) and process accounting around the exit, then fix the killer or, if Codex exits on its own, classify a silent exit before edits as a provider failure eligible for fallback. Acceptance: a recorded death names its signal or exit status, and a regression check keeps an unrelated detached worker process group alive across the full bridge test suite.
- **Fix with:** root-cause
- **Effort:** M

### USR-133 · P2 · worktree-retire leaves a half-removed worktree when a delete fails

- **Area:** Worktree lifecycle
- **Where:** worktree-retire submodule and main worktree removal
- **Problem:** On 2026-11-21 retiring laputa's `.work/wt/kernel-rebase` hit root-owned build outputs (written by Docker builds) and read-only Go module cache directories. `git worktree remove` deregistered the submodule worktree, then failed to delete its files with "Permission denied", and later did the same for the main worktree. Each rerun then refused with `gitfile does not point to a valid repository`, so the lane could only be finished by hand: chown through a container, chmod u+w, recreate the empty submodule directory, and remove the deregistered leftovers.
- **Recommendation:** Before removing anything, check that every path under the worktree is owned by the caller and writable, and refuse with the offending paths (and the container chown that fixes them) when not. Treat a worktree whose registration is already gone but whose directory remains as resumable rather than as an error. Acceptance: a fixture worktree with a root-owned file and a read-only directory is refused before any deregistration, and a fixture left half-removed is finished by a rerun.
- **Fix with:** none
- **Effort:** S

### USR-136 · P2 · setup-kache verifies under a stale default nightly, not the toolchain the target repo pins

- **Area:** Dotfiles · setup-kache
- **Where:** dotfiles/base/.local/bin/setup-kache (default nightly argument; rustup install, both doctor checks, and the cargo probe)
- **Problem:** On a fresh Alpine edge box (2026-11-23), plain `setup-kache` installed kache 2.0.0-rc.2 from release-8d78da5c10cf741966733d5cf494b982e9f41d31 and finished with "verified under nightly-2026-09-15". The only rust-toolchain.toml on the box (in ~/d/kache) pins nightly-2026-11-09, which is also the active default toolchain. The script's own header says the toolchain check "matches rust-toolchain.toml files that pin channel + rust-src component", but it runs `kache doctor --json` and builds the cargo probe under 09-15, so it cannot catch a wrapper/toolchain incompatibility under the pin the project actually builds with. --nightly and KACHE_NIGHTLY overrides exist, so this does not block setup.
- **Recommendation:** Read the channel from the target project's rust-toolchain.toml when present and verify under it; otherwise update the default from nightly-2026-09-15 to the current pin. Acceptance: `setup-kache` with no flags in a checkout whose rust-toolchain.toml pins nightly-2026-11-09 logs that channel as verified, and both doctor checks and the cargo probe execute under it.
- **Fix with:** none
- **Effort:** S

### USR-137 · P2 · Command Code's .commandcode/taste file blocks automatic provider fallback

- **Area:** pi-subagent-bridge · fallback
- **Where:** tools/pi-subagent-bridge fallback admission (worktree-untouched check)
- **Problem:** When the Command Code primary fails with "Insufficient credits", the run has already written `.commandcode/taste/taste.md` in the lane worktree. worker_status then reports state `blocked_partial_work` with changed_paths [".commandcode/taste/taste.md"] (out of scope) and refuses the automatic switch to Pi/Codex, although no task edit exists. Reproduced 2026-11-23 on xsh lane `.work/wt/f4-profile` (session usrw_9bca3154…); removing `.commandcode/` by hand let the next worker_status fall back normally. Earlier sessions the same day produced the same directory without blocking, so the trigger may depend on timing.
- **Recommendation:** Treat the Command Code runner's own state directory as harness bookkeeping, not lane edits: exclude `.commandcode/` from the untouched-worktree check and the scope check (or have the runner write it outside the worktree), and remove it on fallback. Acceptance: a Command Code credit failure that leaves only `.commandcode/` falls back to the next route without parent action, and a real tracked edit still blocks.
- **Fix with:** lifecycle-concurrency
- **Effort:** S

### USR-155 · P2 · aarch64 VM journey cannot log in on tty1 because QEMU sendkey input never arrives

- **Area:** Alpine VM test
- **Where:** host/alpine/tests/vm.sh (type_tty1, graphical session stage)
- **Problem:** On an Apple Silicon host (hvf, -M virt, virtio-gpu-pci, qemu-xhci, usb-kbd), sh host/alpine/tests/vm.sh at 26ff3aeb passes install, rerun and home verify desktop (65 up to date) but fails the graphical session: tty1 shows login:, type_tty1 josh sends monitor sendkey events, and 90 s later tty1 still runs /sbin/getty with no /bin/login, so the Password: prompt never appears and dwl and ghostty-custom never start. Keyboard events from the QEMU monitor do not reach the aarch64 console. The x86_64 path (KVM, PS/2) has not been rerun since GHO-1 in joshuarli/ghostty was fixed.
- **Recommendation:** Reproduce by booting the aarch64 VM, then sending monitor sendkey a and reading /dev/vcs1. Find why usb-kbd events are not delivered to tty1 (for example a missing usbhid or xhci module in the stable initramfs or kernel, or the console being on another device), make type_tty1 work on aarch64, and fail fast with the tty1 contents when the echoed username does not appear. Then rerun VM_ARCH=x86_64 sh host/alpine/tests/vm.sh on a KVM host to complete GHO-1's x86_64 acceptance.
- **Fix with:** none
- **Effort:** M

### USR-156 · P2 · intercom and companion files fail the existing ty check

- **Area:** Types · Intercom and sync
- **Where:** tools/intercom-tailnet/intercom_tailnet.py, tools/intercom-tailnet/test_intercom_tailnet.py, tools/sync/companions.py, tools/sync/test_companions.py
- **Problem:** At base revision 1eddc847e729b7dfd51dcef570cae2191c0776e2, uvx ty check reports 48 diagnostics across these four files, so the changed-file check fails for otherwise valid changes.
- **Recommendation:** Repair the pre-existing type contracts and validation in these files without suppressing diagnostics, then run their behavior tests and the changed-file checks.
- **Fix with:** typing-audit
- **Effort:** M

### USR-169 · P2 · Only Claude consumes mail channel notifications

- **Area:** agent-mail · harness delivery
- **Where:** tools/mail/mail.py:515; docs/mail.md; dotfiles/base/.codex/config.toml; dotfiles/base/.pi/agent/mcp.json
- **Problem:** Registering the same MCP server gives every configured harness callable mail tools, but only Claude processes claude/channel notifications. Other harnesses have a documented pending poll and no automatic turn-boundary invocation, so a message can sit unread until the agent chooses to poll.
- **Recommendation:** Add a shared mail check operation with JSON and meaningful exit status, wire it to each harness's supported turn or stop hook where one exists, and otherwise state the explicit polling step in that harness contract. Add a conformance check proving the wakeup path, and keep AGENT_MAIL_SESSION explicit at harness boundaries that rename their process.
- **Fix with:** single-source-of-truth
- **Effort:** M

### USR-170 · P2 · sync never moves kache to a newer release

- **Area:** Sync · kache task
- **Where:** tools/sync/main.py:289 kache_record_problem, 314 kache_status, 324 kache_apply
- **Problem:** kache_status treats an installed kache as current whenever .kache-release's tag is well formed and its two digests match the installed binaries, without comparing that tag to the newest release-* tag. kache_apply therefore never runs for an installed host, so a published kache release reaches consumers through buildlib but never the machine running sync. On 2026-12-01 the host still reported release-a9c5a479f3a27426cf4ade018798a37217727829 after release-1a57ddd857c25defbd923cc5ccd3ad4e40148445 (the build-script replay fix) shipped; `sh sync plan` reported everything up to date, and the new release installed only with `setup-kache --version release-1a57ddd857c25defbd923cc5ccd3ad4e40148445 --force`.
- **Recommendation:** Compare the record's tag with the newest release-* tag from joshuarli/kache's releases.atom in kache_status, and treat a newer release as an outdated probe so kache_apply runs setup-kache again; keep a network failure from turning the probe red. Acceptance: with .kache-release naming an older tag and the newest release reachable, `sh sync plan` lists kache as stale and `sh sync` installs the newest release and rewrites the record.
- **Fix with:** none
- **Effort:** S

### USR-175 · P2 · A corrupted installed tool payload is reported current and never repaired

- **Area:** Sync · tools and doctor
- **Where:** tools/sync/installer.py (locked tools through buildlib.tools.install); tools/sync/sync_locked.xsh and buildlib xsh/tool_install.xsh (XSH); tools/sync/sync_doctor.xsh and dotfiles/doctor
- **Problem:** Both executors treat an existing program directory in buildlib's cache as installed without rehashing it. After a byte flip or truncation of `~/.local/share/buildlib/cache/rg/<digest>/rg`, `sync tools rg` reports `rg … is current` with exit 0, offline and online, the launcher keeps resolving to the corrupt bytes, and nothing repairs them. The XS-5 journey (tools/sync/xsh-qualify, phase 5a) reproduces it for rg, fd, jaq and ctrs on macOS arm64, Alpine x86-64 and Alpine arm64, with identical Python and XSH outcomes. Rehashing every installed tree on every run is not an acceptable cost, so this is an accepted limit for the XSH campaign, not a cutover blocker.
- **Recommendation:** Once buildlib has a verify and repair mode for an installed cache entry (BLIB-12), have `sync doctor` report entries that fail it and repair them on request, in both executors. Acceptance: the journey's phase 5a corruption is reported by doctor and repaired by the repair command, and phase 5a passes.
- **Fix with:** durable-state
- **Effort:** M

### USR-176 · P2 · SIGKILL during `sync tools` leaks staging that no later run reclaims

- **Area:** Sync · tools
- **Where:** buildlib tools.install (`tempfile.mkdtemp(dir=cache)`) and xsh/tool_install.xsh (`fs.tempdir_in`); the ctrs archive installer's `~/.local/share/ctrs/.tmpXXXX` staging; launcher writes in `~/.local/bin/.NAME.XXXX.tmp`
- **Problem:** Killing a `tools` run while it stages leaves `~/.local/share/buildlib/cache/<tool>/.tmpXXXX` (XSH) or `tmpXXXX` (Python) directories, holding partial archives and extracted trees. Depending on where the kill lands, it also leaves ctrs' staging with its 1 TiB sparse `data.img` and a launcher temporary. The rerun converges but never removes them. Reproduction: the XS-5 journey's phase 6, or in a scratch home run `sh sync tools rg fd jaq`, SIGKILL the run and its children once `find ~/.local -name '.tmp*'` prints, then rerun and list the cache. Reproduced on macOS arm64, Alpine x86-64 and Alpine arm64.
- **Recommendation:** Reclaim stale staging at the start of the next run, under the writer lease, in both executors: buildlib's cache staging (BLIB-13) and sync's own installer staging. The next install of a launcher, `current` link or single-binary release tool already removes that path's stale `.NAME.` stages, and ffmpeg prunes its `.ffmpeg.*` stages. Acceptance: journey phase 6 passes with no staging left after the rerun.
- **Fix with:** durable-state
- **Effort:** M

### USR-177 · P2 · `sync tools` does not claim the parent directories it creates

- **Area:** Sync · ownership
- **Where:** tools/sync/installer.py and tools/sync/sync_tools.xsh claims; tools/sync/ownership.py merge_claims; tools/sync/sync_ownership.xsh merge
- **Problem:** When `tools` creates a missing parent such as `~/.local/share` or `~/.local/bin`, neither executor records it in the ownership record. The record after a fresh home therefore depends on which command takes the writer lease first: `tools` then `links` records different directory entries from `links` then `tools`. The XS-5 journey's phase 7 accepts either serial order for this reason.
- **Recommendation:** Claim the directories `tools` creates, in both executors. Acceptance: phase 7 compares every concurrent home with one serial reference.
- **Fix with:** durable-state
- **Effort:** S

### USR-183 · P2 · Live XSH qualification covers only links and four tools, not apply, bridge or the default tool set

- **Area:** Sync · XSH qualification
- **Where:** tools/sync/xsh-qualify (runs list, layers, launchers, plan, doctor, links and `tools rg fd jaq ctrs`); tools/sync/test_xsh_tools_journey.py (live, locked tools only)
- **Problem:** The XS-5 journey runs `list`, `layers`, `launchers`, `plan`, `doctor`, `links` and `tools` for `XSH_QUALIFY_TOOLS` (default rg fd jaq ctrs) against the live network. `apply`, `bridge`, `uninstall`, `hosts` and the rest of each platform's default tools (the npm tools, harness CLIs, Pi, archive bundles, macOS apps) run under the XSH executor only in offline differentials against fixture releases. No XSH run has installed them from their real releases, and no XSH `apply` has run real Homebrew or Alpine host setup. A default cutover would make `sh sync` run exactly that path on every host.
- **Recommendation:** Before the owner decides the default, run `SYNC_EXECUTOR=xsh sh sync apply` (and `bridge`, then `uninstall`) on a disposable host per platform with the pinned runtime, compare the home and ownership record with a Python run of the same revision, and either extend xsh-qualify with such a phase or record the runs as dated evidence. Acceptance: a recorded XSH `apply` of every default tool on macOS arm64, Linux x86-64 musl and Linux arm64 musl that matches the Python executor's home, followed by a clean Python `uninstall`.
- **Fix with:** none
- **Effort:** M

### USR-184 · P2 · XSH tool differentials fail under a set-group-ID TMPDIR, as on an adduser home

- **Area:** Sync · XSH differential tests
- **Where:** tools/sync/test_xsh_tools_archive.py (expected directory modes such as `("dir", 0o700)` for release directories); tools/sync/test_xsh_tools_harness_a.py (codex and devin release fingerprints); tools/sync/test_xsh_tools_pi.py; tools/sync/sync_harness_tools.xsh `normalize_modes` (`chmod(493)` on every extracted directory); tools/sync/installer.py `stage_dir` and `extract_archive`
- **Problem:** Alpine's `adduser -D` makes a 2755 home, so a TMPDIR under it passes the set-group-ID bit to every directory a test creates. With TMPDIR there, test_xsh_tools_archive.py fails 18 test methods (104 subtests) on lisa (x86_64, xsh 91046e622) with the USR-180 fix applied and 35 methods on origin/main e74b6a6d in a linux/arm64 container with a 2775 TMPDIR; every method failing on the branch also fails on main. The asserted mode is 0o2700 where the test expects 0o700, and ffmpeg and bctl release entries differ in home comparisons. test_xsh_tools_harness_a.py fails 5 methods (7 subtests) on lisa with the fix and 13 subtests on main in the container, including all 5, where the XSH and Python fingerprints of a codex or devin release directory differ. test_xsh_tools_pi.py fails the same 15 methods (35 subtests) with and without the fix in that container. On macOS, where new directories do not inherit the bit, all three modules pass at the same revision; in a Linux container whose TMPDIR lacks the bit, test_codex_follows_a_custom_home passes. Reproduction: run the module in alpine with `mkdir -p $TMPDIR && chmod 2775 $TMPDIR`, SYNC_LINKS_XSH and SYNC_LINKS_XSH_BUILDLIB set.
- **Recommendation:** Separate the test assumption from executor divergence: make expected directory modes relative to what mkdir gives under the test's TMPDIR (as test_72 in test_links.py does), then compare the remaining XSH and Python modes and fix the executor that drops or adds the bit (normalize_modes clears it on extracted directories). Acceptance: the three modules pass with a 2775 TMPDIR on Linux and with a plain one.
- **Fix with:** reference-parity
- **Effort:** M

### USR-75 · P3 · clang plus mold host links intermittently segfault and leave truncated artifacts

- **Area:** rust toolchain
- **Where:** dotfiles cargo config (linker clang, -B/usr/local/libexec/mold); Linux host, clang 23.1.3, mold 3.0.0
- **Problem:** On 2026-11-15 several XSH cargo test builds failed with linking with clang failed: signal 11 (SIGSEGV), with 48 GiB free and under heavy unrelated host load; a retry usually succeeds, but one crash left an 18 KiB build_script_build that cargo treated as fresh, so every later build failed until the target directory was deleted.
- **Recommendation:** Capture a crashing link (RUSTC_LOG or -Clink-arg=-v plus a core dump) to tell a mold crash from a clang driver crash, then report upstream or pin a mold release; meanwhile document deleting the target directory after a crashed link.
- **Fix with:** A reproduced crash with a core or backtrace and the mold/clang versions
- **Effort:** M

### USR-87 · P3 · FX ACP worker has no live-inference proof on the intended Go DeepSeek route

- **Area:** Delegation
- **Where:** tools/pi-subagent-bridge/experiment/fx/live-pilot.mjs; docs/roadmap.md (Campaign: Runtime-independent worker bridge and FX) (Phase 2 parked)
- **Problem:** Every FX qualification used a scripted loopback provider; the 2026-11-19 recheck hit the OpenCode Go monthly limit (429 GoUsageLimitError), so FX prompts and tools have never produced useful work on a real model, and whether compaction helper calls are counted in reported usage is unverified.
- **Recommendation:** After the Go reset run npm run spike:fx -- --live opencode-go (ACP transport, bounded six jobs plus one correction), independently check results, record usage including compaction, then the Contributor Spark scout/mechanic cells.
- **Fix with:** none
- **Effort:** M

### USR-88 · P3 · FX 0.0.17 built-in web_fetch cannot be prevented, giving read-only FX tiers public-URL egress

- **Area:** Delegation
- **Where:** tools/pi-subagent-bridge/src/fx.ts (FX_UNGATED_TOOLS); tools/pi-subagent-bridge/src/fx-acp-supervisor.ts (policy stop); docs/roadmap.md (Campaign: Runtime-independent worker bridge and FX) (egress defect)
- **Problem:** web_fetch runs for public URLs under a deny-all permission set in auto and ask modes, and still runs when hidden by tool_placement or called through a denied toolbox; the bridge only detects and stops the run after the call may have executed, unlike Pi scouts which have no network tool.
- **Recommendation:** Before routing any read-only tier to FX, requalify a newer FX release that honors a deny rule for web_fetch, or contain FX network egress at the OS level to the provider endpoint; keep the detection stop either way.
- **Fix with:** security
- **Effort:** M

### USR-89 · P3 · FX pin carries workarounds for three 0.0.17 upstream defects that need requalification on upgrade

- **Area:** Delegation
- **Where:** tools/pi-subagent-bridge/experiment/fx/pin.json; tools/pi-subagent-bridge/src/fx.ts (ACP args, shell option, tool_placement)
- **Problem:** FX 0.0.17 fails ACP session/new with -32603 whenever --provider is passed, its shell tool cannot snapshot busybox ash on Alpine, and web_fetch is ungated; the adapter works around each, and a release upgrade could change any of them silently.
- **Recommendation:** When adopting a newer FX release, update pin.json per target, rerun npm run spike:fx -- --local plus experiment/fx/linux.sh arm64 and amd64, and drop each workaround only with a reproduction showing it is fixed.
- **Fix with:** none
- **Effort:** M

### USR-102 · P3 · Reusable Tailscale auth key leaks into argv and installer children

- **Area:** Alpine provisioner · secrets
- **Where:** host/alpine/provision.py:691, 54, 1059; tools/sync/installer.py:3325, 1749, 1806
- **Problem:** tailscale up receives --auth-key=KEY on its argv, visible in ps while it runs, and README:155 recommends a reusable key. as_user uses su without -l and installer.py passes env=dict(os.environ) to children, so TS_AUTHKEY reaches vendor bash installers and npm installs run by sync tools. Unproven at runtime: depends on busybox su keeping the environment.
- **Recommendation:** Remove TS_AUTHKEY from the environment given to as_user and installer children, and pass it to tailscale through a 0600 file or stdin. Acceptance: a unit test shows neither the as_user environment nor the tailscale argv carries the key.
- **Fix with:** security
- **Effort:** S

### USR-103 · P3 · pinact template-injection check misses workflow_run fields and github-script

- **Area:** pinact · security lint
- **Where:** tools/pinact/src/pinact/security.py:73, 409; tools/pinact/README.md:62
- **Problem:** UNTRUSTED_PREFIXES omits github.event.workflow_run head and display fields although workflow_run is a high-risk trigger at security.py:69, and only run: bodies are scanned, not with.script on actions/github-script. pinact lint --profile=strict on a scratch workflow reported only github.event.issue.title in run:, and passed workflow_run.head_branch, workflow_run.head_commit.message and an interpolation in github-script with.script.
- **Recommendation:** Add the workflow_run head and display fields to the untrusted set and scan with.script on actions/github-script. Acceptance: each of those three cases yields one template-injection finding and existing negative cases still pass.
- **Fix with:** security
- **Effort:** S

### USR-104 · P3 · Root setup.sh run drops GH_TOKEN and reports success without key upload

- **Area:** Alpine provisioner · GitHub auth
- **Where:** host/setup.sh:39, 59; host/alpine/README.md:86
- **Problem:** setup.sh re-executes through su -l, which resets the environment, so the unattended GH_TOKEN install documented at README:86-93 loses the token when run as root; without a terminal it prints GitHub is not authenticated, skips the key upload and still exits successfully. Unproven: code trace only.
- **Recommendation:** Pass GH_TOKEN through explicitly to the target-user step, or fail when the upload was requested and skipped. Acceptance: a root run with GH_TOKEN set registers the key, and a skipped upload exits nonzero.
- **Fix with:** root-cause
- **Effort:** S

### USR-106 · P3 · An unacknowledged Pi steer freezes worker_status for the MCP server's life

- **Area:** pi-subagent-bridge · steering
- **Where:** tools/pi-subagent-bridge/src/hybrid.ts:668, 673, 678, 536, 307; README.md:113
- **Problem:** A steer that returns pending keeps pending_steer with caller_pid set to the server's own pid; status skips advance while that caller lives and reconciles only when it is dead, so in a long-lived MCP server status becomes read-only: no lease release, no pre-edit fallback, and every later steer is refused. A repro using the hybrid test helpers showed state succeeded, pending true and the lease still held after the Pi run finished, and a second steer failed with A steer is already pending. test/hybrid.test.ts:812 stops before this point.
- **Recommendation:** Record the steer request_id and reconcile it from the receipts file in advance, or resolve the steer as failed once the Pi run is terminal; advance when the pending caller is the current process. Acceptance: the repro shows the lease released and last_steer set.
- **Fix with:** audit-implicit-state-machine
- **Effort:** S

### USR-107 · P3 · Bridge session lock can be stolen from a live holder and never recovers a dead one

- **Area:** pi-subagent-bridge · locking
- **Where:** tools/pi-subagent-bridge/src/hybrid.ts:101
- **Problem:** The session lock directory records no holder. On EEXIST any caller that sees a pending_steer with a dead caller_pid deletes the lock and enters, while the live process reconciling that steer may still hold it, and runResume and runCancel never clear pending_steer; two processes can then run fallback or launch concurrently, and the first holder's finally deletes the second's lock. Conversely, a crash while holding the lock without a pending steer wedges status, resume and cancel with transition in progress, and no recovery is documented. Proven by code trace, not executed.
- **Recommendation:** Write the holder pid and process start time into the lock and take it over only when that holder is proven dead. Acceptance: a test with a live holder and a dead pending-steer caller refuses the second caller, and a dead-holder lock is recovered.
- **Fix with:** lifecycle-concurrency
- **Effort:** M

### USR-109 · P3 · Pi runs record no process identity and only their starter can cancel them

- **Area:** pi-subagent-bridge · Pi lifecycle
- **Where:** tools/pi-subagent-bridge/src/pi-port.ts:61, 97, 210; README.md:119
- **Problem:** Pi liveness is a bare kill(pid, 0) without start time, interrupt uses only the in-process children map, and the host is not spawned detached. A Pi run started from the CLI or before an MCP restart cannot be cancelled (interrupted false), a reused PID shows a dead host as running ahead of its result file, and the host shares the server's process group, contradicting README:119. Proven by code trace.
- **Recommendation:** Record and verify the Pi host's process start time as Codex and Command Code runs do, spawn it in its own group, and allow a verified signal from any bridge process. Acceptance: a Pi run started in one bridge instance is cancelled from a fresh instance after the identity check.
- **Fix with:** lifecycle-concurrency
- **Effort:** M

### USR-110 · P3 · No test drives real Codex failure events through fallback classification

- **Area:** pi-subagent-bridge · tests
- **Where:** tools/pi-subagent-bridge/src/codex.ts:68; test/hybrid.test.ts (Codex fallback tests)
- **Problem:** Every Codex fallback test injects status() directly; rg turn.failed test src matches only src/codex.ts:68. The mapping from a Codex event stream to failed plus error is unchecked, and a refusal that arrives only as an error event without turn.failed is classified interrupted (codex.ts:69), which never falls back, so provider-refusal fallbacks such as the cybersecurity refusal may not fire on real output. Unproven: what real Codex emits for that refusal. On 2026-11-20 a docs-only worker run (session usrw_ff4bc30e) exited after eight command_execution events with no turn.completed, turn.failed or error event and an empty stderr apart from Reading additional input from stdin; the bridge reported interrupted with no fallback, so the parent had to relaunch by hand.
- **Recommendation:** Add a fake Codex in test/codex.test.ts that emits thread.started, error and turn.failed with refusal text, asserting failed and fallback to command-code, plus a captured real refusal stream when available.
- **Fix with:** test-audit
- **Effort:** S

### USR-111 · P3 · Pre-existing owner end-to-end bridge test fails on this host at HEAD

- **Area:** pi-subagent-bridge · owner protocol
- **Where:** tools/pi-subagent-bridge/test/owner.test.ts:925
- **Problem:** On 2026-11-20 the test CLI start never becomes an owner and MCP server + owner CLI work end-to-end with clean shutdown failed in the full suite and alone, both with the working tree and in a clean worktree at 78bea96c: the owner command receipt was rejected with reason not-running instead of accepted for cli-int-1. The host load average was above 60, so a timing dependency is possible but unestablished. npm test therefore reports failure for every bridge change.
- **Recommendation:** Reproduce on a quiet host, then find whether the owner endpoint is not yet running when the command is sent or has shut down early, and fix the cause rather than widening timeouts. Acceptance: the test passes repeatedly under load and on a quiet host.
- **Fix with:** root-cause
- **Effort:** S

### USR-117 · P3 · make test and CI omit 29 registered checks, one red at HEAD

- **Area:** Tests · tier shape
- **Where:** tools/sync/checks.py:236 (SUITE); Makefile:35; .github/workflows/ci.yml; AGENTS.md:58
- **Problem:** 29 registered behavior checks outside SUITE run only through sh sync check --changed, which CI never uses: alpine-provision, instructions, sync-auth, sync-launcher, sync-hosts, mail-mcp, macos-tool, macos-lean, power-policy, skills-tool, cpu-guard, dsh, owned-help, setup-linux and others; dsh fails at HEAD. AGENTS.md flags only todo as outside make test, so the Verification section reads as complete. Running the omitted checks took about 120 s on a busy host.
- **Recommendation:** Run the changed-file selection against the merge base for pull requests, and mark each tier in AGENTS.md Verification as suite or changed-only. Acceptance: a change touching dotfiles/base/.local/bin/dsh runs the dsh check before merge.
- **Fix with:** test-pyramid
- **Effort:** S

### USR-118 · P3 · Suite runner stops at the first failure and records no per-check time

- **Area:** Tests · cost and observability
- **Where:** tools/sync/checks.py:435 (run_suite); Makefile:36; AGENTS.md:53
- **Problem:** run_suite returns on the first failing check, hiding later regressions behind one red result after minutes of waiting, and records no durations, so the 230 to 283 s suite time cannot be attributed to any check; execute() already records start and finish times for --changed.
- **Recommendation:** Run every suite check, print each exit status and duration, and exit nonzero at the end. Acceptance: with one injected failing check the remaining checks still run and a summary lists every duration.
- **Fix with:** test-pyramid
- **Effort:** S

### USR-119 · P3 · The test suite is defined in three places that drift

- **Area:** Tests · duplicated facts
- **Where:** Makefile:37; tools/sync/checks.py:236; tools/sync/test_checks.py:100
- **Problem:** make test runs nine inline commands besides sh sync check, seven duplicating registry checks (pi-release-install, pi-sync-bridge-offline, opencode-worker, pk, pk-sh-syntax, policy-generator, pi-offline), and tools/pi/test_runtime_profiles.py has no registry entry. test_checks.py:100 hard-codes a second copy of SUITE's rendered commands, so every suite change edits two lists; on 2026-11-20 adding the wol check broke it.
- **Recommendation:** Move the Makefile commands into SUITE, registering runtime-profiles, reduce test to sh sync check, and replace the hard-coded list with invariants such as uniqueness and existence. Acceptance: make test runs the same commands and SUITE is the only list.
- **Fix with:** single-source-of-truth
- **Effort:** S

### USR-120 · P3 · Installed runtime generations accumulate with no retention

- **Area:** Sync · operability
- **Where:** tools/sync/pi_release.py; tools/sync/installer.py:2234, 2253, 2472, 1736; docs/pi.md:14
- **Problem:** Only gluon, bctl and ffmpeg prune old releases; Pi never prunes pi-runtime/releases and Node removes only the release it replaces. On this Mac on 2026-11-20: 7 Pi generations in 4 days (906 MiB), Pi release cache 145 MiB, legacy ~/.local/share/pi 153 MiB, 3 Node releases 1.6 GiB, 7 python-build trees 329 MiB, 5 git trees 29 MiB, about 3 GiB. The cleanup skill excludes host caches and uninstall is all-or-nothing, so nothing supported reclaims them.
- **Recommendation:** Apply one retention rule, such as current plus one previous plus anything pinned, in every versioned installer, and document it beside rollback in docs/pi.md. Acceptance: after two upgrades each tool's releases directory holds at most two trees, with a test per installer.
- **Fix with:** single-source-of-truth
- **Effort:** M

### USR-121 · P3 · claude-or and claude-ds read one vault secret for two providers

- **Area:** Dotfiles · provider launchers
- **Where:** dotfiles/base/.local/bin/claude-or:7; dotfiles/base/.local/bin/claude-ds:14; dotfiles/base/.local/bin/dsh
- **Problem:** Both launchers run vault ANTHROPIC_AUTH_TOKEN -- claude against different base URLs (OpenRouter and api.deepseek.com), so whichever provider's key is stored under that name is sent to the other provider too; dsh already names the DeepSeek key DEEPSEEK_API_KEY. Neither forwards its arguments or has a test, and a missing entry fails with a hex-encoded file name. The shared name is proven; no host here has the entry, so an actual leak is unproven.
- **Recommendation:** Use one vault name per provider (OPENROUTER_API_KEY, DEEPSEEK_API_KEY) mapped to ANTHROPIC_AUTH_TOKEN inside each launcher, and forward "$@". Acceptance: a stub-vault test shows each launcher requests only its own provider's entry and passes its arguments through.
- **Fix with:** security
- **Effort:** S

### USR-122 · P3 · ruff and ty run unpinned through uvx in lint and checks

- **Area:** Build · lint dependencies
- **Where:** lint:15; tools/sync/checks.py:109, 228, 229, 233; ty.toml
- **Problem:** uvx resolves whatever ruff and ty version is cached or newest; ty is pre-1.0 and ty.toml enables many rules by name at error severity, so lint results can change or break on rule renames without a repository change and differ between hosts and CI.
- **Recommendation:** Pin ruff and ty versions in one place that both ./lint and checks.py read. Acceptance: no unpinned uvx ruff or uvx ty invocation remains.
- **Fix with:** single-source-of-truth
- **Effort:** S

### USR-132 · P3 · worktree-retire keeps lanes whose commits master carries as equal patches

- **Area:** Worktree lifecycle
- **Where:** worktree-retire integration check (ancestor-only)
- **Problem:** On 2026-11-21 in xsh, four completed lanes (lane/debloat-xsh, integrate, lane/lean-effects, integrate-xsh-147) were kept as "not integrated" although `git cherry master BRANCH` reports every commit as an equal patch already on master (each was rebased or cherry-picked before landing). The ancestor-only check cannot prove these, so their worktrees (about 1.7 GiB with ignored build caches) stay until someone hand-reviews them, and the cleanup rule forbids forcing them out. A `--dry-run` also stops at the ignored-files notice before the integration check, so it reports "review ignored files" for lanes it will then refuse.
- **Recommendation:** Accept a lane when every commit beyond the merge base has an equal patch id on the target (`git cherry` reports only `-`), keep the branch in that case (it is not an ancestor) and say so in the output. Run the integration check before the ignored-files notice so a dry run reports the decisive refusal. Acceptance: a fixture lane whose two commits were cherry-picked onto the target is retired with its branch kept; a lane with one unmatched commit is still refused; a dry run on an unintegrated lane with ignored files prints the integration refusal.
- **Fix with:** none
- **Effort:** S

### USR-134 · P3 · gpu-gate-ready counts an idle desktop's compositor as GPU contention

- **Area:** Dotfiles · gpu-gate-ready
- **Where:** dotfiles/base/.local/bin/gpu-gate-ready (check, the other-process GPU-time criterion)
- **Problem:** On the M5 Max with a normal desktop session, ghostty (16.8%) and WindowServer (8.7%) alone accumulate about 25% of a 3 s window in AGXDeviceUserClient accumulatedGPUTime while IOAccelerator device utilization reads 0%. The default 5% limit therefore reports contended for 30+ minutes on an otherwise idle host, and a TensorFold benchmark lane gave up on it. accumulatedGPUTime appears to count submission time that overlaps other work, so it overstates the load from tiny render jobs.
- **Recommendation:** Judge other-process GPU time against device utilization: count a process's share only when utilization is above a small floor, or use a per-process limit that discounts known compositor and terminal clients, and print which rule decided. Acceptance: on an idle desktop with only the terminal and WindowServer active, `gpu-gate-ready -1` exits 0, and it still exits 75 while another process runs a GPU benchmark.
- **Fix with:** none
- **Effort:** S

### USR-139 · P3 · Triage first-party Python type diagnostics

- **Area:** Types
- **Where:** ty.toml; tools/; src/; host/
- **Problem:** The recorded first-party ty diagnostics were not triaged; current error-level checks leave their causes and impact unclassified.
- **Recommendation:** Run the configured checker on first-party code, distinguish real type contract defects from false positives, and file or fix actionable findings.
- **Fix with:** typing-audit
- **Effort:** L

### USR-141 · P3 · Verify su-exec privilege transition behavior

- **Area:** Tests · privilege transitions
- **Where:** src/su-exec.c
- **Problem:** The utility changes supplementary groups, gid, uid and HOME before exec, but no test verifies these privileged runtime transitions.
- **Recommendation:** Exercise named and numeric identities, explicit groups, exec and failure paths in an isolated privileged environment.
- **Fix with:** none
- **Effort:** M

### USR-142 · P3 · Verify tailnet policy operations in an isolated environment

- **Area:** Tests · tailnet
- **Where:** tailscale/Makefile; tailscale/policy.json
- **Problem:** The policy check validates JSON syntax; fetch and apply behavior against the tailnet API is not covered by an isolated live test.
- **Recommendation:** Qualify fetch, conditional apply and error handling against a disposable tailnet with authorized credentials.
- **Fix with:** none
- **Effort:** M

### USR-143 · P3 · Qualify external GitHub and download integrations

- **Area:** Tests · external services
- **Where:** tools/close-stale-prs/tests/test_close_stale_prs.py; tools/pinact/tests/; tools/sync/test_installer.py
- **Problem:** Local fixtures and mocks do not establish GitHub branch operations, remote action metadata or live installer download behavior.
- **Recommendation:** Run bounded checks against disposable GitHub resources and authorized download endpoints, preserving destructive-operation safeguards.
- **Fix with:** none
- **Effort:** M

### USR-144 · P3 · Qualify live provider and usage integrations

- **Area:** Tests · providers
- **Where:** tools/decide/tests/test_decide.py; tools/usage/tests/test_usage.py; tools/pi-subagent-bridge/test/
- **Problem:** Fixture coverage does not establish live provider requests, account usage responses or bridge provider behavior.
- **Recommendation:** Exercise each supported integration with authorized accounts and bounded requests, distinguishing provider failures from fixture regressions.
- **Fix with:** none
- **Effort:** L

### USR-149 · P3 · standards hook is unverified against live Codex apply_patch events

- **Area:** Agent setup
- **Where:** tools/standards/standards.py edited_paths; dotfiles/base/.codex/config.toml PostToolUse standards hook
- **Problem:** The standards PostToolUse hook finds edited files from tool_input.file_path and from apply_patch "*** Add/Update File:" headers in any string field of tool_input. Tests feed a synthetic event with the patch in a command field; no live Codex PostToolUse event for apply_patch has been captured, so the field that carries the patch and the presence of session_id and cwd in Codex events are assumed from Claude Code's schema.
- **Recommendation:** Capture one real Codex PostToolUse event for apply_patch (for example with a temporary hook that writes stdin to .work/tmp), add it as a fixture in tools/standards/test_standards.py, and adjust edited_paths if the shape differs. Acceptance: the fixture test passes and a fresh Codex session editing a shell script receives the shell standard announcement once.
- **Fix with:** none
- **Effort:** S

### USR-150 · P3 · Install the owned ast-grep build on dev hosts

- **Area:** sync · owned tools
- **Where:** tools/sync/installer.py; laputa-systems/ast-grep releases
- **Problem:** stuff's `repomod deps snapshot` (make deps) now parses fleet shell with the owned ast-grep and refuses to run without ast-grep 0.51.3 on PATH or REPOMOD_AST_GREP. laputa-systems/ast-grep publishes static Linux musl and macOS builds (release-ece6c9546dd52b2644d217c66bf107c08b83b87f) and buildlib.tools can install it, but sync installs nothing for it, so a fresh host cannot refresh the dependency inventory.
- **Recommendation:** Install ast-grep from the pinned owned release in sync (through buildlib.tools once OT11 lands, or the installer's existing bare-archive path until then), with its version pinned to stuff's fleet/policy/command-baseline.toml `ast_grep_version`.
- **Fix with:** none
- **Effort:** S

### USR-153 · P3 · Sync installer and integration suites fail on Alpine main

- **Area:** Tests
- **Where:** tools/sync/test_installer.py; tools/sync/test_integration.py
- **Problem:** On an Alpine x86-64 host, main fails test_cli_list_and_single_tool_claims and test_python3_fallback_installs_uv_when_it_is_missing, errors in test_opencode_archive_shim_and_current and test_opencode_upgrades_legacy_install_without_redownload, and test_integration fails test_fleet_doctor_matches_real_probe_exit_codes because its fake repository lacks host/setup-linux. New sync changes cannot show a green suite.
- **Recommendation:** Root-cause each failure on the Alpine host and repair the fixtures or code; keep the assertions.
- **Fix with:** root-cause
- **Effort:** M

### USR-154 · P3 · Owned commands lack a standard terminal version response

- **Area:** Owned-tool CLI
- **Where:** `tools/decide/src/decide.py`; `tools/decide/tests/test_decide.py`; `tools/mdtool/src/mdtool.py`; `tools/mdtool/tests/mdtool-test.sh`; `tools/pinact/src/pinact/pinning.py`; `tools/pinact/test_pinact.py`; `tools/todo/src/todo.py`; `tools/todo/tests/test_todo.py`; `tools/usage/src/usage`; `tools/usage/tests/test_usage.py`; `26ff3aeb4af1`; https://github.com/joshuarli/usr/blob/d90ae42ca55055ff4a665b861168ac77ee87feb9/dotfiles/base/.agents/standards/design-cli.md#owned-tools
- **Problem:** The provenance-verified macOS installation exited 2 for `decide --version`, `mdtool --version`, `pinact --version`, `todo --version`, `usage --version` with stdout on a pseudoterminal. Confirm the supported version entry points and any existing short-flag meanings before making changes. Terminal version output is a support discovery path.
- **Recommendation:** Implement both `--version` and the `version` subcommand. Show the same maintainer footer once in both terminal responses. Preserve the existing redirected and structured version formats. Keep `-v` as an alias only where it already means version, and preserve verbose or other meanings elsewhere. Test both required forms on a PTY and under capture.
- **Fix with:** none
- **Effort:** M

### USR-157 · P3 · sync links fails on Muse lock files written into the dotfiles tree

- **Area:** sync · links
- **Where:** dotfiles/base/.config/muse; sync links
- **Problem:** Muse writes .settings.json.lock beside the resolved settings.json symlink target, so an untracked dotfiles/base/.config/muse/.settings.json.lock appears and sync links reports CONFLICT for ~/.config/muse/.settings.json.lock, which blocks every bridge goal (sh sync bridge failed on sentry 2026-11-29).
- **Recommendation:** Ignore editor and app lock files (.*.lock) under dotfiles layers in links, or keep Muse settings out of a symlinked file; add a test.
- **Fix with:** root-cause
- **Effort:** S

### USR-162 · P3 · sync hosts plan previews a behind host's old checkout as up to date

- **Area:** sync
- **Where:** tools/sync/fleet.py visit(): plan and doctor fetch but run sync plan at the host's current HEAD
- **Problem:** On 2026-11-30 `sync hosts plan --all` reported m1-max 19 behind and '✓ 52 up to date' and threadripper 17 behind and '✓ 25 up to date'. The preview ran the old checkout, so it showed none of the pending changes (the darwin docker link, the ctrs install, the agent-mail registration); the following `apply` then applied 41 tasks on m1-max and failed one. A reader sees a green fleet that is not current.
- **Recommendation:** When a host is behind, mark its sync cell as a preview of the old revision (or preview origin/main in a temporary worktree), and never print ✓ for a behind host.
- **Fix with:** fleet.py and test_fleet.py
- **Effort:** S

### USR-163 · P3 · sync apply reports every tool task as applied even when its installer changed nothing

- **Area:** sync
- **Where:** tools/sync/main.py tool:* tasks; sh sync apply and sync hosts apply summaries
- **Problem:** Repeated `sh sync apply` runs on a converged Mac report about 40 'applied' tool tasks (ctrs, gh, rg, ...) while the installer prints that each is current and `sync plan` shows them up to date. A real install cannot be told from a no-op in the per-host summary, which hides what a fleet apply actually changed.
- **Recommendation:** Have the installer report whether it changed the tool (state file or exit status) and label unchanged tool tasks current.
- **Fix with:** main.py tool task status
- **Effort:** S

### USR-171 · P3 · buildlib 0.10.0 release PR is unmerged and v0.10.0 is untagged

- **Area:** Sync · buildlib integration
- **Where:** docs/sync.md:167; https://github.com/laputa-systems/buildlib/pull/79
- **Problem:** usr pins the published buildlib 0.10.0 wheel (SHA-256 9265054b…), but buildlib PR 79, which bumps buildlib to 0.10.0 and pins that wheel in its own bootstrap, was not merged and v0.10.0 was not tagged. buildlib main still reports 0.9.0, and the docs/sync.md link to the v0.10.0 bootstrap docs is dead until the tag exists.
- **Recommendation:** Once PR 79 CI is green, merge it with a merge commit and push an annotated v0.10.0 tag on the merge commit, as for v0.8.0. Then retire the build/release-0.10.0 worktree in ~/repos/laputa-systems/buildlib/.work/wt.
- **Fix with:** none
- **Effort:** S

### USR-173 · P3 · The ownership fingerprint spools every header and file body to scratch before hashing

- **Area:** Sync, hashing
- **Where:** tools/sync/sync_ownership.xsh (spool file, header scratch file, two `copy_file` calls per entry, the `scratch` parameter)
- **Problem:** The XSH fingerprint writes each header and file body into a scratch spool and hashes the spool, so it writes scratch equal to the logical input; the Python predecessor updated one hash incrementally. Measured on a rewritten copy with XSH's `dev/performance/fingerprint.py` (2026-12-05, verification build): the spool wrote 157 MB of scratch for 150 MiB of payload, and on 2,400 files of 64 KiB took 0.77 s of CPU against 0.48 s for a streamed digest. XSH master now has `hash.digest_stream(chunks: Stream[Bytes], algorithm)` and `FsRoot.read_chunks(path)` (XSH `487ddec75`); neither is in the pinned runtime yet.
- **Recommendation:** After the pinned XSH carries both calls, replace the spool with a `stream` producer that yields each header and `yield @root.read_chunks(rel)?`, hashed by one `hash.digest_stream` call, and drop the spool, the header scratch file and the `scratch` parameter. A read failure partway through returns an error and no digest. Check the fingerprint against the independent fixture oracle on the metadata fixture and both payload shapes (one 150 MiB file; 2,400 files of 64 KiB).
- **Fix with:** none
- **Effort:** S

### USR-174 · P3 · A transient name-resolution failure fails a tool install in both executors

- **Area:** Sync · downloads
- **Where:** buildlib `locks.fetch_input` and `tools._fetch` (Python, one attempt per URL); buildlib `xsh/install.xsh` `fetch_release` and tools/sync/sync_fetch.xsh `download` (XSH `net.download`, one attempt)
- **Problem:** Neither executor retries a lookup or connect failure, so one EAI_AGAIN fails the tool (XSH: `buildlib install failed: failed to lookup address information: Try again`; Python: the `urlopen` error in the task detail). In an alpine:edge linux/arm64 container on the busy macOS host's engine (resolver 172.17.0.1), a sampler fetching the same GitHub release URL every few seconds during a qualification run saw, over 84 samples from 18:58 to 19:29 UTC on 2026-12-05, 5 XSH failures, 6 busybox `nslookup` failures and 5 `curl` resolution failures, mostly together in one window; two journey runs lost phases 2 and 7 to such windows. On lisa (real network, 240 attempts across the same five clients) and in a fresh container at 18:44 (560 attempts) nothing failed. The cause is the container's resolver under load, not either executor. After the engine's 21:15 UTC restart that day (an offline repair of a data disk with recorded ext4 errors), the same sampler in a fresh linux/arm64 alpine:edge container on the same resolver, running beside a full journey from 21:21 to 21:30 UTC, saw 0 failures in 90 samples for each of `nslookup`, `curl` and XSH, so the disk errors may account for the earlier windows.
- **Recommendation:** Decide whether sync should ride out short resolver outages. If so, give both executors the same small bounded retry for lookup and connect failures only, never after bytes reached a destination and never around a size or digest mismatch, with the same message; test it with a loopback fixture that fails the first attempt.
- **Fix with:** none
- **Effort:** S

### USR-178 · P3 · What a killed or failed tool install created stays unrecorded

- **Area:** Sync · ownership records (both executors)
- **Where:** tools/sync/installer.py:405 own_missing_dirs; tools/sync/main.py:195 apply_tool merges only `if leaf.changed`; tools/sync/sync_locked.xsh:242 missing_dirs; tools/sync/sync_tools.xsh:101 apply merges only `if effect.changed`
- **Problem:** An install records what it created only through the claims merged after it succeeds. A run killed or failed after creating `~/.local/share/<tool>` or its `releases` directory never records those `E` claims, and the next run finds the directories existing and does not claim them. A run killed after a finished activation but before its claims were published (the record write) leaves the tool current, so the next run reports no change and records nothing. Either way uninstall leaves what sync created. Recording the claims of any current, unrecorded install is not a fix: it adopts installs sync never performed, such as an existing devin or opencode, which the harness differentials in test_xsh_tools_harness_a.py reject. test_xsh_recovery.py proves the gap for bctl, ffmpeg and git (directories) and fd (the record write) under SIGKILL with either executor recovering; its `unclaimed` arguments list the claims.
- **Recommendation:** Record each claim as an intent before creating or activating the path, under the writer lease the run already holds, and prove it after activation; a later run then proves only intents sync recorded, and an `E` intent for an absent directory is harmless to uninstall. That needs the ownership path in `Installer` and in XSH's `Site` so `own_missing_dirs`, `missing_dirs` and the launcher writes can merge eagerly. Acceptance: drop the `unclaimed` arguments from test_xsh_recovery.py and it still passes, and the harness differentials still pass. USR-177 covers the parents a successful run creates.
- **Fix with:** durable-state
- **Effort:** M

### USR-181 · P3 · The XSH acquisition HTTPS loopback tests fail TLS on m1-max

- **Area:** Sync · XSH acquisition tests
- **Where:** tools/sync/test_xsh_acquire.py `HttpsLibraryFetchTests` (Loopback server) against XSH `net.download` at 4c98de932
- **Problem:** On m1-max (macOS arm64, LibreSSL 3.3.6, the laputa CPython whose `ssl` is rtls) every `HttpsLibraryFetchTests` case fails with `sync_library: TLS negotiation or certificate validation failed`, so the redirect, status, body-limit, stall and interruption cases there never reach the server's routes. The CA (CA:TRUE, keyCertSign) and leaf (IP SAN 127.0.0.1, serverAuth) verify with `openssl verify`, and the same tests pass on this Mac (OpenSSL 3 CLI) and in alpine:edge arm64. Not yet isolated: the rtls server handshake, the LibreSSL-built chain, or XSH's macOS trust path with SSL_CERT_FILE.
- **Recommendation:** Capture the handshake on m1-max (XSH against `openssl s_server` with the same chain, and Python's server against `curl --cacert`) to find which side refuses, fix the fixture or file the defect in its owner, and keep the tests running on m1-max.
- **Fix with:** none
- **Effort:** S

### USR-73 · P4 · The refactor-web-ui skill has only been applied to agentctl

- **Area:** Skills
- **Where:** dotfiles/base/.agents/skills/refactor-web-ui/SKILL.md; docs/roadmap.md (Later)
- **Problem:** The skill was exercised and sharpened on one product only. Its rules have not been tested against a dashboard (stats), a developer tool with canvas rendering (stuff), or a reading/research product (discover), so overfit rules cannot yet be told apart from transferable ones.
- **Recommendation:** On separate requests, apply the skill to stats (with refactor-dashboard-ui owning metrics and trends), stuff (keep canvas rendering and its performance invariants), and discover (evidence and provenance hierarchy, mobile reading). Follow the roadmap's Later entry, and after the second product delete or move rules that turned out to be agentctl-specific.
- **Fix with:** none
- **Effort:** L

### USR-74 · P4 · Designed UIs lack the required make preview and shared golden dataset

- **Area:** Skills
- **Where:** refactor-web-ui skill: Preview and goldens; repos discover, niceforge, laputa-ui-dashboard, stats
- **Problem:** refactor-web-ui now requires every designed UI to ship `make preview` on one canonical mock dataset that its integration goldens also use. On 2026-11-15 discover, niceforge and laputa-ui-dashboard have no `make preview`; stats has one, but whether its preview data is the same dataset its tests use is unverified. agentctl conforms; stuff gains it in its redesign.
- **Recommendation:** Per repo, on its own request: extract the fixture its browser tests seed into one dataset module, serve it with `make preview`, and add a semantic golden over the same dataset. For stats, check that preview and tests share one dataset before changing anything.
- **Fix with:** none
- **Effort:** M

### USR-90 · P4 · Muse and Devin Pi routes have no FX-side replacement design

- **Area:** Delegation
- **Where:** tools/pi-subagent-bridge/src/tier-policy.ts (MUSE_TIER_MODELS, DEVIN_TIER_MODELS); docs/roadmap.md (Campaign: Runtime-independent worker bridge and FX) (Phase 5 routes parked)
- **Problem:** Muse speaks MSP and serves its own ACP, and Devin needs its own CLI auth, so neither is an FX provider configuration; retiring Pi or pi-build would drop these worker routes and the final fallback rung of every root plan.
- **Recommendation:** Decide in an RFC whether to add native ACP executors for muse acp and Devin reusing the FX ACP supervisor, or keep Pi for these routes permanently; Pi stays until then.
- **Fix with:** architect
- **Effort:** L

### USR-91 · P4 · FX worker budgets remain at experiment caps of 15 minutes and 20 steps

- **Area:** Delegation
- **Where:** tools/pi-subagent-bridge/src/fx.ts (FX_PILOT_MAX_STEPS, wallMs cap 900000)
- **Problem:** Pi workers get a four-hour deadline while FX is capped at 15 minutes and 20 model steps, so FX cannot run the same long tasks; raising the caps needs an approved production budget and long-run evidence.
- **Recommendation:** If FX is promoted, choose production wall and step budgets, make the cap an admitted policy value rather than a constant, and qualify a long real task under it.
- **Fix with:** none
- **Effort:** S

### USR-92 · P4 · Retiring pi-build would still leave the pinned Pi runtime without a producer

- **Area:** Sync
- **Where:** tools/pi/runtime.pin.json; docs/roadmap.md (Campaign: Pi build); docs/pi.md
- **Problem:** pi-build is the only pinned producer of the Pi 1.5.0 CLI, SDK and pi-subagents closure. USR-160 removed the agent-intercom companions from usr's consumption and schedules their removal from the pi-build release, so the remaining dependency is the runtime archive itself: dropping pi-build after an FX migration would leave the optional Pi route and its bridge dependency without a verified release source.
- **Recommendation:** Before any pi-build retirement, move runtime packaging, provenance and pinning to another pinned release source, and verify sh sync tools pi installs and the bridge links to that closure unchanged.
- **Fix with:** none
- **Effort:** M

### USR-93 · P4 · Pi-lane and FX workers lack the planned pinned research tools (pi-web-access MCP)

- **Area:** Delegation
- **Where:** docs/roadmap.md (Campaign: Runtime-independent worker bridge and FX) (Phase 3 parked, grant shape); docs/verification/fx-subagent-parity-audit-2026-11-19.md (tool inventory); tools/pi-subagent-bridge/src/tier-policy.ts (TIER_TOOLS); tools/pi-subagent-bridge/src/fx-acp-supervisor.ts (mcp_servers); dotfiles/base/.pi/agent/settings.json (defaultExtensions)
- **Problem:** Scoped workers have no managed web tools on either lane: TIER_TOOLS grants only local discovery, coding and subagent tools, Pi child defaults carry no web extension, and FX built-ins are ungated by permissions. Phase 3 needs pi-web-access 0.48.0 in a pinned closure plus separate search credentials; the npm tarball gitHead 896d75be differs from the campaign record 438e58be, and nothing packages it yet. It is an addition, not parity.
- **Recommendation:** If wanted, package pi-web-access through a pinned release, re-verify its source revision, grant it per-tool to approved roles through the typed tool allowlist and Pi child extensions on Pi lanes and through a scoped ACP mcp_servers entry on FX lanes, and prove search, fetch, citation and restart offline before any live check.
- **Fix with:** none
- **Effort:** L

### USR-112 · P4 · Bridge fallback notices name OpenCode Go for Devin fallbacks

- **Area:** pi-subagent-bridge · notices
- **Where:** tools/pi-subagent-bridge/src/inspect.ts:144, 285
- **Problem:** continuedOn and the inherited Pi notice choose between Muse and OpenCode Go only, but devin/swe-2.1 is a production fallback for scout, mechanic and worker, so a Devin fallback tells the parent the wrong provider. Proven by code trace.
- **Recommendation:** Derive provider labels from the policy's provider table. Acceptance: a Devin fallback notice names Devin.
- **Fix with:** single-source-of-truth
- **Effort:** S

### USR-113 · P4 · Pi path still runs through an OpenCode-shaped port

- **Area:** pi-subagent-bridge · maintainability
- **Where:** tools/pi-subagent-bridge/src/bridge.ts (OpenCodePort, unbox, DEFAULT_MODEL, USR_PI_SUBAGENT_MODEL); src/pi-port.ts; src/pi-adapter.ts:6
- **Problem:** pi-port.ts emulates OpenCode's create, prompt, get, active, inbox and messages API, and ownership relies on a usr-worker title prefix; selectedModel, DEFAULT_MODEL and USR_PI_SUBAGENT_MODEL are used only as a default parameter that pi-adapter.ts:6 always overrides (rg finds them only in bridge.ts and its test). Every Pi change passes through this translation layer.
- **Recommendation:** Replace it with a direct Pi adapter interface and delete the OpenCode-shaped surface. Acceptance: no OpenCodePort references remain and the Pi fixtures pass.
- **Fix with:** dead-code-archaeology
- **Effort:** M

### USR-123 · P4 · make test silently skips the no-npm sync bridge case in a dev checkout

- **Area:** Tests · verification
- **Where:** Makefile:38; tools/pi/test_sync_bridge_offline.py:45; docs/development.md:175
- **Problem:** The test skips itself whenever tools/pi-subagent-bridge/node_modules exists, which it does in the owner's checkout (a symlink into the Pi runtime), so make test reports OK (skipped=1) locally without exercising the fresh-home and second-sync no-npm case; only .github/workflows/pi-offline-verify.yml:44 runs it.
- **Recommendation:** Run it in a temporary clone from make test, or print that it was skipped and why. Acceptance: local make test output names the skip or exercises the case.
- **Fix with:** none
- **Effort:** S

### USR-124 · P4 · Doctor mislabels the bridge and its Codex check only greps the config

- **Area:** Dotfiles · doctor and Codex config
- **Where:** dotfiles/doctor:81, 88, 109; dotfiles/base/.codex/config.toml:392
- **Problem:** doctor reports Claude/Codex/Pi DeepSeek bridge is configured for pi-subagent-bridge, which is not DeepSeek-specific; the Codex check greps for the section header in the repo's own linked file, so it passes when the bridge launcher is missing. The shared base layer enables node_repl with a hard-coded /Applications/ChatGPT.app path, unproven to fail on Linux.
- **Recommendation:** Correct the labels, have the Codex check verify that pi-subagent-bridge resolves, and move node_repl to the darwin layer. Acceptance: doctor fails when the bridge launcher is absent.
- **Fix with:** none
- **Effort:** S

### USR-125 · P4 · check-parallel is a second full runner with different coverage

- **Area:** Tests · tier shape
- **Where:** tools/sync/main.py:455; docs/development.md:5
- **Problem:** sh sync check-parallel runs pytest over tools, dotfiles and host/macos through uvx with a pinned plugin and Python 3.15; it covers Python only but picks up suites the registry omits, and no Makefile target or CI job uses it, so the repository has two disagreeing definitions of the full suite. Unproven: not run.
- **Recommendation:** Decide whether check-parallel becomes the documented full tier or is removed once the registry covers every suite. Acceptance: one documented full-suite entrypoint.
- **Fix with:** simplify
- **Effort:** S

### USR-126 · P4 · sync links --json mixes LINK lines into its JSON output

- **Area:** Sync · CLI output
- **Where:** tools/sync/main.py (links --json)
- **Problem:** sh sync links --json prints LINK: progress lines on stdout before the JSON object, so stdout is not one JSON document; tools/bench/bench.py reads only the last line to work around it.
- **Recommendation:** Send progress lines to stderr, or suppress them under --json. Acceptance: stdout of sh sync links --json into a scratch TARGET parses as one JSON value.
- **Fix with:** design-cli
- **Effort:** S

### USR-140 · P4 · Triage remaining dead-code scanner findings

- **Area:** Maintainability
- **Where:** tools/; src/; host/
- **Problem:** The Vulture findings were not individually triaged, so unused owned code may remain alongside legitimate framework callbacks and dynamic consumers.
- **Recommendation:** Recheck current findings and trace consumers before removing confirmed dead code; retain dynamic entry points.
- **Fix with:** dead-code-archaeology
- **Effort:** L

### USR-146 · P4 · Measure test coverage and repeatability

- **Area:** Tests · assessment
- **Where:** Makefile; tools/sync/checks.py
- **Problem:** The prior inventory did not measure branch coverage or establish a repeat-run flake baseline, leaving blind spots and intermittent failures uncharacterized.
- **Recommendation:** Measure branch coverage for the relevant behavior suites and repeat them under stable conditions; investigate actionable gaps or flakes.
- **Fix with:** test-audit
- **Effort:** L

### USR-147 · P4 · Verify macOS setup mutations on a disposable host

- **Area:** Tests · macOS setup
- **Where:** host/macos/sync-test.py; host/macos/macos-test.py; host/macos/lean-test.py
- **Problem:** Fixture tests mock preference writes and host commands, so actual macOS setup mutations and recovery are not established by them.
- **Recommendation:** Exercise the supported setup and preference changes on a disposable macOS host and verify their resulting state and recovery.
- **Fix with:** none
- **Effort:** M

### USR-179 · P4 · sync plan creates ~/.local/bin and ~/.local/state/dl

- **Area:** Sync · plan and doctor
- **Where:** docs/sync.md:552; tools/sync/installer.py:283 Installer.__init__ (main.py:142 builds one per probe); tools/sync/sync_tools.xsh:33 probe
- **Problem:** docs/sync.md says plans and doctor remain read-only, but `sh sync plan` on an empty home leaves `~/.local/bin` and `~/.local/state/dl` behind with either executor; test_xsh_recovery.py has to run `plan` in its reference homes so they compare equal.
- **Recommendation:** Make the tool probes treat a missing directory as an absent install instead of creating it, in both executors, or document the directories as plan's only writes. Acceptance: `sh sync plan` on an empty home leaves it empty. Related: USR-177, since a directory `plan` created is never claimed by a later `tools`.
- **Fix with:** none
- **Effort:** S

### USR-182 · P4 · ruff B023 in the Player archive differential fails ./lint

- **Area:** Sync · XSH differential tests
- **Where:** tools/sync/test_xsh_tools_archive.py: the dated-declaration loop at the end of the Player tests (closures over `dated` and `prepare`)
- **Problem:** uvx ruff check reports three B023 errors (function definitions that do not bind loop variables `dated` and `prepare`), so ./lint fails on origin/main 781377e9. ty also reports pre-existing diagnostics in the same file (build() argument types, a None subscript).
- **Recommendation:** Bind the loop variables as default arguments in the nested functions and narrow build()'s members type to what callers pass. Acceptance: uvx ruff check and uvx ty check report nothing for the file.
- **Fix with:** gardening
- **Effort:** S

