# XD D7 opt-in pilot: usr xfx-worker route evidence (2026-12-26)

Evidence for the principal's D7 decision (authorized 2026-12-26 08:25Z:
steps 1–2, the opt-in pilot beside the incumbent with rollback armed; step 3,
any default route change, G6/G7 and release publication remain with the
principal), in the [XFX + XD adoption campaign](../roadmap.md#campaign-xfx--xd-adoption-and-harness-retirement).
No production default changed: `harnesses.json` keeps
`xfx: false` and `xfx-worker: false`; `fx`, `fx-worker`, `opencode-go` and
`subagent-bridge` keep their defaults.

**Owner decision (2026-12-26 14:05Z): skip the bounded live-provider turn and
keep D7 offline-only for now.** D7 stays offline-only; the live items below
are deferred by owner decision, not pending work. The prepared live harness
and its command stay documented under [Reproduction](#reproduction)
for if the owner re-authorizes a live turn.

Pins used by this evidence:

- usr: `1638253b630998a8d10fadd19769fa4c05c8cca9` (PR #400, xfx-worker bridge)
  and `5d99a40fe2e18a25d08b6e620ca806e0338073ce` (PR #403, native
  `worker_rollback`); policy switch in `9a90460c` (PR #398).
- XFX: `c56bf126057508af6ba7ef584d0602077ff72c2a` (`release-c56bf12…` pin in
  [`tools/sync/xfx.pin.json`](../../tools/sync/xfx.pin.json); darwin-arm64
  sha256 `498fd566…`, linux-x64 sha256 `ff209171…` from this host; XFX's own
  rebuilds can differ in digest and are recorded where used).
- XD: `8a4477c` (PR #19; run A used this plus PR #20's branch code),
  `4daec72` (PR #20 merged: paired resource sampler and `native_rollback`
  guard; run B), `f5565df5` (PR #21 merged: the step-2 rerun lines and paired
  table) and `c321f6d6` (PR #22 merged: the `rollback_xfx` lab scenario on
  the real `Xfx` target). XD's own pilot document is
  [`docs/d6-pilot.md`](https://github.com/laputa-systems/xd/blob/c321f6d6f75d1e6c5208b8e4b8c34a4fc8a1781b/docs/d6-pilot.md).
- XSH: the XD/XFX pilot runner `dev/pilot.xsh` and the XFX `c56bf12` archive
  ran on XSH `52c07fac`; after the pilot usr moved its own pinned runtime and
  checker to that same shared release `52c07face589edfd1638557c3671e714f11185bc`
  ([`bootstrap/xsh-runtime.lock`](../../bootstrap/xsh-runtime.lock), binary
  sha256 `96d5cc12…` on macOS arm64 and `405b53f1…` on Linux x86_64, the
  same release the threadripper evidence records).
- After the pilot, usr bumped its XFX pin through `cca82b1`, `bee4eb1`,
  `da66e46`, `22e8b12` and then `d88a92e` (`release-22e8b12…`: darwin-arm64
  `9a5881a1…`, linux-arm64 `0ab23af4…`, linux-x64 `174adb4c…`; adds
  status/doctor, settings generate, prefix_hash, hooks/MCP/trust, toolbox,
  subscription status, qwen4; `release-d88a92e…`: darwin-arm64 `61e2aa9e…`,
  linux-arm64 `3bcce052…`, linux-x64 `ae1055e9…`; adds PostToolUse,
  UserPromptSubmit, SessionStart and Stop hooks, hookSpecificOutput context
  and the `xfx mcp call` large/slow bridge reply fix); c56bf12 stays the pilot
  record; both real-artifact cases pass on the pinned archive.

## What landed in usr

| PR | Merge | Deliverable |
| --- | --- | --- |
| #398 | `9a90460c` | Off-by-default `xfx-worker` switch, `XfxRoute`, `xfx-fallback` plan and pins in the policy; expert stays Pi-only |
| #400 | `1638253b` | `tools/subagent-bridge/src/xfx_worker.xsh` (pinned `xfx acp` launch, resume token, settings), `xfx_provider_proxy.xsh` (trusted-side loopback proxy holding the OpenCode Go token), supervisor/executor/session-record plumbing, scripted fixture, `dotfiles/xfx-worker-test.xsh`, `bridge-xfx-worker` check, docs; pin `c56bf12` |
| #403 | `5d99a40f` | Parent-only `worker_rollback` / `rollback CWD SESSION_ID FEEDBACK_FILE` route switch gated on the incumbent FX route, refusals and tests |

Checks on the merged heads: CI green on #400 (13 passed) and #403 (12 passed);
locally `sh dotfiles/xsh-test.sh xfx-worker` 12 cases, and 14 with
`XFX_REAL_ARTIFACT=<archive>` (the extra `a-real-artifact-runs-and-recovers`
and `a-real-xfx-session-rolls-back-to-fx` ran the pinned `c56bf12` archive on
macOS arm64); `fx-worker` 14, `bridge-worker` 23, `bridge-cli` 9,
`tools/checks/tests/test.sh` 63, `tools/policy/tests/run.sh generate` 35,
`make check-generated`, `mdtool links` 0 findings.

## Step 1 — one bounded live-provider turn (G2)

Run on 2026-12-26 ~09:31Z on macOS arm64 in a disposable namespace
(`.work/tmp/live-turn/ns-live-1`, scratch HOME, scratch checkout, scratch Git
repository with one lane worktree; `USR_ADMISSION=off`).

- Worker: `worker_start` admitted tier `scout` (tools `read_file` only,
  writable paths none, `attempt_limit: 1`), plan `xfx-fallback`, backend
  `xfx`, executor `xfx`; the pinned `c56bf12` `xfx acp` artifact; the keyless
  proxy launched by the bridge read the token from a trusted-side file and
  forwarded one streaming `POST /v1/chat/completions` to
  `https://opencode.ai/inference/go/openai/v1/chat/completions` with
  `Authorization: Bearer` and `x-opencode-session`.
- Result: upstream answered HTTP 429 `GoUsageLimitError` — "OpenCode Go usage
  limit reached (weekly, resets in 1d 14h)". XFX's interactive ACP path mapped
  the provider error to a typed refusal: receipt schema 2, transport `acp`,
  reason `protocol`, `stop_reason: refusal`, `termination: verified`,
  `final_text: ""`, usage null, cost null, wall 7088 ms; session state
  `failed`, no permission requests. Direct observations during the run (not
  retained as repo artifacts): a POST without `x-opencode-session` answers
  HTTP 400 `MissingSessionID`, and with the header it answers the same 429.
- Credential isolation: a token canary scan of the namespace found the token
  only in the trusted-side file (`trusted/auth.json`); absent from the worker
  environment, job record, settings, session log and proxy logs.
- Outcome: NOT PASSED — blocked by provider quota (`$0` spent; "Use balance"
  was not enabled). Direct observations of the environment at run time (not
  retained as repo artifacts): the vault answered no value for
  `VERCEL_TOKEN_PASS_API_KEY`, `OPENROUTER_API_KEY` or `OPENCODE_API_KEY`, and
  the environment set none. Sign in with ChatGPT stays parked (principal: not
  the subscription yet). The run was ready to repeat once the weekly Go
  limit reset (2026-12-27 ~23:34Z) or on another approved route; the FX
  incumbent comparison on the same prompt would use the same Go route and
  hit the same limit.
- Decision (2026-12-26 14:05Z): the principal chose to skip the bounded
  live-provider turn and keep D7 offline-only for now. No live re-run is
  scheduled; the harness and command remain as recorded under Reproduction
  if the owner re-authorizes.

## Step 2 — capped opt-in pilot on threadripper

XD `dev/pilot.xsh` runs eight scripted scenarios in an isolated namespace on
threadripper (Linux x86_64, Alpine; real host admission, cgroup leaves) with
the incumbent FX route in scripted loopback mode, so the Go quota does not
block it. Paired resource numbers come from the cgroup leaf (`cpu.stat`
`usage_usec`, `memory.peak`) and `wall_ms` in the evidence JSONL; the model is
the scripted loopback, so token and cache numbers are not part of these runs.

- **Run A** (`usr-rev 1638253b`, xfx `c56bf12`, xd `8a4477c` + PR #20 branch code
  (merged as `4daec72`), xsh `52c07fac`): full `--all` 8/8 pass, `code=0`; rollback through the lab
  hook: `naive_resume=failed native_changed=true attempts=1->2
  route_switches=1 model_requests=4 control=equal admission=real result=pass`.
  Resources (one shared-host sample): baseline `a-inc` 109 ms CPU / 28.6 MB
  peak RSS vs `a-pilot` 640 ms / 104.8 MB (wall 3844 vs 4492 ms);
  `worker_disconnect` `c-inc` 53 / 20.1 vs `c-p` 126 / 62.0; rollback
  `rb-lane` 161 / 25.0 vs `rb-control` 115 / 26.4.
- **Run B** (`usr-rev 5d99a40f`, xfx `c56bf12`, xd `4daec72`, XSH `52c07fac`,
  linux-x64 artifact sha256 `458d7ea7…` rebuilt by XD's `dev/pilot.xsh` on
  threadripper from the `c56bf12` export; the XFX host copy pinned in usr is
  `ff209171…`, byte-different, same pinned revision): **7/8 pass,
  code=1; rollback fails by design of the lab model.** The D6 rollback
  scenario launches its pilot worker on the `Fx` target with the xfx artifact
  impersonating `fx 0.0.21` on the `omlx` profile, so the session target
  equals the incumbent FX target; native `worker_rollback` refuses with "The
  session is already on the incumbent FX route; use worker_resume". The other
  seven scenarios pass unchanged with real admission (`baseline`,
  `coordinator_kill`, `worker_disconnect` — pilot succeeded, no replay,
  `duplicate_result`, `stale_owner`, `pending_approval`, `uncertain_effect`).
  Resources: baseline `a-inc` 122 ms / 26.5 MB (wall 2368 ms) vs `a-pilot`
  421 ms / 102.6 MB (wall 2370 ms); `worker_disconnect` `c-inc` 178 / 31.2 vs
  `c-p` 528 / 102.1; `duplicate_result` 48 / 18.6; `stale_owner` 113 / 25.7;
  `pending_approval` 128 / 26.6; `uncertain_effect` 98 / 30.8; rollback
  `rb-lane` 509 / 104.1 (the incumbent leg never ran).
- **Run C — XD's `rollback_xfx` lab scenario at the real `Xfx` target**
  (`xd c321f6d6`, PR #22; `usr-rev 5d99a40f`, threadripper x86_64
  admission=real): `dev/pilot.xsh --all` now runs `rollback_xfx` when the usr
  source has `proc rollback(`; the lab enables `xfx`/`xfx-worker`/`fx`/
  `fx-worker`/`opencode-go`, extracts the archive named by `--xfx-archive`
  (or `D6_XFX_ARCHIVE`) after checking it against the copied usr pin,
  installs the sync-managed
  launcher, puts a lab `opencode` token source on PATH and a scripted model
  behind usr's trusted-side loopback proxy. `worker_start` admits the real
  `Xfx` target (`xfx-fallback` plan, provider `opencode-go`, proxy leaf
  `bridge-xfx-proxy-<nonce>`); the pilot writes `rollback.txt` and ends
  incomplete; native `worker_rollback` admits the incumbent FX route with a
  fresh native session (no `resume`, prompt with `ROUTE ROLLBACK CONTINUATION`
  + feedback); the incumbent completes; `attempts` 1->2; `route_switches[0]`
  `{from: xfx, to: fx, previous_native: <32-hex pilot id>}`; incumbent native
  differs; 4 model requests, no replay; outcome equals the uninterrupted
  control; a second rollback is refused; no `bridge-xfx*` admission leaves
  remain; canary absent from settings/job/session/incumbent records. Result on
  threadripper: full `--all` 8/8 pass, code=0,
  `d6 rollback_xfx pilot=pass incumbent=pass plan=xfx-fallback native_rollback=accepted target=xfx->fx attempts=1->2 route_switches=1 previous_native=xfx_native model_requests=4 control=equal admission=real result=pass`;
  macOS arm64 (admission=off) gives the same line. Older usr pins without
  `proc rollback(` still run the lab-hook `rollback` scenario (run A).
- **Native `worker_rollback` end to end on the real `xfx-fallback` route
  (offline, usr bridge fixture)**: usr test
  `a-real-xfx-session-rolls-back-to-fx` (real `xfx acp` `c56bf12` artifact,
  scripted loopback SSE upstream behind the trusted-side proxy, fake
  incumbent FX fixture) starts a worker through `worker_start` (`xfx-fallback`
  plan, `Xfx` target, tier `worker`, attempts allowed 2), which succeeds with
  acceptance met after one upstream model request; acknowledged work
  (`src/acknowledged.txt`, in scope) is written in the lane; native
  `worker_rollback` then admits the incumbent FX route with a fresh native
  session (no `resume`) carrying the rollback lead and parent feedback in the
  same record, lease and worktree. Result: incumbent run succeeded with
  acceptance met, `attempts` 1 -> 2, `route_switches[0]` from `xfx` to `fx`
  with `previous_native` equal to the pilot's 32-hex native session id (the
  incumbent native id differs), still one upstream request (no replay), the
  acknowledged file intact and the worktree lease released; an uninterrupted
  FX control session on the same acknowledged work ends with the same state,
  acceptance claim and changed paths. Refusals covered by
  `rollback-is-refused-without-an-incumbent-or-attempt`: attempt limit, `fx`
  off, `opencode-go` off (destination gate), unpinned FX binary, and a session
  already on the incumbent FX route (the same guard a fallen-back `plan.fx`
  target hits). The threadripper lab now exercises the same native route in
  its `rollback_xfx` scenario (run C above); the older XD pin and `rollback`
  scenario keep the `Fx` wrapper model (run B). At usr pins without
  `proc rollback(` the same older scenario is selected.

Earlier sample at the D6 usr pin `1ec3e4215d4f…` and xfx `c56bf12` (`res-test2`
evidence on threadripper, admission real): incumbent FX 109 ms CPU / 24.5 MB
peak RSS (24,547,328 B) / 2308 ms wall vs pilot XFX `c56bf12` 417 ms / 100.0 MB
(100,048,896 B) / 2290 ms wall; the ACP receipts' own `usage.wall_ms` were 1070
and 2016 ms. The XD `docs/d6-pilot.md` paired-resources table at the same pins
(`res-all2`) reads 158 ms / 29.0 MB / 2538 ms vs 474 ms / 102.1 MB / 2382 ms.

Comparison shape for the principal: the scripted pilot shows the XFX path
completes the D6 scenarios (admission, lease, disconnect/recovery, and the
cancel path inside `uncertain_effect`), and native `worker_rollback` on the
real `Xfx` route is exercised both by usr's real-artifact test and by XD's
`rollback_xfx` lab scenario (run C, threadripper 8/8, code=0); run B's 7/8 is
only the older `Fx`-wrapper lab model. On single noisy samples it uses
about 3× the incumbent FX worker's CPU (2.4–5.9×; the 5.9× is against a 109 ms
incumbent) and 3.1–4.1× its peak RSS on threadripper under host admission, at
similar wall time; the cold-start cost is in process and runtime overhead, not
the provider. Live-provider token/cache and wall numbers are deferred with
the skipped live turn.

## Not proven / open

Deferred by owner decision (2026-12-26 14:05Z: skip the live turn, D7
offline-only for now):

- G2 live approved-provider check: the bounded live turn was blocked by the
  OpenCode Go weekly quota and is skipped by principal decision (no live
  success recorded). Live token/cache numbers and a native `worker_rollback`
  run against a live provider are deferred with it; the prepared harness and
  command are under [Reproduction](#reproduction).

Remaining open items (not deferred by that decision):

- Cache telemetry and the ≥90% warm-prefix reuse target: telemetry is part of
  A3/A1 (per-request usage rows) and is not measured by this pilot.
- G5 passes in the ledger on the scratch-home route (install, pin revert,
  switch-off and uninstall fixtures in `tools/sync/test_xsh_tools_xfx.xsh`;
  commands in `docs/sync.md`); this pilot is not a production-host rollout.
- Default changes, G6/G7 and release publication: not done, not requested.

## Reproduction

- usr tests: `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh xfx-worker`
  (12 cases); with `XFX_REAL_ARTIFACT=<archive>` it runs 14, adding
  `a-real-artifact-runs-and-recovers` and
  `a-real-xfx-session-rolls-back-to-fx` (real pinned artifact through the
  bridge admission and rollback path against scripted loopback upstreams).
- Live bounded turn (macOS arm64, scratch namespace; the disposable runner
  was not committed):
  1. Create a scratch namespace with HOME, TMPDIR, a copied usr checkout
     (`bridge_checkout.install`), and a fresh Git repository with one lane
     worktree; copy the pinned XSH runtime product into the namespace cache
     and set `SYNC_XSH_CACHE` to it; set `USR_ADMISSION=off`,
     `USR_BRIDGE_PARENT_ID=live-turn`, PATH to the namespace bin first, and
     `OPENCODE_API_KEY=<token>` for the bridge process (so its availability
     probe resolves; the worker environment built by `xfx_worker` never
     includes it). In the copied checkout set `harnesses.json`
     `subagent-bridge`, `fx`, `fx-worker`, `opencode-go`, `xfx` and
     `xfx-worker` to true (production keeps `xfx` and `xfx-worker` false and
     the other four at their defaults).
  2. Extract the then-pinned `xfx-darwin-arm64.tar.xz` (sha256 `498fd566…`,
     the `c56bf12` asset in `tools/sync/xfx.pin.json` at pilot time; later
     pins pin other releases) into
     `$HOME/.local/share/buildlib/cache/xfx/<sha256>/`, make `xfx` and
     `bin/xsh` executable, and write the sync-managed launcher
     `$HOME/.local/bin/xfx`: `#!/bin/sh` then
     `exec '<payload>/xfx' "$@"`.
  3. Obtain the OpenCode Go token from the caller's `opencode auth export
     opencode` (active entry) and write the trusted-side auth file
     `<ns>/trusted/auth.json` (mode 0600):
     `{"token":"…","headers":{"x-opencode-session":"live-turn-session"}}`.
     In the scratch checkout, replace the `FX_AUTH` `authCommand` with
     `["/bin/cat","<that file>"]` and keep `fx.baseUrl` at
     `https://opencode.ai/inference/go/openai/v1` (or a scripted loopback
     server for offline runs). The token stays out of the worker environment,
     settings and records; the bridge's proxy reads it on the trusted side.
  4. Write a one-line scout scope (`base_revision` = lane HEAD,
     `writable_paths: []`, `acceptance_proof`, `attempt_limit: 1`, `stop_on`)
     and a brief ("Reply with the single word READY…"); run `subagent-bridge
     start <worktree> Live scout <scope.json> <brief.txt>`, poll `status`
     until terminal (bounded), and read the record's receipt, job record and
     `XFX_STATE_HOME=<job record fxHome> xfx observe --json --session <native
     session id>`.
  5. Scan every file in the namespace for the token string; assert the only
     hit is the trusted auth file.
- Pilot: `xsh dev/pilot.xsh --all --usr-src ~/repos/usr --usr-rev
  5d99a40fe2e18a25d08b6e620ca806e0338073ce --xfx-src ~/repos/xfx --xfx-rev
  c56bf126057508af6ba7ef584d0602077ff72c2a --xfx-archive <pin-matching
  xfx-linux-x64.tar.xz> --evidence FILE` on threadripper (the `rollback_xfx`
  scenario requires the archive via `--xfx-archive` or `D6_XFX_ARCHIVE`); the
  live scenario stays offline (`--live-selftest`).
- Bounded live turn (re-authorization only; skipped by principal decision
  2026-12-26 14:05Z): run the steps above against the current pin's
  `xfx-darwin-arm64.tar.xz` (at `d88a92e`, sha256 `61e2aa9e…`), substituting
  it for step 2's pilot-time `c56bf12`/`498fd566…` asset; steps 4–5 already
  cover `xfx observe --json` with the job record's `fxHome` and the token
  canary scan. The scratch runner used for the 2026-12-26 attempt lives at
  `.work/tmp/live-turn/` (disposable) and is reproduced by these steps.
