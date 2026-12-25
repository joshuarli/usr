Prefix: USR
Next: 261

### USR-255 · P1 · Adopt owned mold 3.1.0 on musl Linux and qualify native macOS ARM64

- **Area:** Sync · host toolchains · build latency
- **Where:** tools/sync/tools.lock.json, sync_locked.xsh, sync_inventory.xsh; dotfiles/base/.cargo/config.toml; dotfiles/linux/.local/bin/setup-mold; host/alpine/; tools/sync/xsh-live; docs/sync.md
- **Problem:** Owner request 2026-12-24: adopt [mold 3.1.0](https://github.com/rui314/mold/releases/tag/v3.1.0). Done: the lock pins `mold-musl-3.1.0-5464524` for musl Linux and arm64 macOS, sync links `ld.mold` or `ld64.mold` and refuses an alias it does not own, and the Alpine provisioner links /usr/local/libexec/mold/ld to the synced mold. Open: a host whose link was made by hand must move it aside once; setup-mold still installs upstream 3.0.0 on glibc Linux, where our musl build does not run; and mold on macOS has no link times or peak RSS from a quiet Mac yet, so Apple's ld stays the default there. Mach-O support is beta.
- **Recommendation:** Coordinate with [STUF-236](https://github.com/laputa-systems/stuff/blob/556c7e38bbc4e530be1fd938a84b160306633235/TODO.md). Adopt the qualified joshuarli/mold release (upstream commit 8293c8b8f50c0fddb35cfb02ec1af445732841c0) and updated buildlib XSH library pin, never an upstream bypass. In parallel prepare offline fixtures for platform alias ownership, idempotence, 3.0.0 upgrade, digest/failed-install preservation, unmanaged alias refusal and uninstall. Retain server profile opt-in; add native arm64 Darwin installation after candidate qualification with ld64.mold, Linux with ld.mold. Reconcile host and per-user selection including the legacy setup-mold path so builds select the recorded version; do not replace system ld or require Homebrew. Use existing XSH sync and ownership boundaries. Qualify Linux x86_64 and arm64 static PIE and native C/C++/Rust links first; reproduce USR-75 on Threadripper with isolated and loaded runs and verify artifacts. For macOS, explicit per-build clang -fuse-ld=mold opt-in first; prove Rust selection, native tests, SDK/frameworks, dSYM/signing and launch against Apple ld. Retain Apple ld for unqualified workloads. Measure clean/warm end-to-end and isolated link time and peak RSS with same inputs and executable/digest receipts. Run existing sync tests and disposable native-host journeys before applying to real hosts. Acceptance: selected 3.1.0 on qualified platforms, no silent shadowing, doctor/plan, ownership and uninstall pass, CI green, measured evidence and explicit rollback. No Windows or default compact-debug.
- **Fix with:** upgrade-the-world
- **Effort:** L

### USR-259 · P1 · Fold merged local branch cleanup into sweep and eliminate per-branch Git subprocesses

- **Area:** Host maintenance · Git · sweep performance
- **Where:** tools/sweep/src/sweep_core.xsh, sweep_cli.xsh; dotfiles/base/.local/bin/git-branch-consolidation; dotfiles/sweep-test.xsh; docs/roadmap.md
- **Problem:** Owner request 2026-12-24: roll git-branch-consolidation --delete into sweep and make it faster. The shell command fetches unconditionally, enumerates merged branches, repeats git worktree list --porcelain for each candidate, and invokes git branch -d once per branch. XSH sweep already discovers and validates repositories, deduplicates common Git directories, and parallelizes GC; a second home scan or separate shell cleanup would discard those gains. The 2026-12-20 roadmap records a 14.1 s home preview (down from 34.0 s) but a 109 s full home run.
- **Recommendation:** Implement a shared XSH branch-cleanup stage in the existing per-common-directory sweep pipeline, before GC, with the same ownership, nesting, opt-out, bounded jobs, interruption and error handling. Run by default; dry-run must perform no ref or network mutation and report the exact eligible local refs. Default to offline, conservative cleanup: require a valid origin/HEAD (never guess main/master) and a matching retained local default branch, and prove candidate tips reachable from both that local branch and the cached remote-tracking default. Skip absent/ambiguous refs, shallow/incomplete histories or failed queries. Do not silently replace fresh remote evidence with stale tracking refs alone; if targeted fresh-fetch semantics are still required, preserve those explicitly in a compatibility entry point sharing the same implementation. Never fetch/push automatically across HOME. Protect default branches, all checked-out branches including linked/locked worktrees, active operation refs and any branch rejected by normal git branch -d (including upstream safety); never force-delete, delete remote refs or prune worktrees. Snapshot worktrees once per repository and enumerate full refs/OIDs and merged sets in bulk (for-each-ref --merged); fast-path zero candidates. Batch safe deletions via git branch -d -- names, retaining Git's last-line checks; assess concurrent ref changes and use an expected-OID guarded transaction only if it can preserve all branch/worktree protections and metadata cleanup. Skip on uncertainty rather than weaken safety. Reuse existing discovery/worker limits; no new dependency or parallel walker. Inventory callers and documentation, migrate to sweep and retire the duplicate shell implementation (keep only a thin targeted compatibility shim if needed).
- **Acceptance:** Add real disposable-repository tests in dotfiles/sweep-test.xsh covering ordinary merges, unmerged/squash-only branches, stale or force-rewritten remote-tracking refs, lagging local main, missing origin/HEAD, explicit legacy target if retained, detached HEAD, linked/locked worktrees, upstream refusal, concurrent ref movement/checkouts, bare/shallow repos, opt-outs, interrupted or failed commands, dry-run immutability and common-dir deduplication. Capture Git subprocess counts and paired quiet-host timings for 0/10/100/1000 candidates, many repos and linked worktrees; target O(1) planning invocations per repository independent of branch count, bounded batch deletion calls, at least 5x faster branch-heavy local consolidation versus the old script excluding fetch, and no material no-candidate sweep regression (<=10% on paired medians). Record actual results on macOS arm64 and Alpine musl, including full HOME preview/apply phase timings where safe; do not run destructive benchmarks against real HOME. Run the pinned XSH checks and existing sweep suite. No production branch deletion during development.
- **Fix with:** accelerate
- **Effort:** M

### USR-183 · P2 · Live XSH qualification covers only links and four tools, not apply, bridge or the default tool set

- **Area:** Sync · XSH qualification
- **Where:** tools/sync/xsh-qualify (runs list, layers, launchers, plan, doctor, links and `tools rg fd jaq ctrs`); tools/sync/test_xsh_tools_journey.xsh (live, locked tools only)
- **Problem:** The XS-5 journey runs `list`, `layers`, `launchers`, `plan`, `doctor`, `links` and `tools` for `XSH_QUALIFY_TOOLS` (default rg fd jaq ctrs) against the live network. The Linux x86-64 full default-set lifecycle, including Alpine host setup, apply, doctor, bridge, launcher smokes and uninstall, passed 2026-12-18 on a provisioned Alpine desktop guest (docs/verification/xsh-live-linux-x86_64-2026-12-16.md#requalification-2026-12-18). The macOS arm64 lifecycle has not run from its real releases and still needs real Homebrew host setup, and the Linux arm64 run has recorded doctor and residue findings in docs/verification/xsh-live-linux-arm64-2026-12-16.md.
- **Recommendation:** Run sh sync apply, bridge, and uninstall on a disposable host per platform with the pinned runtime. Capture the home and ownership record and verify the declared tool inventory, registrations, and removal. Acceptance: dated evidence of an XSH apply of every default tool on macOS arm64, Linux x86-64 musl and Linux arm64 musl, followed by a clean XSH uninstall.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** hardware: disposable macOS arm64 host or VM for the macOS apply lifecycle since a scratch-HOME run mutates the real brew prefix and launchd session

### USR-232 · P2 · Two offline XSH suites fail on hosted macOS because a program is missing

- **Area:** Sync · macOS tests
- **Where:** tools/sync/test_xsh_ownership.xsh; tools/sync/test_xsh_tools_pi.xsh; tools/sync/sync.xsh (the parallel probe stage behind `plan` and `doctor`); tools/sync/sync_omp.xsh (`signature`, `probe`)
- **Problem:** The `offline (xcode-27)` job of "Verify Pi offline setup and bridge" failed `xsh-ownership` (7 cases) and `xsh-tools-pi` (the uninstall case) at 157f351d on 2026-12-19 with `sync: No such file or directory (os error 2)`; it has not been rerun on a later XSH pin. The current pin names a program that `doctor` cannot start (test `test_doctor_names_a_program_it_cannot_start`). On Linux neither that run's runtime nor the current one prints the reported text for a program that cannot start, though a redirect into a missing directory does, so the macOS cause is unknown. Separately, from reading the code, the OMP probe discards a failure to start `openssl` and reports only that OMP needs installation.
- **Recommendation:** Rerun the macOS offline job on the current pin. If it still fails, find the failing call on a macOS host, then supply what it lacks or report it as absent. Make the OMP probe name `openssl` when it cannot start it. Acceptance: both suites pass in the macOS offline job, and each probe of `plan` and `doctor` names a program it cannot start.
- **Fix with:** root-cause
- **Effort:** S
- **Blocked by:** hardware: a macOS arm64 host to reproduce the spawn failure

### USR-250 · P2 · Threadripper writes about 3.1 TB to its disk each day

- **Area:** Hosts · Threadripper
- **Where:** the root drive (Crucial P3 Plus 2 TB, QLC); `agent-admit`; the control groups under /sys/fs/cgroup
- **Problem:** In 3 days and 1 hour of uptime to 2026-12-22 the drive took 9.5 TB, and it reports 19% of its rated life used. By control group: sessions outside `agent-admit` (`openrc`) 32%, admitted builds, tests and Niceforge guests (`experimental`) 31%, `ctrs` containers 21% with their engine, and the remaining 14%, mostly the filesystem's own journal, in the root group. No single long-lived process stands out: the writes come from short builds and tests started by agent sessions. During a Niceforge load gate the drive took 360 GB in 40 minutes.
- **Recommendation:** Measure one busy hour per top-level group and per directory first. Then choose the smallest change that cuts the largest share, such as build scratch that is deleted before it reaches the disk, fewer fresh `target` directories per worktree, or a second drive for scratch (an owner purchase). Do not move scratch to RAM while the host needs 25% of its memory free.
- **Fix with:** make-it-fast
- **Effort:** M

### USR-251 · P2 · A worker that falls back to another model competes with its own ended process for memory

- **Area:** Subagent bridge · host admission
- **Where:** `fallbackToPi` and `fallbackToProcess` in tools/subagent-bridge/src/hybrid.ts; `awaitAdmission` in tools/subagent-bridge/src/admission.ts
- **Problem:** When a provider reports a used-up quota, the bridge starts the next route at once. The ended process's 4G leaf is still counted, so the new one needs another 4G. On a full host it is refused, and the session stops as `blocked_admission` or `blocked_fallback`, which `worker_resume` does not accept. On 2026-12-23 one git-build lane stopped twice this way, and an empty `bridge-fx-…` leaf held its 4G until it was removed by hand. `worker_cancel` and a new start recover.
- **Recommendation:** Before a fallback starts, wait briefly for the session's own leaf to empty and remove it. If the host still refuses, keep the session retryable, so the next `worker_status` or `worker_resume` starts it. Test with a fake launcher that refuses until the first leaf is gone.
- **Fix with:** root-cause
- **Effort:** S

### USR-254 · P2 · Opus sessions spend most of their tokens on context rather than output

- **Area:** Harness cost · Claude Code
- **Where:** `session-inspect cost` (tools/session/cost.xsh); the orchestrate and accelerate skills; the instructions, skills and tool servers loaded when a session starts
- **Problem:** From 2026-12-21 to 2026-12-24 one Mac made 6,376 Opus 5.6 calls. Weighted by price, 84% went to context and 16% to output. The average call carried 124,000 tokens. Calls that rewrote more than 40,000 cache tokens took 14%, and calls that only waited took 6%.
- **Recommendation:** First cut context: hand a coordinator over to a fresh session sooner, batch wake-ups, and load less at the start. Compare `session-inspect cost` for a week before and after. Then run one small trial on about 10 real tickets: Opus at low against medium effort, and Opus working directly in a fresh session against a delegated worker. Record accepted result, weighted tokens, wall time and rework. Change a default only for a clear win. Skip effort levels above medium, a native-workflow comparison and a separate caching study. The trial spends model quota, so agree on its size with the owner first.
- **Fix with:** none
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

### USR-236 · P3 · Claude Sonnet guard has no deadline of its own

- **Area:** Delegation · Claude native guard
- **Where:** tools/subagent-bridge/src/native-guard.ts; dotfiles/base/.claude/settings.json (PreToolUse Agent hook, timeout 20)
- **Problem:** The claude-agent-guard hook that keeps native Sonnet subagents off is bounded only by Claude Code's 20 s hook timeout. When the guard stalls, the timeout lets the Agent call through, so a hang turns into an allow instead of a refusal.
- **Recommendation:** Give the guard an internal deadline well under 20 s that denies when reached, and add a test where a stalled lookup makes the guard deny.
- **Fix with:** none
- **Effort:** S

### USR-237 · P3 · The commit-subject rule is copied by hand into four places

- **Area:** Instructions · commit policy
- **Where:** tools/policy/contract_rules.xsh (shared-rules commit line); dotfiles/base/.agents/instructions/child.claude.md:6; tools/owned-git-hook/hook.xsh (types and pattern); laputa-systems/stuff xsh/repomod/conventional_commits.xsh (PR titles)
- **Problem:** The Conventional Commits types, the 72-character limit and the no-final-period rule are written out separately in the generated contract, the Claude child contract, the owned-repository commit-msg hook and Stuff's PR-title rule. A change to one, such as a new type, leaves the others enforcing or teaching the old rule.
- **Recommendation:** Make contract_rules.xsh the source within usr: generate child.claude.md's commit line from it, and add a check that the owned-hook type list and length limit match it. Keep Stuff's copy and note the cross-repo pin in that check's message.
- **Fix with:** single-source-of-truth
- **Effort:** M

### USR-239 · P3 · pi-offline Muse host case fails under host load

- **Area:** Pi · offline tests
- **Where:** tools/pi/tests/test_offline.xsh (real-muse-msp-host-opens-scoped-workspace-before-turn)
- **Problem:** On a Mac at load averages above 15, the case failed twice on 2026-12-20 with 'muse protocol' and an ENOTEMPTY when removing its muse-host-fixture directory, then passed on rerun with no change. It blocks pre-push and sync check runs it is selected for, and teaches agents to rerun failures.
- **Recommendation:** Find which wait in the Muse host fixture assumes timing and replace it with a readiness signal; make teardown wait for the host process before removing its directory.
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
- **Recommendation:** Give the admitted command the dispositions its caller had. A POSIX shell cannot restore a signal that was ignored when it started, so reset it in a program on the path to COMMAND, such as the launcher, rather than with `trap`. Keep forwarding TERM, INT and HUP to the child. Acceptance: a test in dotfiles/agent-admit-test.xsh compares `SigIgn` with and without `--wait`.
- **Fix with:** root-cause
- **Effort:** S
- **Blocked by:** external: smolrunners-launcher has to reset both signals before it starts COMMAND

### USR-257 · P3 · A swarm task that found no room can only be started by hand

- **Area:** Swarm
- **Where:** tools/swarm/src/swarm.xsh (`run_swarm`, `start_agent`)
- **Problem:** `swarm run` makes every fork and then starts one agent after another. On 2026-12-24 Threadripper had room for four of six containers, so two tasks stayed `not-started`: boxes exits 75 when the host's shared memory budget is full, and swarm has no command that starts such a task later. The two forks had to be removed and a second swarm started, whose results `swarm wait` reports apart. The first one can never exit 0.
- **Recommendation:** Give `swarm run` a `--wait SECONDS` that tries a start again while boxes exits 75, as `agent-admit --wait` does. Test it with the stand-in for boxes: the first start of the second fork exits 75, the next one works.
- **Fix with:** none
- **Effort:** S

### USR-258 · P3 · worker_model_check offers a provider whose quota is spent

- **Area:** Delegation · subagent-bridge
- **Where:** the availability answer of `worker_model_check` in tools/subagent-bridge/src
- **Problem:** On 2026-12-24 two workers started on the FX gateway route ended on the provider's quota without a change, while `worker_model_check` went on listing that route as available. The Claude guard refuses native Sonnet lanes while a bridge route is listed, so mechanic and worker tasks had no route at all.
- **Recommendation:** Remember a quota failure with the time at which the allowance returns, and list the route as exhausted until then, so that the native fallback of the policy applies.
- **Fix with:** root-cause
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

