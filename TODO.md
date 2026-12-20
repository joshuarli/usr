Prefix: USR
Next: 234

### USR-233 · P1 · A new Alpine desktop boots without a keyboard because mdev starts instead of udev

- **Area:** Alpine provisioning
- **Where:** host/alpine/prov_tasks.xsh (udev_probe, the udev task); host/alpine/verify.sh; host/alpine/tests/vm.xsh (graphical)
- **Problem:** With Alpine edge of 2026-12-20, `sh host/alpine/tests/vm.sh` on macOS arm64 fails at 015e46e9 after the tty1 login: dwl exits with `libinput initialization failed, no input devices`. In the guest, udev, udev-trigger and udev-settle are links in /etc/runlevels/sysinit but stopped, and mdev is started although no link in sysinit asks for it. Starting the three udev services by hand gives the keyboard its ID_INPUT properties. verify.sh passes, because it looks at the runlevel and not at what runs. Versions: openrc 0.64.3-r1, busybox-mdev-openrc 1.38.0-r9, eudev-openrc 3.2.15-r0, udev-init-scripts-openrc 35-r1. Why OpenRC picks mdev is not established; both may provide the same `dev` service. An installed desktop that upgrades to these packages may be affected too; that was not tested.
- **Recommendation:** Find what makes OpenRC start mdev, and make udev the only device manager of a desktop. Make the probe and verify.sh require a running udev. The VM journey's graphical phase is the regression test.
- **Fix with:** none
- **Effort:** S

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
- **Where:** tools/sync/test_xsh_ownership.xsh; tools/sync/test_xsh_tools_pi.xsh; tools/sync/sync.xsh (the parallel probe stage behind `plan` and `doctor`)
- **Problem:** The `offline (xcode-27)` job of "Verify Pi offline setup and bridge" fails `xsh-ownership` (7 cases) and `xsh-tools-pi` (the uninstall case) at fix/offline-main 157f351d, run of 2026-12-19; the Ubuntu job passes the same revision. `plan` and `doctor` exit 1 with `sync: No such file or directory (os error 2)`, so a probe spawns a program the runner lacks. The output names only the cancelled sibling worker (`cleanup error [canceled] at sync.xsh:95:19`), not the program.
- **Recommendation:** Make the failing probe name the program it could not start, then have the fixture supply that program or the probe report it as absent. Acceptance: both suites pass in the macOS offline job, and a missing program is named in the message on either platform.
- **Fix with:** root-cause
- **Effort:** S
- **Blocked by:** hardware: a macOS arm64 host to reproduce the spawn failure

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
- **Where:** tools/subagent-bridge/src/policy.ts (GO_TIER_MODELS); tools/subagent-bridge/src/tier-policy.ts; docs/roadmap.md (Campaign: Runtime-independent worker bridge and FX) (Open deliverables)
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
- **Where:** docs/roadmap.md (Campaign: Runtime-independent worker bridge and FX) (Phase 3 parked, grant shape); docs/verification/fx-subagent-parity-audit-2026-11-19.md (tool inventory); tools/subagent-bridge/src/tier-policy.ts (TIER_TOOLS); tools/subagent-bridge/src/fx-acp-supervisor.ts (mcp_servers); dotfiles/base/.pi/agent/settings.json (defaultExtensions)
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

