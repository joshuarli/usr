Prefix: USR
Next: 228

### USR-175 · P2 · A corrupted installed tool payload is reported current and never repaired

- **Area:** Sync · tools and doctor
- **Where:** tools/sync/sync_locked.xsh; tools/sync/sync_doctor.xsh; buildlib xsh/tool_install.xsh
- **Problem:** The XSH executor treats an existing program directory in buildlib's cache as installed without rehashing it. After a byte flip or truncation of `~/.local/share/buildlib/cache/rg/<digest>/rg`, `sync tools rg` reports `rg … is current` with exit 0, offline and online, the launcher keeps resolving to the corrupt bytes, and nothing repairs them. The XS-5 journey (tools/sync/xsh-qualify, phase 5a) reproduces it for rg, fd, jaq and ctrs on macOS arm64, Alpine x86-64 and Alpine arm64; it produced the same outcome under the since-retired Python executor. Rehashing every installed tree on every run is not an acceptable cost, so this is an accepted limit for the XSH campaign, not a cutover blocker.
- **Recommendation:** Implemented: archive lock row and buildlib release release-936cf2c034461f0c8dca628681d57afccf14ead3 pinned in bootstrap/xsh-library.lock; sync doctor verifies installed locked cache manifests through buildlib and reports failed entries; sh sync prove repairs failed entries on request; sync tools sweeps dead-owner buildlib cache stages. tools/sync/xsh-qualify phase 5a is aligned to the doctor/prove contract: it corrupts each payload by byte flip and truncation, records offline tools (still current and still corrupt: the accepted no-rehash limit), offline doctor report and advice, online prove repair output and bytes, post-repair doctor clean, post-repair tools current, and launcher run. On macOS arm64 at base 7ecf9362 with the default tools the journey passes every step for rg, fd and jaq, and phase 6 passes. It still fails for archive-installed ctrs: its payload at ~/.local/bin/ctrs has no buildlib manifest, doctor reports no cached failure, prove restores nothing, and the truncated launcher does not run. Remaining acceptance: extend manifest verification and repair to archive tool payloads such as ctrs (or explicitly accept archive payloads outside doctor/prove and scope phase 5a and the ticket accordingly), then rerun phase 5a.
- **Fix with:** durable-state
- **Effort:** M

### USR-183 · P2 · Live XSH qualification covers only links and four tools, not apply, bridge or the default tool set

- **Area:** Sync · XSH qualification
- **Where:** tools/sync/xsh-qualify (runs list, layers, launchers, plan, doctor, links and `tools rg fd jaq ctrs`); tools/sync/test_xsh_tools_journey.xsh (live, locked tools only)
- **Problem:** The XS-5 journey runs `list`, `layers`, `launchers`, `plan`, `doctor`, `links` and `tools` for `XSH_QUALIFY_TOOLS` (default rg fd jaq ctrs) against the live network. `apply`, `bridge`, `uninstall`, `hosts` and the rest of each platform's default tools (the npm tools, harness CLIs, Pi, archive bundles, macOS apps) run under the XSH executor only in offline differentials against fixture releases. No XSH run has installed them from their real releases, and no XSH `apply` has run real Homebrew or Alpine host setup. Since the 2026-12-12 flip, every host's `sh sync` runs exactly that path.
- **Recommendation:** Run sh sync apply, bridge, and uninstall on a disposable host per platform with the pinned runtime. Capture the home and ownership record and verify the declared tool inventory, registrations, and removal. Acceptance: dated evidence of an XSH apply of every default tool on macOS arm64, Linux x86-64 musl and Linux arm64 musl, followed by a clean XSH uninstall.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** hardware: disposable macOS arm64 host or VM for the macOS apply lifecycle since a scratch-HOME run mutates the real brew prefix and launchd session, external: joshuarli/play publishes a linux x86_64 release bundling librust_fontconfig.so.5.0.2 (usr-side failed-install residue fixed 2026-12-16; asset defect root-caused in play scripts/release-linux.sh)

### USR-220 · P2 · FX multi-file acceptance and provider-stream reliability remain unproven live

- **Area:** Delegation
- **Where:** docs/verification/fx-live-qualification-2026-12-16.md; tools/pi-subagent-bridge experiment/fx live pilot
- **Problem:** USR-87 closed on the 2026-12-16 pilot, but that evidence is mixed: scout and focused fix passed live, while the multi-file job hit upstream ConflictingIdentity (now classified as a named stream_error) and its protocol-clean retry still failed task acceptance on output quality (same failure shape as the Pi diagnostic run). FX can do useful live work; it has not yet demonstrated reliable substitution for Pi on multi-file tasks, and the original conflicting SSE field was not captured.
- **Recommendation:** OpenRouter ZDR route is gated-unavailable (no ZDR endpoint for deepseek-v4.1-flash-1214), so matched live runs use the Go route only. Remaining acceptance: the repeated bounded multi-file pass (≥5 jobs + same-session continuation) on the fork release binary carried into usr by the release-5c344d9a pin, recording protocol-clean rate, acceptance rate, and SSE capture on any stream_error recurrence. Landed meanwhile: fork F2 classified ConflictingIdentity as typed ACP -32002 (no reducer false positive demonstrated across 20 fixtures + 3 clean live jobs), accounting reconciled live fork-side and bridge-side, final cache measurement 99.598% steady-state on the release binary (fx repo docs/verification/fx-final-cache-measurement-2026-12-16.md).
- **Fix with:** root-cause
- **Effort:** M

### USR-223 · P2 · player linux x86_64 release does not run: missing librust_fontconfig.so.5.0.2

- **Area:** Sync
- **Where:** tools/sync/build.pin.json player x86_64-linux-musl asset; player release (laputa); evidence docs/verification/xsh-live-linux-x86_64-2026-12-16.md
- **Problem:** Native Linux x86_64 QEMU lifecycle (2026-12-16): tool:player is an x86_64-only default tool and fails all 3 apply attempts with 'Error loading shared library librust_fontconfig.so.5.0.2: No such file or directory (needed by .../player/releases/.tmp.../bin/player)'. apply rc1, doctor rc1 (player launcher missing) on every attempt; Linux x86_64 therefore not qualified. arm64 never installs player, so the defect was invisible. The failed install also leaves a 213-entry unrecorded FFmpeg runtime release dir (claims happen only on success).
- **Recommendation:** Determine whether the x86_64-linux-musl player asset fails to bundle librust_fontconfig (fix in the player release build -> new pin) or usr selects the wrong asset/lib path. Acceptance: fresh x86_64 guest apply rc0 with player launcher present and smoke rc0; failed-install residue either claimed for uninstall or removed on failure rollback.
- **Fix with:** root-cause
- **Effort:** S

### USR-224 · P2 · The pinned git release omits the merge strategy helpers, breaking octopus merge replay

- **Area:** Sync · tools
- **Where:** laputa-systems/git-build release git-2.56.0-aarch64-apple-darwin.tar.xz; installed at ~/.local/share/buildlib/cache/git/6680820aa552fef036da99682bfcde9f71729b539b28477265119ea3d210ce26
- **Problem:** The installed libexec/git-core holds only 13 entries and none of the merge helpers. `git merge-octopus` fails with "'merge-octopus' is not a git command", so `git rebase --rebase-merges` cannot replay octopus merges with the pinned git. Homebrew git 2.56.1 ships libexec/git-core/git-merge-octopus, and upstream git still installs the merge-octopus and merge-resolve shell helpers, so the release packaging drops them. Found 2026-12-15 when a topology-preserving rebase of devinfra-deployment-service (588 steps, lane octopus merges) failed partway; the rebase was finished with Homebrew git.
- **Recommendation:** In laputa-systems/git-build, install the full libexec/git-core payload (or establish why the helpers are absent and stop stripping them), publish a release, and update the git pin in tools/sync. Acceptance: `~/.local/bin/git merge-octopus -h` prints usage instead of the unknown-command error, and a test rebase replaying an octopus merge completes with the pinned git.
- **Fix with:** root-cause
- **Effort:** S

### USR-75 · P3 · clang plus mold host links intermittently segfault and leave truncated artifacts

- **Area:** rust toolchain
- **Where:** dotfiles cargo config (linker clang, -B/usr/local/libexec/mold); Linux host, clang 23.1.3, mold 3.0.0
- **Problem:** On 2026-11-15 several XSH cargo test builds failed with linking with clang failed: signal 11 (SIGSEGV), with 48 GiB free and under heavy unrelated host load; a retry usually succeeds, but one crash left an 18 KiB build_script_build that cargo treated as fresh, so every later build failed until the target directory was deleted.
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
- **Where:** tools/decide/tests/test.xsh; dotfiles/usage-test.xsh; tools/pi-subagent-bridge/test/
- **Problem:** Fixture coverage does not establish live provider requests, account usage responses or bridge provider behavior.
- **Recommendation:** Exercise each supported integration with authorized accounts and bounded requests, distinguishing provider failures from fixture regressions.
- **Fix with:** none
- **Effort:** L
- **Blocked by:** external: authorized provider accounts for bounded live requests across decide and usage and bridge providers

### USR-222 · P3 · Pi opencode-go catalog lists deprecated muse-ember-1.1-free; add muse-ember-1.1 via generated models.json overlay

- **Area:** Delegation
- **Where:** Pi bundled catalog (pi-ai dist/providers/data/opencode-go.json in pi-build runtime); usr bridge agentDir generation (tools/pi-subagent-bridge) and interactive Pi models.json
- **Problem:** Selecting muse-ember-1.1-free in Pi fails live: opencode-go API 410 ModelDeprecated, use muse-ember-1.1. The bundled opencode-go catalog in the pinned pi-build runtime contains only muse-ember-1.1-free (no plain 1.1 entry). Pi merges dynamic/custom models by id over the baseline (pi-ai createProvider setDynamicModels) and supports custom models via agentDir models.json, so usr can add muse-ember-1.1 without a pi-build release; the stale -free baseline entry cannot be removed that way.
- **Recommendation:** Generate a models.json opencode-go overlay from typed policy/sync (same single-source pattern as fx-settings): add muse-ember-1.1 with provider-verified fields (baseUrl/api/context/cost from the live opencode-go models endpoint, never copied blindly from the -free entry). Verify in a scratch agentDir that Pi lists and can call it, and that the offline worker runtime is unaffected. Removal of the -free picker entry still requires an upstream/pi-build catalog update; record that explicitly.
- **Fix with:** root-cause
- **Effort:** S

### USR-225 · P3 · docker CLI launcher and docker SDK consumers resolve different engines on one host

- **Area:** Sync · tools
- **Where:** the ctrs docker launcher (dotfiles base .local/bin/docker, docs/sync.md); `~/.docker/config.json` currentContext
- **Problem:** On a synced mac the launcher sends `docker` CLI invocations to the ctrs engine, but programs that use the Docker Go SDK (for example minikube) resolve the daemon on their own through the docker config context or default socket paths. Image builds then land in ctrs while the SDK consumer looks them up in colima and reports them "not found", and the failure surfaces far from the cause (a Kubernetes pod image-pull error). Observed 2026-12-16 running minikube v1.39.0 against ctrs with `currentContext: colima` set and colima running; pinning `DOCKER_HOST` to one engine for the whole invocation is the workaround.
- **Recommendation:** Decide and document the ownership rule for engine resolution on a synced host: whether the launcher should warn when the config context names a different running engine, whether doctor should report the divergence, or whether the answer stays "always export DOCKER_HOST". Acceptance: `sync doctor` or the launcher documents or reports the split before the first confusing failure, and docs/sync.md states the rule.
- **Fix with:** root-cause
- **Effort:** S

### USR-226 · P3 · worktree-retire keeps detached-HEAD lanes orphaned by rebase even when the patch is integrated

- **Area:** Agent disk pressure · worktree retirement
- **Where:** tools/worktree-retire/src/worktree_retire.xsh (retire_lane detached-HEAD check); tools/worktree-retire/src/worktree-retire.xsh
- **Problem:** A lane worktree checked out at a detached commit (for example a standards-gate review checkout) cannot be retired once its commit is rewritten by a rebase, even when the exact patch is present in the integration revision: `git worktree add .work/wt/lane <commit>`, rebase the branch, then `worktree-retire --into <new-main-head> --discard-ignored .work/wt/lane` keeps it with `detached HEAD <commit> has no surviving branch, tag or remote-tracking ref`. The integration check covers ancestor and `git cherry` patch-equivalence for lane commits, but a detached checkout with no unique commits falls through to the surviving-ref test, which the orphaned commit cannot pass. Workaround: `git worktree remove --force` after manually verifying the diff is integrated.
- **Recommendation:** For a detached HEAD whose commit is orphaned, test whether the worktree HEAD's tree/patch is contained in the integration revision instead of whether the commit object survives. Acceptance: retiring a detached-HEAD lane whose rewritten equivalent patch is in `--into` succeeds, while an unintegrated detached lane is still kept.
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

### USR-90 · P4 · Muse and Devin Pi routes have no FX-side replacement design

- **Area:** Delegation
- **Where:** tools/pi-subagent-bridge/src/policy.ts (ROOT_PLANS, GO_TIER_MODELS); tools/pi-subagent-bridge/src/tier-policy.ts (DEVIN_TIER_MODELS, DEVIN_BRIDGE_DISABLED); docs/roadmap.md (Campaign: Runtime-independent worker bridge and FX) (Phase 5 routes parked)
- **Problem:** The Muse SDK worker lane was retired in c1b9c3d2, leaving Muse Spark as an OpenCode Go Pi provider model; Devin needs its own CLI auth and is not an FX provider configuration. The expert tier's only route is Pi on Devin SWE-2.1 (kept blocked by DEVIN_BRIDGE_DISABLED), so retiring Pi or pi-build would drop the Pi-only routes, including the expert tier's only route.
- **Recommendation:** Decide in an RFC whether to add a native Devin (or Muse) ACP executor reusing the FX ACP supervisor, or keep Pi for these routes permanently; Pi stays until then.
- **Fix with:** architect
- **Effort:** L
- **Blocked by:** owner: RFC decision whether Muse/Devin routes get a native ACP executor reusing the FX supervisor or Pi stays permanently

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
- **Where:** docs/roadmap.md (Campaign: Runtime-independent worker bridge and FX) (Phase 3 parked, grant shape); docs/verification/fx-subagent-parity-audit-2026-11-19.md (tool inventory); tools/pi-subagent-bridge/src/tier-policy.ts (TIER_TOOLS); tools/pi-subagent-bridge/src/fx-acp-supervisor.ts (mcp_servers); dotfiles/base/.pi/agent/settings.json (defaultExtensions)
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

### USR-227 · P4 · Continue a Pi worker that stops without a listed stop condition

- **Area:** Delegation · pi-subagent-bridge
- **Where:** tools/pi-subagent-bridge/src/inspect.ts (stopCondition, incompleteContinuation, incompleteReason); src/hybrid.ts turn loop and continuations; src/bridge.ts
- **Problem:** Codex worker sessions repeatedly end their first turn early: a few thousand output tokens of research, no edits, no `ACCEPTANCE: met`, and a self-reported `STOPPED_ON` that matches none of the scope's `stop_on` conditions. `worker_status` already classifies this (`reason: "stopped without a listed stop condition"`, `stop_condition_valid: false`), but the session ends as `incomplete` and waits for the parent. Observed three times in a row in one campaign on 2026-11-29 (BPOZ-147, 148 and 150 with 4,302, 7,114 and 7,994 first-turn output tokens) despite briefs that told workers to keep working; one parent `worker_resume` with a plan moved BPOZ-148 to 126,921 tokens and 57 committed paired cases. Earlier lanes on the same route ran to acceptance in one turn, so the brief and scope were not the cause.
- **Recommendation:** When a run ends with `acceptance_claim` not met and `stop_condition_valid: false`, and no edits or commits establish a stop, continue the same session once with a fixed note ("No listed stop condition applies; continue until the acceptance proof holds or a listed stop condition is established"), counted against `continuation_limit`, before reporting `incomplete`; the parent still sees the continuation in `continuations`. Acceptance: a fake backend that ends its first turn with an invalid stop is continued exactly once and its final status reflects the second turn; a run that ends with a valid listed stop or with `ACCEPTANCE: met` is not continued.
- **Fix with:** none
- **Effort:** M

