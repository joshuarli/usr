Prefix: USR
Next: 267

### USR-183 · P2 · XSH sync has no clean live lifecycle on macOS arm64 or Linux arm64

- **Area:** Sync · XSH qualification
- **Where:** tools/sync/xsh-live; docs/verification/xsh-live-linux-arm64-2026-12-16.md
- **Problem:** `tools/sync/xsh-live` runs the full lifecycle (apply of the default tool set, doctor, bridge, launcher smokes, uninstall) on a disposable Alpine host, and Linux x86-64 passed it on 2026-12-18 (docs/verification/xsh-live-linux-x86_64-2026-12-16.md#requalification-2026-12-18). The one Linux arm64 run, on 2026-12-16, failed doctor on a missing `gluon` launcher and left unrecorded Muse files and empty directories after uninstall. Both causes were fixed later (2f745f25, f69161f8), but arm64 was not run again. The runner is Alpine only, and the lifecycle has never run on macOS arm64.
- **Recommendation:** Run `xsh-live` once in an Alpine container on a native arm64 host. On a disposable Mac, run plan, apply, plan, doctor, bridge and uninstall with the same snapshots. Acceptance: dated evidence for both platforms of an apply of every default tool, a clean doctor and an uninstall that leaves no unrecorded file sync created.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** hardware: disposable macOS arm64 host or VM for the macOS half since a scratch-HOME run changes the real brew prefix and launchd session

### USR-250 · P2 · Threadripper writes 3 to 4 TB to its disk each day

- **Area:** Hosts · Threadripper
- **Where:** the root drive (Crucial P3 Plus 2 TB, QLC, ext4, 90% full); /sys/fs/cgroup/*/io.stat; host/alpine/config/sysctl.conf
- **Problem:** The drive took 9.5 TB in the 3 days to 2026-12-22 and 22.0 TB in the 5.5 days to 2026-12-25. On 2026-12-25 from 09:27 to 10:12 UTC it took 81.3 GB (a rate of 2.6 TB a day): agent sessions outside `agent-admit` (`openrc`) 37%, admitted jobs (`experimental`) 26%, `ctrs` containers 19%, and 17% in no group (filesystem journal and metadata). The largest single writers were one BuildKit container (12.8 GB), the GrapheneOS build in /work/grapheneos (12.3 GB) and builds and tests in three XSH worktrees (about 9 GB). About 10 GB of the `openrc` share was usr's own XSH sync suites, run for this ticket's branch. Kache wrote 1.7 GB, the one running VM 0.2 GB, and logs almost nothing. Since boot `ctrs` wrote 5.6 TB and Niceforge guests 1.0 TB.
- **Recommendation:** Each change belongs to its owner. XSH: `promote` in src/prepared_cache.rs rewrites a stored program of up to 6 MB to add its proof and renames it over the old one, which makes ext4 write it out at once; keep the proof in its own file. With that rewrite off and the cache removed after each case, three usr suites wrote 83 MB instead of 500 MB. ctrs: record bytes written per build, then find what the BuildKit container rewrites. jfltespr: keep the GrapheneOS `out` directory on a second drive (an owner purchase). Host owner: try `vm.dirty_expire_centisecs` at 12000 for a day, so that build files deleted within two minutes never reach the disk, at the cost of losing up to two minutes of unsynced work in a crash. Do not move scratch to RAM while the host needs 25% of its memory free. Acceptance: `wbytes` of the root io.stat grows by less than 1.5 TB over a working day.
- **Fix with:** make-it-fast
- **Effort:** M

### USR-254 · P2 · Opus sessions spend most of their tokens on context rather than output

- **Area:** Harness cost · Claude Code
- **Where:** `session-inspect cost` (tools/session/cost.xsh); the orchestrate and accelerate skills; the instructions, skills and tool servers loaded when a session starts
- **Problem:** From 2026-12-21 to 2026-12-24 one Mac made 6,376 Opus 5.6 calls. Weighted by price, 84% went to context and 16% to output. The average call carried 124,000 tokens. Calls that rewrote more than 40,000 cache tokens took 14%, and calls that only waited took 6%.
- **Recommendation:** First cut context: hand a coordinator over to a fresh session sooner, batch wake-ups, and load less at the start. Compare `session-inspect cost` for a week before and after. Then run one small trial on about 10 real tickets: Opus at low against medium effort, and Opus working directly in a fresh session against a delegated worker. Record accepted result, weighted tokens, wall time and rework. Change a default only for a clear win. Skip effort levels above medium, a native-workflow comparison and a separate caching study. The trial spends model quota, so agree on its size with the owner first.
- **Fix with:** none
- **Effort:** M

### USR-261 · P2 · The FX pilot's root worker with children ends as unknown_or_interrupted

- **Area:** subagent-bridge · FX
- **Where:** tools/subagent-bridge/experiment/fx/bridge-pilot.mjs:109 (childScenario); src/fx.ts:210,224
- **Problem:** On Linux x86-64 with FX 0.0.21, `npm run spike:fx -- --local` fails: the root worker that spawns a scout and a writing child makes its edit in scope, then ends with the state `unknown_or_interrupted` and no error text instead of `succeeded`. It fails the same way at usr 15bb8439 (2026-12-25), so the port of the MCP server did not cause it. The scenario passed on FX 0.0.20. The pin moved to 0.0.21 on 2026-12-22, when FX became the first choice for new workers. The FX port (slice 5) comes after the rest of slice 4 and would carry the fault along.
- **Recommendation:** Read the run's receipt and stderr to see which branch of `fxResult` gave the state, then run the scenario on FX 0.0.20 to tell a changed runtime from an error in the bridge. Report the reason in the status, where `error` is null today.
- **Acceptance:** `npm run spike:fx -- --local` passes on Linux x86-64.
- **Fix with:** root-cause
- **Effort:** M

### USR-75 · P3 · clang plus mold host links intermittently segfault and leave truncated artifacts

- **Area:** rust toolchain
- **Where:** dotfiles cargo config (linker clang, -B/usr/local/libexec/mold); Linux host, clang 23.1.3, mold 3.0.0
- **Problem:** On 2026-11-15 several XSH cargo test builds failed with linking with clang failed: signal 11 (SIGSEGV), with 48 GiB free and under heavy unrelated host load; a retry usually succeeds, but one crash left an 18 KiB build_script_build that cargo treated as fresh, so every later build failed until the target directory was deleted. On 2026-12-24 it did not reproduce on Threadripper: 600 clang links with that host's own hand-installed mold 3.0.0 (`2cb82cad`) and 360 each with the released 3.0.0 (`967cac2`) and 3.1.0, at a load average of 60 to 127 on 32 CPUs, each output checked, gave no crash and no bad file.
- **Recommendation:** Capture a crashing link (RUSTC_LOG or -Clink-arg=-v plus a core dump) to tell a mold crash from a clang driver crash, then report upstream or pin a mold release; meanwhile document deleting the target directory after a crashed link.
- **Fix with:** A reproduced crash with a core or backtrace and the mold/clang versions
- **Effort:** M
- **Blocked by:** hardware: Linux host with clang 23.1.3 and mold 3.0.0 under load to reproduce the link segfault and capture a core/backtrace; not reproducible on this Mac

### USR-141 · P3 · Verify su-exec privilege transition behavior

- **Area:** Tests · privilege transitions
- **Where:** src/su-exec.c
- **Problem:** The utility changes supplementary groups, gid, uid and HOME before exec, but no test verifies these privileged runtime transitions.
- **Recommendation:** Exercise named and numeric identities, explicit groups, exec and failure paths in an isolated privileged environment.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** hardware: an isolated privileged (root) environment to exercise su-exec uid/gid/group/HOME transitions and failure paths

### USR-142 · P3 · Verify tailnet policy operations in an isolated environment

- **Area:** Tests · tailnet
- **Where:** tailscale/Makefile; tailscale/policy.json
- **Problem:** The policy check validates JSON syntax; fetch and apply behavior against the tailnet API is not covered by an isolated live test.
- **Recommendation:** Qualify fetch, conditional apply and error handling against a disposable tailnet with authorized credentials.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** external: a disposable tailnet with authorized credentials for fetch/conditional-apply/error-path qualification

### USR-143 · P3 · Qualify external GitHub and download integrations

- **Area:** Tests · external services
- **Where:** tools/close-stale-prs/src/close_stale_prs.xsh and dotfiles/close-stale-prs-test.xsh; tools/sync XSH installer suites
- **Problem:** Local fixtures and mocks do not establish GitHub branch operations or live installer download behavior.
- **Recommendation:** Run bounded checks against disposable GitHub resources and authorized download endpoints, preserving destructive-operation safeguards.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** external: disposable GitHub resources and authorized download endpoints for bounded live installer/branch-operation checks

### USR-144 · P3 · Qualify live provider and usage integrations

- **Area:** Tests · providers
- **Where:** tools/decide/tests/test.xsh; dotfiles/usage-test.xsh; tools/subagent-bridge/test/
- **Problem:** Fixture coverage does not establish live provider requests, account usage responses or bridge provider behavior.
- **Recommendation:** Exercise each supported integration with authorized accounts and bounded requests, distinguishing provider failures from fixture regressions.
- **Fix with:** none
- **Effort:** L
- **Blocked by:** external: authorized provider accounts for bounded live requests across decide and usage and bridge providers

### USR-228 · P3 · Run the behavioral skill evals unattended on DeepSeek 1214 High

- **Area:** Skill evals
- **Where:** dotfiles/skill-evals/ (fixtures.xsh, scenarios.md); tools/experiment/
- **Problem:** Most scenarios.md cases have never been graded: each run is a hand-typed Pi invocation plus manual scoring, so instruction ablations (removing always-loaded guidance and checking behavior holds) have no cheap regression signal. The only recorded live run is the October GPT-6 Luna Medium report.
- **Recommendation:** Add a runner over the existing fixtures in tools/experiment, not a new framework: prepare each case, run the documented isolated Pi command on opencode-go/deepseek-v4.1-flash at high, apply score-unchanged and the per-row acceptance commands, and record model, harness revision and decisive observations per case. Gate instruction ablations on it; spot-check frontier models only for cases where DeepSeek results are ambiguous.
- **Fix with:** agent-first-cli
- **Effort:** M
- **Blocked by:** external: OpenCode Go weekly usage limit resets 2026-12-20 ~15:45 UTC for live DeepSeek 1214 High grading runs

### USR-235 · P3 · OMP sends a fifth of its requests with almost no prompt-cache hit

- **Area:** Harness cost · OMP
- **Where:** tools/sync/omp-config.yml; tools/sync/omp-launch.sh; dotfiles/base/.omp/agent/; OMP session records on the two Macs (usage fields)
- **Problem:** In the 2026-12-20 audit, 1,869 of about 9,450 OMP requests read under 10% of their input from the prompt cache. They made up 85% of all uncached input. Nearly all came within 5 minutes of the previous request in the same session, so cache expiry does not explain them. The cause is unknown.
- **Recommendation:** Group the misses by provider, model and what changed since the previous request (tool list, system prompt, model switch, compaction, provider routing). Reproduce the largest group in one scratch session, then fix the setting that breaks the prefix or report it upstream. Acceptance: a repeat of the same count over a later week shows which group moved.
- **Fix with:** root-cause
- **Effort:** M

### USR-240 · P3 · lisa is behind the 2026-12-20 agent and hook changes

- **Area:** Hosts · fleet sync
- **Where:** ~/usr on lisa; docs/sync.md (sh sync links, sh sync tools)
- **Problem:** lisa was down while #260 and #264 went out, so it lacks the Claude subagent contract, the Sonnet guard, the OMP instruction links, the new usr-hook and the owned-repository Git hooks that this Mac, threadripper and m1-max have.
- **Recommendation:** When lisa is up: git pull --ff-only in ~/usr, then sh sync plan, sh sync links and sh sync tools usr-hook; confirm with a throwaway laputa-systems clone that a bad subject is refused.
- **Fix with:** none
- **Effort:** S
- **Blocked by:** hardware: lisa is down

### USR-252 · P3 · Commands started with `agent-admit --wait` ignore INT and QUIT

- **Area:** Hosts · admission
- **Where:** the `"$@" <&3 3<&- &` launch in dotfiles/base/.local/bin/agent-admit; `run_step` side in the same script (`--restore`); smolrunners-launcher
- **Problem:** `sh` starts a `&` job with SIGINT and SIGQUIT ignored, and `exec` keeps that. `SigIgn` in /proc/self/status is `1006` for a command run with `--wait` and `1000` without it. A program that respects inherited ignores then cannot be interrupted, and tests of signal handling fail only under admission: two XSH `signal-hooks.xsh` tests did until the runner reset SIGQUIT itself (xsh#1325). No clean fix exists inside usr (checked 2026-12-24, Alpine 3.24.2, BusyBox 1.37.0): `trap` cannot reset the ignore in the job's subshell, in a new `sh` or in `sh -i`; `set -m` is refused without a terminal and would move COMMAND out of the terminal's process group; the unprivileged busybox exec wrappers tried (env, nice, nohup, setsid, setpriv, flock, timeout, time, xargs, ionice) keep it; a foreground launch keeps the dispositions but defers the TERM, INT and HUP traps until COMMAND ends. `busybox inotifyd` does spawn its handler with default dispositions, but drops its exit status and never exits by itself. coreutils `env --default-signal` is not on a minimal Alpine host.
- **Recommendation:** Niceforge's launcher resets both signals before it starts COMMAND (branch `fix/launcher-signals` of joshuarli/niceforge, d0746d2c). Once it is merged and released, pin that release in tools/sync/launcher.pin.json. Keep forwarding TERM, INT and HUP to the child. Acceptance: on a host with the new launcher, `SigIgn` in /proc/self/status is the same with and without `--wait`.
- **Fix with:** none
- **Effort:** S
- **Blocked by:** external: a release of smolrunners-launcher with niceforge d0746d2c

### USR-262 · P3 · The core typecheck of the bridge fails with 11 errors

- **Area:** subagent-bridge · tests
- **Where:** tools/subagent-bridge/tsconfig.core.json; src/pi-port.ts, src/sdk-worker.ts, src/tier-profile.ts
- **Problem:** `npm run test:core` stops at its typecheck, so it never reaches `test/core.mjs`. `tsconfig.core.json` clears `paths`, and without them TypeScript finds only the untyped JavaScript of `@earendil-works/pi-coding-agent` and `yaml` (TS7016, and the TS7006 errors that follow). No other check runs this script. It fails the same way at usr 15bb8439. These files stay in TypeScript until slice 6 of the port.
- **Recommendation:** Decide what the core check proves. If it proves that the core compiles without Pi, exclude the Pi files from `tsconfig.core.json` and make any core import of them an error. Then run it with `npm test`.
- **Acceptance:** `npm run test:core` passes, and it fails when a core module imports a Pi module.
- **Fix with:** none
- **Effort:** S

### USR-263 · P3 · udevd was once not running after the desktop VM's reboot

- **Area:** Hosts · Alpine desktop
- **Where:** host/alpine/tests/vm.xsh (`graphical`, `verify_desktop`); host/alpine/prov_tasks.xsh (`udev_probe`)
- **Problem:** On 2026-12-25 the VM journey of usr#357 (run 51794399908, first attempt) failed at the first check after the desktop reboot: "udev is not running", with 73 other tasks up to date. The second attempt of the same commit passed, that change touches no host code, and no other failed journey among the last 40 runs has this message. The check could then not say whether udevd had exited or OpenRC did not count it as started. Alpine's service runs udevd in the background with a pidfile, so a daemon that dies early still shows a successful boot. On a real desktop it could leave the session without input devices.
- **Recommendation:** The probe now names what it saw, and the journey prints `rc-status`, the udevd process and the kernel log when verification fails. When it happens again, read those before changing anything. If udevd exits, find out why before adding any restart.
- **Acceptance:** The cause is known and fixed, or the VM journey passes 100 further runs without it.
- **Fix with:** root-cause
- **Effort:** S

### USR-265 · P3 · A cancellation can miss an MCP call whose line Node still reads

- **Area:** subagent-bridge · MCP server
- **Where:** tools/subagent-bridge/src/mcp.xsh (`take_line`, `read_back`, `withdraw`)
- **Problem:** The server hands a request line that XSH refuses to decode, for example one with a cut surrogate or an unsafe number, to `cli.ts --bridge-read` and takes the call up when Node returns it. Until then the request has no ID in the server. A `notifications/cancelled` for it that arrives in that time finds nothing to withdraw, and the call then runs and answers as if nobody had cancelled it. The time is one start of Node, and such lines are rare.
- **Recommendation:** Keep the cancelled IDs that match no known request while a line is being read, and drop the call in `read_back` when its ID is among them. Forget them when no line is being read.
- **Acceptance:** A test holds `--bridge-read`, cancels the call and releases it; the call never starts.
- **Fix with:** none
- **Effort:** S

### USR-266 · P3 · A busy MCP server can run out of descriptors where the limit is 256

- **Area:** subagent-bridge · MCP server
- **Where:** tools/subagent-bridge/src/mcp.xsh (`PEER_LIMIT`, `limit_of`)
- **Problem:** The limits on connections and on running calls are each set without the other. macOS starts processes with a soft limit of 256 descriptors. With 95 idle owner connections, four repositories and every lane full, 3 of 8 cancellations failed under that limit on 2026-12-25. Ordinary use stays far below it.
- **Recommendation:** Choose the limits so that their worst case fits into 256 descriptors, counting the output and error files of each call, the listeners and the pipes of a start. Lower `PEER_LIMIT` first, because idle connections cost the most.
- **Acceptance:** Under `ulimit -n 256`, with the connections and every lane full in four repositories, all cancellations succeed.
- **Fix with:** none
- **Effort:** S

### USR-73 · P4 · The refactor-web-ui skill has only been applied to agentctl

- **Area:** Skills
- **Where:** dotfiles/base/.agents/skills/refactor-web-ui/SKILL.md; docs/roadmap.md (Later)
- **Problem:** The skill was exercised and sharpened on one product only. Its rules have not been tested against a dashboard (stats), a developer tool with canvas rendering (stuff), or a reading/research product (discover), so overfit rules cannot yet be told apart from transferable ones.
- **Recommendation:** On separate requests, apply the skill to stats (with refactor-dashboard-ui owning metrics and trends), stuff (keep canvas rendering and its performance invariants), and discover (evidence and provenance hierarchy, mobile reading). Follow the roadmap's Later entry, and after the second product delete or move rules that turned out to be agentctl-specific.
- **Fix with:** none
- **Effort:** L
- **Blocked by:** owner: apply refactor-web-ui to stats and stuff and discover each on a separate owner request for those products

### USR-74 · P4 · Designed UIs lack the required make preview and shared golden dataset

- **Area:** Skills
- **Where:** refactor-web-ui skill: Preview and goldens; repos discover, niceforge, laputa-ui-dashboard, stats
- **Problem:** refactor-web-ui now requires every designed UI to ship `make preview` on one canonical mock dataset that its integration goldens also use. On 2026-11-15 discover, niceforge and laputa-ui-dashboard have no `make preview`; stats has one, but whether its preview data is the same dataset its tests use is unverified. agentctl conforms; stuff gains it in its redesign.
- **Recommendation:** Per repo, on its own request: extract the fixture its browser tests seed into one dataset module, serve it with `make preview`, and add a semantic golden over the same dataset. For stats, check that preview and tests share one dataset before changing anything.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** owner: per-repo make preview and shared golden dataset work in discover and niceforge and laputa-ui-dashboard and stats on their own requests

### USR-90 · P4 · Muse Pi route has no FX-side replacement design

- **Area:** Delegation
- **Where:** tools/policy/policy_data.xsh (GO_TIER_MODELS); docs/roadmap.md (Campaign: Runtime-independent worker bridge and FX) (Open deliverables)
- **Problem:** The Muse SDK worker lane was retired in c1b9c3d2, leaving Muse Spark as an OpenCode Go Pi provider model with no FX-side replacement route. Devin is native-only and no longer supplies Pi or bridge workers; the bridge expert tier's route is the terminal OpenRouter DeepSeek 1214 Max route.
- **Recommendation:** Decide in an RFC whether to add a native Muse ACP executor reusing the FX ACP supervisor, or keep Pi for Muse Spark permanently; Pi stays until then.
- **Fix with:** architect
- **Effort:** L
- **Blocked by:** owner: RFC decision whether the Muse Pi route gets a native ACP executor reusing the FX supervisor or Pi stays permanently

### USR-92 · P4 · Retiring pi-build would still leave the pinned Pi runtime without a producer

- **Area:** Sync
- **Where:** tools/pi/runtime.pin.json; docs/roadmap.md (Campaign: Pi build); docs/pi.md
- **Problem:** pi-build is the only pinned producer of the Pi 1.10.0 CLI, SDK and pi-subagents 0.90.0 closure. USR-160 removed the agent-intercom companions from usr's consumption and from the pi-build release, so the remaining dependency is the runtime archive itself: dropping pi-build after an FX migration would leave the optional Pi route and its bridge dependency without a verified release source.
- **Recommendation:** Before any pi-build retirement, move runtime packaging, provenance and pinning to another pinned release source, and verify sh sync tools pi installs and the bridge links to that closure unchanged.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** owner: decision and a pinned replacement producer for the Pi runtime closure before any pi-build retirement

### USR-93 · P4 · Pi-lane and FX workers lack the planned pinned research tools (pi-web-access MCP)

- **Area:** Delegation
- **Where:** docs/roadmap.md (Campaign: Runtime-independent worker bridge and FX) (Phase 3 parked, grant shape); docs/verification/fx-subagent-parity-audit-2026-11-19.md (tool inventory); tools/policy/policy_data.xsh (TIER_TOOLS); tools/subagent-bridge/src/fx-acp-supervisor.ts (mcp_servers); dotfiles/base/.pi/agent/settings.json (defaultExtensions)
- **Problem:** Scoped workers have no managed web tools on either lane: TIER_TOOLS grants only local discovery, coding and subagent tools, Pi child defaults carry no web extension, and FX built-ins are ungated by permissions. Phase 3 needs pi-web-access 0.48.0 in a pinned closure plus separate search credentials; the npm tarball gitHead 896d75be differs from the campaign record 438e58be, and nothing packages it yet. It is an addition, not parity.
- **Recommendation:** If wanted, package pi-web-access through a pinned release, re-verify its source revision, grant it per-tool to approved roles through the typed tool allowlist and Pi child extensions on Pi lanes and through a scoped ACP mcp_servers entry on FX lanes, and prove search, fetch, citation and restart offline before any live check.
- **Fix with:** none
- **Effort:** L
- **Blocked by:** owner: decide whether pi-web-access is wanted and provide search credentials; packaging plus per-lane grants is an L effort

### USR-147 · P4 · Verify macOS setup mutations on a disposable host

- **Area:** Tests · macOS setup
- **Where:** host/macos/sync-test.xsh; host/macos/macos-test.xsh; host/macos/lean-test.xsh
- **Problem:** Fixture tests mock preference writes and host commands, so actual macOS setup mutations and recovery are not established by them.
- **Recommendation:** Exercise the supported setup and preference changes on a disposable macOS host and verify their resulting state and recovery.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** hardware: a disposable macOS host to exercise setup/preference mutations and verify resulting state and recovery

### USR-260 · P4 · Install agy on Alpine once Google ships a musl build

- **Area:** Sync · Alpine
- **Where:** tools/sync/sync_inventory.xsh (`default_tools`); host/alpine/tools-server.txt; tools/sync/sync_app_tools.xsh (`install_antigravity_musl`); docs/antigravity-native.md
- **Problem:** Google publishes no musl manifest for Antigravity: https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_amd64_musl.json and linux_arm64_musl.json answered 404 on 2026-12-25, and its own installer refuses musl hosts. Alpine hosts therefore leave agy out of their default tools, and `sh sync tools agy` refuses there.
- **Recommendation:** When the manifests answer 200, add agy back to the musl defaults and to host/alpine/tools-server.txt, and correct the docs. The archive layout that `install_antigravity_musl` expects is unproven, because no musl archive has been seen.
- **Acceptance:** `sh host/alpine/tests/vm.sh --fresh` passes with agy installed in the server and desktop profiles before the change merges.
- **Fix with:** none
- **Effort:** S
- **Blocked by:** external: Google publishes a musl manifest for Antigravity

