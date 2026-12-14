Prefix: USR
Next: 217

### USR-215 · P3 · agent-run accept follow-ups from the #138 re-review

- **Area:** agent-run accept
- **Where:** tools/agent-run/src/accept.xsh (GH_VIEW_FIELDS, PR repository read, merge failure re-read, origin_slug, exact ls-remote match); tools/agent-run/tests/test.xsh
- **Problem:** `accept` reads `baseRepository` from `gh pr view`, but real `gh` rejects that field, so production always falls back to the `--pr` repository and the base-repository test only exercises the fake `gh`. After a failed merge, accept re-reads the PR but cannot tell auto-merge or a merge queue from other failures (exit 1 either way), and rerunning accept on a queued PR that has since merged exits 3 because the PR must be open. `origin_slug` compares owner and repository but not host. The exact `ls-remote` ref match has no test.
- **Recommendation:** Drop the `baseRepository` read and test the real fallback; query `autoMergeRequest` and the merge queue state and give a pending merge its own exit code; let a rerun close out a PR that merged at the checked head; compare host in `origin_slug`; add a test where `ls-remote` returns a prefix-matching ref.
- **Fix with:** worker
- **Effort:** M

### USR-216 · P3 · cpu-slot run stops interactive children

- **Area:** cpu-slot
- **Where:** tools/cpu-slot/main.xsh (child spawn, process group handling near 330-362)
- **Problem:** `cpu-slot run` starts its child in a new process group and never makes it the terminal's foreground group. On threadripper on 2026-12-14, `flock ... cpu-slot run --cpus 8 -- sh -c 'make asterinas-boot'` in a tmux pane left `make`, `viability.sh` and Firecracker stopped in `do_signal_stop` (`T`) as soon as Firecracker read `</dev/tty`. `taskset` in place of `cpu-slot` booted the guest and accepted input. (A separate cause in the same session, `ish -c` keeping the foreground group, is joshuarli/ish#87.)
- **Recommendation:** When stdin is a terminal, hand the child's process group the terminal with `tcsetpgrp` and restore it on exit, or keep the child in the caller's group and signal it by pid. Acceptance: `cpu-slot run --cpus 2 -- bash -ic 'read x; echo $x'` in a real pty reads a line, and the group-kill cleanup tests still pass.
- **Fix with:** mechanic
- **Effort:** S

### USR-127 · P2 · Live Codex bridge workers die silently on this Mac

- **Area:** pi-subagent-bridge · test isolation
- **Where:** tools/pi-subagent-bridge/test/ (npm test); test/codex.test.ts:126-132; test/command.test.ts:195-269
- **Problem:** On 2026-11-20 on this Mac, Codex bridge workers started after about 18:02 local exited mid-run with no turn.completed, turn.failed or error event and stderr only Reading additional input from stdin; the bridge reported interrupted with no fallback. Affected: usrw_de2f41eb, usrw_ae450e43, usrw_b0273670, usrw_593cd847 and usrw_47289e45 in another checkout, and usrw_ff4bc30e and usrw_32520f9d here. The first deaths overlapped a bridge test run (pid 25124), but usrw_47289e45 died at about 02:08:50Z after 21 completed items with no node --test process running, no jetsam or memorystatus log entries, 71% free memory and 686 of 8000 user processes. Workers started before 18:02 ran for an hour. The cause is unestablished: candidates include a test or tool signalling a process group it did not create, an external reaper, and Codex CLI itself exiting.
- **Recommendation:** Reproduce with a long Codex worker while recording the exit status and signal of the codex process (for example by having the bridge launcher record wait status) and process accounting around the exit, then fix the killer or, if Codex exits on its own, classify a silent exit before edits as a provider failure eligible for fallback. Acceptance: a recorded death names its signal or exit status, and a regression check keeps an unrelated detached worker process group alive across the full bridge test suite.
- **Fix with:** root-cause
- **Effort:** M

### USR-155 · P2 · aarch64 VM journey cannot log in on tty1 because QEMU sendkey input never arrives

- **Area:** Alpine VM test
- **Where:** host/alpine/tests/vm.sh (type_tty1, graphical session stage)
- **Problem:** On an Apple Silicon host (hvf, -M virt, virtio-gpu-pci, qemu-xhci, usb-kbd), sh host/alpine/tests/vm.sh at 26ff3aeb passes install, rerun and home verify desktop (65 up to date) but fails the graphical session: tty1 shows login:, type_tty1 josh sends monitor sendkey events, and 90 s later tty1 still runs /sbin/getty with no /bin/login, so the Password: prompt never appears and dwl and ghostty-custom never start. Keyboard events from the QEMU monitor do not reach the aarch64 console. The x86_64 path (KVM, PS/2) has not been rerun since GHO-1 in joshuarli/ghostty was fixed.
- **Recommendation:** Reproduce by booting the aarch64 VM, then sending monitor sendkey a and reading /dev/vcs1. Find why usb-kbd events are not delivered to tty1 (for example a missing usbhid or xhci module in the stable initramfs or kernel, or the console being on another device), make type_tty1 work on aarch64, and fail fast with the tty1 contents when the echoed username does not appear. Then rerun VM_ARCH=x86_64 sh host/alpine/tests/vm.sh on a KVM host to complete GHO-1's x86_64 acceptance.
- **Fix with:** none
- **Effort:** M

### USR-175 · P2 · A corrupted installed tool payload is reported current and never repaired

- **Area:** Sync · tools and doctor
- **Where:** tools/sync/sync_locked.xsh; tools/sync/sync_doctor.xsh; buildlib xsh/tool_install.xsh
- **Problem:** Both executors treat an existing program directory in buildlib's cache as installed without rehashing it. After a byte flip or truncation of `~/.local/share/buildlib/cache/rg/<digest>/rg`, `sync tools rg` reports `rg … is current` with exit 0, offline and online, the launcher keeps resolving to the corrupt bytes, and nothing repairs them. The XS-5 journey (tools/sync/xsh-qualify, phase 5a) reproduces it for rg, fd, jaq and ctrs on macOS arm64, Alpine x86-64 and Alpine arm64, with identical Python and XSH outcomes. Rehashing every installed tree on every run is not an acceptable cost, so this is an accepted limit for the XSH campaign, not a cutover blocker.
- **Recommendation:** Once buildlib has a verify and repair mode for an installed cache entry (BLIB-12), have sync doctor report entries that fail it and repair them on request. Acceptance: the journey's phase 5a corruption is reported and repaired, and phase 5a passes.
- **Fix with:** durable-state
- **Effort:** M

### USR-176 · P2 · SIGKILL during `sync tools` leaks staging that no later run reclaims

- **Area:** Sync · tools
- **Where:** buildlib tools.install (`tempfile.mkdtemp(dir=cache)`) and xsh/tool_install.xsh (`fs.tempdir_in`); the ctrs archive installer's `~/.local/share/ctrs/.tmpXXXX` staging; launcher writes in `~/.local/bin/.NAME.XXXX.tmp`
- **Problem:** Killing a `tools` run while it stages leaves `~/.local/share/buildlib/cache/<tool>/.tmpXXXX` (XSH) or `tmpXXXX` (Python) directories, holding partial archives and extracted trees. Depending on where the kill lands, it also leaves ctrs' staging with its 1 TiB sparse `data.img` and a launcher temporary. The rerun converges but never removes them. Reproduction: the XS-5 journey's phase 6, or in a scratch home run `sh sync tools rg fd jaq`, SIGKILL the run and its children once `find ~/.local -name '.tmp*'` prints, then rerun and list the cache. Reproduced on macOS arm64, Alpine x86-64 and Alpine arm64.
- **Recommendation:** Reclaim stale staging under the writer lease at the start of the next XSH run: buildlib's cache staging (BLIB-13) and sync's installer staging. The next install already removes stale stages for a launcher, current link or single-binary release tool, and ffmpeg prunes its .ffmpeg.* stages. Acceptance: journey phase 6 passes with no staging left after the rerun.
- **Fix with:** durable-state
- **Effort:** M

### USR-183 · P2 · Live XSH qualification covers only links and four tools, not apply, bridge or the default tool set

- **Area:** Sync · XSH qualification
- **Where:** tools/sync/xsh-qualify (runs list, layers, launchers, plan, doctor, links and `tools rg fd jaq ctrs`); tools/sync/test_xsh_tools_journey.xsh (live, locked tools only)
- **Problem:** The XS-5 journey runs `list`, `layers`, `launchers`, `plan`, `doctor`, `links` and `tools` for `XSH_QUALIFY_TOOLS` (default rg fd jaq ctrs) against the live network. `apply`, `bridge`, `uninstall`, `hosts` and the rest of each platform's default tools (the npm tools, harness CLIs, Pi, archive bundles, macOS apps) run under the XSH executor only in offline differentials against fixture releases. No XSH run has installed them from their real releases, and no XSH `apply` has run real Homebrew or Alpine host setup. Since the 2026-12-12 flip, every host's `sh sync` runs exactly that path.
- **Recommendation:** Run sh sync apply, bridge, and uninstall on a disposable host per platform with the pinned runtime. Capture the home and ownership record and verify the declared tool inventory, registrations, and removal. Acceptance: dated evidence of an XSH apply of every default tool on macOS arm64, Linux x86-64 musl and Linux arm64 musl, followed by a clean XSH uninstall.
- **Fix with:** none
- **Effort:** M

### USR-197 · P2 · Pi offline CI workflow runs the deleted tools/sync/test_installer.py

- **Area:** CI · Pi offline workflow
- **Where:** .github/workflows (Verify Pi offline setup and bridge, Offline Pi package and sync acceptance step)
- **Problem:** The workflow step runs sh bootstrap/buildlib-run -- -P -s tools/sync/test_installer.py, which was deleted with the Python sync executor, so every push to main fails it at once with "can't open file ... test_installer.py" (runs on d7ca8257, c155c033 and da4ccf95 on 2026-12-13). Nothing after that line runs, so the Pi offline, bridge and worker acceptance in that job has not run in CI since.
- **Recommendation:** Replace the step with the XSH installer suites that cover the agent-browser installer, or remove it, then run gh actions-lock. Acceptance: the workflow passes on main and still runs the Pi offline, sync bridge and worker acceptance steps.
- **Fix with:** root-cause
- **Effort:** S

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

### USR-120 · P3 · Installed runtime generations accumulate with no retention

- **Area:** Sync · operability
- **Where:** tools/sync XSH installers for zig, node-build, codex, agent-desktop, player and ghostty; tools/sync/sync_locked.xsh (retain); docs/sync.md
- **Problem:** Only some versioned installers prune old releases. sync_locked.retain now keeps the selected tree plus one previous for the locked buildlib payloads (python3, git), Pi, ssh, oxish, pnpm and agent-browser, and Node keeps only the selected release; bctl and ffmpeg already pruned. zig, node-build, codex, agent-desktop, player and ghostty still accumulate every installed release, and trees from older syncs are reclaimed only on that tool's next install.
- **Recommendation:** Apply sync_locked.retain in each remaining versioned installer. Acceptance: after two upgrades each remaining tool's releases directory holds at most two trees, with a test per installer.
- **Fix with:** single-source-of-truth
- **Effort:** S

### USR-134 · P3 · gpu-gate-ready counts an idle desktop's compositor as GPU contention

- **Area:** Dotfiles · gpu-gate-ready
- **Where:** dotfiles/base/.local/bin/gpu-gate-ready (check, the other-process GPU-time criterion)
- **Problem:** On the M5 Max with a normal desktop session, ghostty (16.8%) and WindowServer (8.7%) alone accumulate about 25% of a 3 s window in AGXDeviceUserClient accumulatedGPUTime while IOAccelerator device utilization reads 0%. The default 5% limit therefore reports contended for 30+ minutes on an otherwise idle host, and a TensorFold benchmark lane gave up on it. accumulatedGPUTime appears to count submission time that overlaps other work, so it overstates the load from tiny render jobs.
- **Recommendation:** Judge other-process GPU time against device utilization: count a process's share only when utilization is above a small floor, or use a per-process limit that discounts known compositor and terminal clients, and print which rule decided. Acceptance: on an idle desktop with only the terminal and WindowServer active, `gpu-gate-ready -1` exits 0, and it still exits 75 while another process runs a GPU benchmark.
- **Fix with:** none
- **Effort:** S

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
- **Where:** tools/close-stale-prs/tests/test_close_stale_prs.py; tools/sync/test_installer.py
- **Problem:** Local fixtures and mocks do not establish GitHub branch operations, remote action metadata or live installer download behavior.
- **Recommendation:** Run bounded checks against disposable GitHub resources and authorized download endpoints, preserving destructive-operation safeguards.
- **Fix with:** none
- **Effort:** M

### USR-144 · P3 · Qualify live provider and usage integrations

- **Area:** Tests · providers
- **Where:** tools/decide/tests/test.xsh; tools/usage/tests/test_usage.py; tools/pi-subagent-bridge/test/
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

### USR-153 · P3 · Sync installer and integration suites fail on Alpine main

- **Area:** Tests
- **Where:** tools/sync/test_installer.py; tools/sync/test_integration.py
- **Problem:** On an Alpine x86-64 host, main fails test_cli_list_and_single_tool_claims and test_python3_fallback_installs_uv_when_it_is_missing, errors in test_opencode_archive_shim_and_current and test_opencode_upgrades_legacy_install_without_redownload, and test_integration fails test_fleet_doctor_matches_real_probe_exit_codes because its fake repository lacks host/setup-linux. New sync changes cannot show a green suite.
- **Recommendation:** Root-cause each failure on the Alpine host and repair the fixtures or code; keep the assertions.
- **Fix with:** root-cause
- **Effort:** M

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

### USR-185 · P3 · Move repeated skill shell procedures into owned XSH commands

- **Area:** Skills · tooling
- **Where:** dotfiles/base/.agents/skills/green/SKILL.md:49 (review-thread reply and resolve), bug-report (PR watch), status (repo status), vacation/SKILL.md:45 (archive branch)
- **Problem:** The 2026-12-12 jstack audit found agents re-typing multi-step gh GraphQL and git plumbing from these skills, and getting IDs, quoting or ordering wrong. No XSH command ships in ~/.local/bin yet, so there is no launcher convention for a user-facing XSH tool.
- **Recommendation:** First decide how a user-facing XSH command is launched from dotfiles/*/.local/bin (a POSIX sh entry over bootstrap/xsh-run, as tools/python-allowlist/check.sh does). Then add four commands: gh-thread reply/resolve/react, pr-watch, repo-status and archive-branch. Cut each skill to the judgment its command cannot make. Acceptance: each skill names its command, and a fixture test drives each command against a fake gh or a scratch repository.
- **Fix with:** none
- **Effort:** M

### USR-191 · P3 · XSH sync children inherit TS_AUTHKEY and other caller secrets

- **Area:** Sync · secrets
- **Where:** tools/sync/*.xsh child spawns (process.command_argv with an env map overlays the inherited environment); host/alpine/prov_sys.xsh child environment scrubbing
- **Problem:** A child spawned with process.command_argv(..., env: {PATH: ...}) overlays the inherited environment instead of replacing it. A scratch probe with the cached XSH runtime and TS_AUTHKEY=SECRETKEY exported showed the key in the child env output, so a manual sh sync tools hands provisioning secrets to npm and vendor installers. USR-102 strips it only for provisioner-started runs.
- **Recommendation:** Drop a fixed set of provisioning secrets (TS_AUTHKEY, GH_TOKEN) from every sync child environment in one place. Acceptance: a fixture that exports TS_AUTHKEY and runs a tool install records no TS_AUTHKEY in the installer child environment.
- **Fix with:** isolate-effects
- **Effort:** S

### USR-192 · P3 · setup.sh passes TS_AUTHKEY as an env argument visible in ps

- **Area:** Alpine provisioner · secrets
- **Where:** host/setup.sh setup_alpine (as_root env NAME=VALUE ... sh install.sh)
- **Problem:** setup_alpine still runs as_root env "TS_AUTHKEY=..." under doas, sudo or root, so the reusable auth key is on the argv of env and visible to other local users through ps while install.sh runs. USR-102 removed it only from provisioner children and the tailscale argv.
- **Recommendation:** Carry the key to install.sh through a mode 0600 file or stdin instead of argv. Acceptance: host/setup-test.sh records the as_root argv and asserts it carries no key.
- **Fix with:** isolate-effects
- **Effort:** S

### USR-200 · P3 · test_xsh_tools_node has no stray-home refusal case

- **Area:** Tests · sync node
- **Where:** tools/sync/test_xsh_tools_node.xsh (agent_browser_refusal_rows)
- **Problem:** The Python test defined a nested case home_stray() that was missing from the cases tuple it belonged to, so it never ran; the XSH port keeps the cases that ran and has no stray-home row, so that coverage is still missing.
- **Recommendation:** Add a row that makes the native home an empty directory and records its refusal, or confirm the behaviour is covered elsewhere. Acceptance: the case runs and passes, or a cited test covers the same behaviour.
- **Fix with:** root-cause
- **Effort:** S

### USR-206 · P3 · node-build, uv and several app installers still follow the newest release

- **Area:** Sync · installers and release trust
- **Where:** tools/sync/sync_bundles.xsh (node-build, uv); bctl, ghostty, fx, agent-desktop and player installers; tools/sync/tools.lock.json (unused node entry)
- **Problem:** USR-114 pinned ssh, oxish and ffmpeg in tools/sync/build.pin.json, but node-build and uv still install the newest of five tags and bctl, ghostty, fx, agent-desktop and player follow a releases feed or latest with no pin or hold. tools.lock.json carries a node entry no installer reads.
- **Recommendation:** Extend build.pin.json (or the lock) to these tools, and drop the unused lock entry. Acceptance: each tool installs its pinned digest and a test shows a newer release is ignored.
- **Fix with:** single-source-of-truth
- **Effort:** M

### USR-213 · P3 · agent-run's run-directory lock can be taken twice, never reclaimed, or abandoned while live

- **Area:** agent-run · Claude lanes
- **Where:** tools/agent-run/src/runner.xsh:67-90 (lock_run, unlock_run); tools/agent-run/src/claude.xsh:279-284,385-407; tools/agent-run/tests/test.xsh:1263
- **Problem:** The independent review of PR #137 (merge 3c421d1d) found four non-blocking gaps. (1) Two waiters that both find the holder dead each delete the lock and take it, so a crashed `resume` followed by two concurrent waiters can still auto-resume twice. (2) A crash between `mkdir` and writing the pid, or between the two removals in `unlock_run`, leaves a lock with no pid that is never reclaimed. (3) A remote `resume` can hold the lock for about 195 s (five 30 s ssh calls plus slot wait) while `wait`/`status` give up at 120 s and suggest deleting a live lock. (4) The real-tmux resume test asserts turn 2 retakes slot 1, which holds only under the fake `flock`: real util-linux `flock` passes the lock descriptor to the background `sleep`, so turn 2 takes slot 2, as docs/agent-run.md itself says.
- **Recommendation:** Reclaim a stale lock by renaming it to a unique name and rechecking the pid after `mkdir`; treat a pid-less lock older than a short grace period as stale; make the wait bound exceed the longest hold. Run the real-tmux resume test with real `flock` on Linux and assert the documented slot. Acceptance: a test with two concurrent waiters over a dead holder resumes once, and the resume test passes with real `flock` on Threadripper.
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

### USR-125 · P4 · check-parallel is a second full runner with different coverage

- **Area:** Tests · tier shape
- **Where:** sync (check-parallel); docs/development.md
- **Problem:** sh sync check-parallel runs pytest over tools, dotfiles and host/macos through uvx with a pinned plugin and Python 3.15; it covers Python only but picks up suites the registry omits, and no Makefile target or CI job uses it, so the repository has two disagreeing definitions of the full suite. Unproven: not run.
- **Recommendation:** Decide whether check-parallel becomes the documented full tier or is removed once the registry covers every suite. Acceptance: one documented full-suite entrypoint.
- **Fix with:** simplify
- **Effort:** S

### USR-147 · P4 · Verify macOS setup mutations on a disposable host

- **Area:** Tests · macOS setup
- **Where:** host/macos/sync-test.xsh; host/macos/macos-test.xsh; host/macos/lean-test.xsh
- **Problem:** Fixture tests mock preference writes and host commands, so actual macOS setup mutations and recovery are not established by them.
- **Recommendation:** Exercise the supported setup and preference changes on a disposable macOS host and verify their resulting state and recovery.
- **Fix with:** none
- **Effort:** M

### USR-193 · P4 · setup-kache reads the toolchain pin from whatever directory sync runs in

- **Area:** Dotfiles · setup-kache
- **Where:** dotfiles/base/.local/bin/setup-kache (rust-toolchain.toml lookup from $PWD); tools/sync/sync_host.xsh kache_apply
- **Problem:** USR-136 made setup-kache verify under the nearest rust-toolchain.toml at or above $PWD. When sync runs it, $PWD is wherever sync was started, so the verified channel depends on the caller directory rather than on any declared target.
- **Recommendation:** Have kache_apply run setup-kache from a fixed directory or pass --nightly explicitly. Acceptance: a sync_host fixture started inside a checkout pinning another nightly still verifies under the default.
- **Fix with:** isolate-effects
- **Effort:** S

### USR-194 · P4 · Codex node_repl MCP entry sits in the shared base layer with macOS paths

- **Area:** Dotfiles · Codex config
- **Where:** dotfiles/base/.codex/config.toml (node_repl); docs/harness-lean.md
- **Problem:** node_repl is configured in the base-layer Codex config with hard-coded /Users/josh paths in its env, so Linux hosts get a broken MCP entry. Codex reads a single config.toml, so a darwin-layer copy would collide with the base link. USR-124 left this part undone.
- **Recommendation:** Decide how platform-specific Codex config is produced (a generated per-platform block or a layer-merge feature), then move node_repl to darwin and derive its paths from HOME. Acceptance: a Linux scratch-home links a Codex config with no node_repl entry.
- **Fix with:** single-source-of-truth
- **Effort:** S

### USR-195 · P4 · sync apply --json still prints LINK lines before its JSON

- **Area:** Sync · CLI output
- **Where:** tools/sync/sync.xsh (apply --json)
- **Problem:** USR-126 moved LINK progress to stderr for links --json only. apply --json still prints LINK lines on stdout ahead of the JSON document, and tools/bench/workload.xsh still keeps its last_json workaround and tolerates .local/state/dl through PLAN_STATE_DIRS, which USR-179 made unnecessary; docs/development.md still says plan creates that directory.
- **Recommendation:** Send progress to stderr under apply --json, then drop the bench workarounds and the stale development.md sentence. Acceptance: stdout of sh sync apply --json into a scratch home parses as one JSON value and bench runs without last_json.
- **Fix with:** root-cause
- **Effort:** S

### USR-196 · P4 · mold installer always reports changed, so tool:mold stays applied on repeat runs

- **Area:** Sync · tools
- **Where:** tools/sync mold installer effect
- **Problem:** After USR-163 an unchanged tool task reports current, but the mold installer returns changed: true on every run, so a converged home still lists tool:mold as applied. Other installers may under- or over-report the same way; the footprint guard covers launcher and state files only.
- **Recommendation:** Return changed only when the mold install or its launcher changed. Acceptance: a repeat apply in a scratch home reports tool:mold current.
- **Fix with:** root-cause
- **Effort:** S

### USR-199 · P4 · Test files exist that no registered check runs

- **Area:** Tests · registry
- **Where:** tools/hook-fastpath/test_shell.py; tools/checks/check_registry.xsh
- **Problem:** One test file passes when run directly (2 tests) but no check in tools/checks/check_registry.xsh runs it, so changes to its subject are never tested. tools/sync/test_xsh_tools_journey.xsh is excluded deliberately as a live check.
- **Recommendation:** Register it with covers for its subject, and add an invariant to tools/checks/tests/test.xsh that every tracked *-test.py and test_*.py is registered or listed as deliberately excluded. Acceptance: the invariant passes and fails when a new unregistered test file is added.
- **Fix with:** single-source-of-truth
- **Effort:** S

### USR-201 · P4 · mail.py has a type defect that needs a usr-hook release to fix

- **Area:** agent-mail · types
- **Where:** tools/mail/mail.py:335; tools/sync/usr-hook.pin.json
- **Problem:** self.server_name, self.server_port = self.server_address[:2] assigns str | bytes | bytearray to str, so the registered ty check fails whenever mail.py changes. The usr-hook binary embeds mail.py and test_usr_hook_release requires the pinned release to match, so any mail.py edit needs a new usr-hook release and pin bump.
- **Recommendation:** Assign host first and set self.server_name = str(host), then publish usr-hook and bump the pin in the same change. Acceptance: uvx ty check tools/mail/mail.py passes and test_usr_hook_release passes at the new pin.
- **Fix with:** root-cause
- **Effort:** S

### USR-202 · P4 · ty results depend on the host platform and on fontTools being importable

- **Area:** Types · configuration
- **Where:** ty.toml; share/fonts/coverage.py, refine.py
- **Problem:** ty.toml sets no python-platform, so macOS and Linux hosts report different diagnostics, and share/fonts imports fontTools, which is not installed, giving 4 import-not-found diagnostics. host/macos/macos-test.py still uses ty: ignore for the LoaderProtocol gap that other tests handle with cast(Any, loader).
- **Recommendation:** Pin python-platform (or check both), declare or vendor fontTools for share/fonts, and use one style for the LoaderProtocol gap. Acceptance: uvx ty check over first-party Python reports the same result on macOS and Linux with no fontTools diagnostics.
- **Fix with:** single-source-of-truth
- **Effort:** S

### USR-204 · P4 · Bridge owner interrupt reports any failure as rejected/not-running

- **Area:** pi-subagent-bridge · owner protocol
- **Where:** tools/pi-subagent-bridge/src/owner.ts:270 (mapHybridRefusal)
- **Problem:** Any non-precheck error from interrupt is mapped to rejected/not-running, which hides the real cause; this made the USR-111 owner end-to-end failure hard to diagnose.
- **Recommendation:** Map only the precheck refusals and surface other errors as failures with their message. Acceptance: a test where interrupt throws an unexpected error reports that error.
- **Fix with:** root-cause
- **Effort:** S

### USR-205 · P4 · Bridge experiment typecheck fails on missing Pi declarations

- **Area:** pi-subagent-bridge · types
- **Where:** tools/pi-subagent-bridge/tsconfig.experiment.json; src/pi-port.ts:395, 531
- **Problem:** tsrs -p tsconfig.experiment.json --noEmit (the test:fx typecheck) fails at base with two TS7016 errors: no declaration file for @earendil-works/pi-coding-agent. The main tsconfig.json is clean.
- **Recommendation:** Provide declarations or route the experiment config through the same path mapping as the main config. Acceptance: the experiment typecheck exits 0.
- **Fix with:** root-cause
- **Effort:** S

### USR-207 · P4 · Doctor fingerprints every recorded tree on each run

- **Area:** Sync · doctor cost
- **Where:** tools/sync/sync_doctor.xsh (proofs_row); tools/sync/sync_uninstall.xsh:72; tools/sync/sync_ownership.xsh (fingerprint_input)
- **Problem:** The uninstall-blocker row added for USR-100 fingerprints every recorded D tree on each doctor run, spooling file contents through TMPDIR and hashing drifted trees twice. Node, Python, Pi and app bundles can make doctor slow and use hundreds of MB of temporary disk; this was not measured.
- **Recommendation:** Measure doctor on a populated home, then cache proofs by stat identity or hash once per tree. Acceptance: a recorded doctor timing on a full home, and no tree hashed twice per run.
- **Fix with:** root-cause
- **Effort:** S

### USR-208 · P4 · Coverage gaps in owned Python tools

- **Area:** Tests · coverage
- **Where:** dotfiles/darwin/.local/bin/export-cookies.py:99-135, 219-263; tools/close-stale-prs/src/close_stale_prs.py:61-190, 205-353, 395-436; src/wol.py:83-108, 138-177
- **Problem:** The USR-146 measurement found these paths untested: the Chromium Keychain key derivation and decryption in export-cookies (21% covered), close-stale-prs GraphQL batching and gh wrappers (40%), and wol send and main (54%).
- **Recommendation:** Add fixture tests with a stubbed security command, a fake gh and a loopback socket respectively. Acceptance: each file's branch coverage rises above 70% in the USR-146 measurement.
- **Fix with:** isolate-effects
- **Effort:** M

### USR-209 · P4 · harness_b test has a vacuous assertion

- **Area:** Tests · sync harness
- **Where:** tools/sync/test_xsh_tools_harness_b.xsh (around line 790)
- **Problem:** An assertion near line 539 holds whatever the installer does, so the case it belongs to cannot fail on the behaviour it names. Found during the USR-140 dead-code pass.
- **Recommendation:** Assert the observable outcome the case names, and confirm the test fails against a broken installer. Acceptance: mutating the installer behaviour makes the case fail.
- **Fix with:** test-audit
- **Effort:** S

### USR-210 · P4 · Ownership proofs: pycache exclusion is global and dropped-tool intents can block uninstall

- **Area:** Sync · ownership
- **Where:** tools/sync/sync_ownership.xsh (fingerprint_input); tools/sync/sync_locked.xsh (intend); tools/sync/sync_uninstall.xsh
- **Problem:** Review of the USR-100/177/178 change left two P3s. The __pycache__ exclusion applies to every D proof, not only Python trees, so drift inside any __pycache__ is invisible. An intent recorded for a tool that is later dropped from the plan stays in the ledger and can keep uninstall reporting a blocker for a payload nothing installs any more.
- **Recommendation:** Scope the exclusion to Python runtime trees, and have prove or doctor offer to clear intents for tools no longer planned. Acceptance: tests for drift under __pycache__ in a non-Python tree and for a stale intent after a tool is dropped.
- **Fix with:** root-cause
- **Effort:** S

### USR-211 · P4 · Several installers record directory intents only

- **Area:** Sync · ownership
- **Where:** tools/sync/sync_app_tools.xsh; tools/sync/sync_node.xsh; tools/sync/sync_pi.xsh; tools/sync/sync_archive_tools.xsh
- **Problem:** USR-178 records install intents before writing, but sync_app_tools, the node, Pi and archive installers record intents only for their directories, not for the files they link or write, so an interrupted run there can still leave an unclaimed file.
- **Recommendation:** Record a file intent at each file write in those installers. Acceptance: an interrupted-install test per installer shows the partial file is claimed.
- **Fix with:** single-source-of-truth
- **Effort:** S

