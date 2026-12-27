# XFX/XD boundary and single-coordinator review (2026-12-27)

**Status.** Independent read-only review record for XD-12 in the
[retirement ledger](xfx-xd-retirement-2026-12-26.md): "No second coordinator,
duplicated agent loop or new daemon without demonstrated necessity", with the
acceptance that usr owns policy/admission/claims, XFX owns
model/tools/transcript and XD owns durable tasks/storage/recovery with no new
daemon. It also records an independent read of the D7 promotion proposal
content recorded for XD-09. This record edits no code, tests, policy or
generated file.

**Reviewer statement.** Written by a separate read-only review thread,
independent of the thread that produced the wave-3 evidence. The usr and XFX
evidence was read from source; the XD repository is not checked out on this
host, so XD-side statements are taken from the recorded in-tree evidence and
the wave-3 XD captain facts (stated in the residual notes), not re-read from xd
source.

**Scope.** usr at `99ad59773` (the wave-3 merge `0b76e9fd` plus the unrelated
check-driver fix); every reviewed usr file below is identical to `0b76e9fd`.
XFX read-only reference checkout at `main` `3c7c213`; `git diff --stat
d88a92e..3c7c213 -- src tests integrations` is empty, so the reviewed XFX code
equals the pinned `release-d88a92e`. `xfx` paths below are relative to that
checkout; `xd` paths are quoted from the recorded XD statements. G6/G7 and all
switches are untouched; no live provider ran.

**Verdict: APPROVE.** usr owns policy, admission, claims and leases; XFX owns
the model request, tools, transcript and the single turn loop; XD owns durable
tasks, storage and recovery. No second coordinator, duplicated agent loop or
new daemon exists in usr or XFX, and the optional XD driver adds no daemon or
agent loop.

## 1. Ownership split mapped to concrete code

| Owner | Responsibility | Code evidence |
| --- | --- | --- |
| usr | Typed policy, switches, routes, pins, budgets | `tools/policy/policy_data.xsh:64-70`, `tools/policy/policy_data.xsh:422-433`, `tools/subagent-bridge/src/worker_routes.xsh:39-53`, `tools/subagent-bridge/src/worker_routes.xsh:56-67`, `tools/subagent-bridge/src/worker_routes.xsh:79-96` |
| usr | Admission, worktree claim, lease, host budget | `tools/subagent-bridge/src/worker_start.xsh:125-149` (draft, clean check, `worktree_lease.claim` then `worker_routes.admit`), `tools/subagent-bridge/src/worktree_lease.xsh:32-51`, `tools/subagent-bridge/src/host_admission.xsh:1-12`, `tools/subagent-bridge/src/xfx_worker.xsh:517-518` |
| usr | One bridge state directory per repository | `tools/subagent-bridge/src/lane_git.xsh:112-115` derives `<git-common-dir>/../.work/worker-bridge`; `tools/subagent-bridge/src/lane_git.xsh:94-108` keeps the worktree gate |
| usr | Bridge owner identity and generation fencing (existing MCP owner, not XD) | `tools/subagent-bridge/src/owner_endpoint.xsh:77-81`, `tools/subagent-bridge/src/owner_endpoint.xsh:110-142`, `tools/subagent-bridge/src/mcp.xsh:713`, `docs/verification/xd-d6-usr-evidence-2026-12-26.md:624-626` |
| usr | One supervisor process per turn, one worker child | `tools/subagent-bridge/src/xfx_worker.xsh:611-677` starts one `fx_acp_supervisor` per turn; `tools/subagent-bridge/src/fx_acp_supervisor.xsh:1279-1282` spawns one child |
| usr | Per-launch loopback provider proxy or subscription broker child | `tools/subagent-bridge/src/xfx_worker.xsh:506-559` starts the broker child and `:480-488` stops and unlinks it; `tools/subagent-bridge/src/xfx_provider_proxy.xsh:211-225` listens on loopback for that launch only |
| XFX | Turn loop, reducer, model request, tools, transcript | `xfx src/turn/step.xsh:1-43` (phase/config/effect reducer), `xfx src/turn/runtime.xsh:1-30` ("one submission and effect loop for every presentation"), `xfx src/turn/exec.xsh:1-20`, `xfx src/provider/client.xsh:111-153`, `xfx src/provider/client.xsh:180-201`, `xfx src/tools/read.xsh:1-20`, `xfx src/permission/rules.xsh:16-43`, `xfx src/session/checkpoint.xsh:1-20`, `xfx src/session/observe.xsh:1-15`, `xfx src/acp/server.xsh:584`, `xfx src/main.xsh:1-37` |
| XFX optional XD driver | Library module, one owner process per `drive` call, conversation stays in XFX | `xfx integrations/xd/src/xd_driver.xsh:1-27`, `xfx integrations/xd/src/xd_driver.xsh:986-1073`, `xfx docs/d4-xd-driver.md:1-28` |
| XD | Durable tasks, one store owned by one process, storage and recovery | Not in this checkout. Recorded statements: `docs/xfx-xd-state.md:210-242`, `docs/verification/xd-d6-usr-evidence-2026-12-26.md:10-13`, `docs/verification/xd-d6-usr-evidence-2026-12-26.md:576`, and the wave-3 XD captain facts below |

## 2. No second coordinator, duplicated agent loop or new daemon

**One admission and claims path in usr.** `worker_start.start` requires a clean
linked worktree, computes the tier routes from policy, drafts the record,
settles stale holders, claims the worktree lease and only then calls
`worker_routes.admit` (`tools/subagent-bridge/src/worker_start.xsh:125-149`);
`worker_routes.admit` is the single place that walks the ordered route ladder
(`tools/subagent-bridge/src/worker_routes.xsh:184-205`). Owner identity and
generation belong to the existing bridge MCP owner endpoint (`mcp.xsh`
`serve`, `owner_endpoint.xsh:110-142`);
`docs/verification/xd-d6-usr-evidence-2026-12-26.md:576` records that usr never
talks to XD directly and the durable owner is launched separately, and `:626`
records that durable wakeup/claim recovery is XD-owned and usr exposes no
second coordinator. The isolated D6 fixture runs the real bridge CLI (`start`,
`status`, `cancel`) against a namespace repository and asserts the production
bridge journal, source policy and harnesses are unchanged
(`tools/xfx-adoption-d6/fixture.xsh:114-116`, `:162-291`,
`tools/xfx-adoption-d6/test.xsh:204-222`); no second coordinator is introduced.
`tools/xfx-adoption/qualify.xsh:1-6`, `:180-285` and `:427-478` is a read-only
ledger evidence checker, not a runtime coordinator.

**One agent loop in XFX.** The turn loop and reducer live only in
`xfx src/turn/step.xsh:1-43` and `xfx src/turn/runtime.xsh:1-30`, with effect
execution in `xfx src/turn/exec.xsh:1-20`; CLI (`main.xsh:1-37`), ACP
(`acp/server.xsh:584`) and TUI (`tui/app.xsh:214`) are presentations over the
same loop. usr's ACP supervisor only speaks the ACP protocol to the one child
(`fx_acp_supervisor.xsh:1279-1282`); it does not decide tools, model calls or
transcript state. The optional XD driver imports `turn.step`, `turn.exec` and
`session.checkpoint` and maps XFX reducer actions to XD moves
(`xfx integrations/xd/src/xd_driver.xsh:16-22`, `xfx docs/d4-xd-driver.md:10-18`);
conversation and reducer state stay in the XFX checkpoint store and XD holds
only a small reference and compact receipts (`xfx docs/d4-xd-driver.md:20-26`,
`xfx integrations/xd/src/xd_driver.xsh:1-14`). That is one agent loop with a
durable task adapter, not a duplicated loop. Nothing in `xfx src/` imports usr
or xd; `xd.*` imports appear only in the optional `integrations/xd` module and
its fixture (`xfx docs/d4-xd-driver.md:3`), and no `usr` import exists
anywhere in the XFX tree.

**No daemon.** usr's bridge is a foreground CLI/MCP process; its listening
sockets are the existing per-repository MCP owner endpoint
(`owner_endpoint.xsh:127-142`, `mcp.xsh:568`, `mcp.xsh:713`) and the per-launch
loopback provider proxy (`xfx_provider_proxy.xsh:211-225`), both bound to the
lifetime of the process that runs the command. The subscription broker is a
per-launch loopback child started with the turn and stopped, with its key
unlinked, at teardown (`xfx_worker.xsh:506-559`, `:480-488`);
`fx_acp_supervisor.xsh:1109-1117` also cleans the key on exit. XFX has no
service: `net.listen` appears only for the transient login callback
(`xfx src/subscription/auth.xsh:802`), the per-launch subscription broker
(`xfx src/subscription/broker.xsh:315`) and the loopback provider in the D4
fixture (`xfx integrations/xd/tests/driver.xsh:1116`); ACP is stdio
(`xfx src/acp/server.xsh:584`) and the TUI is interactive
(`xfx src/tui/app.xsh:214`). The optional XD driver's `drive` loop is one
owner process per call holding the session `writer-<session>.lock`
(`xfx integrations/xd/src/xd_driver.xsh:987-999`); when `store_path` is set it
opens the XD gate socket and parks an idle owner until the gate wakes it
(`:993-1027`), which is the separately launched owner process described in the
usr contract (`docs/xfx-xd-state.md:223-239`), not a usr-started daemon and not
wired into usr yet. `tools/xfx-adoption-d6` starts no XD owner or service: its
fake `xfx acp` only writes the candidate state marker files
(`tools/xfx-adoption-d6/fixture.xsh:45-61`, asserted at
`tools/xfx-adoption-d6/test.xsh:220-221`).

**XD side (recorded).** The in-tree boundary records xd as inspect/steer only
(no daemon, server or `run`), one SQLite store owned by one process at a time
with kernel lock and generation fencing, no model/prompt/tool/permission
semantics in xd, and no imports of xfx or usr (`docs/xfx-xd-state.md:210-242`,
`docs/verification/xd-d6-usr-evidence-2026-12-26.md:10-13`, `:576`, `:626`); the
ledger's XD-12 note also records the external xd `docs/charter.md`,
`docs/design.md` §Ownership, `docs/xfx-boundary.md` line 127 and
`docs/d7-proposal.md` lines 9-10 statements. The D4 driver keeps task input to
`{v, session, home}`, with no prompts, provider URLs, models, tool output or
credentials entering XD values (`xfx docs/d4-xd-driver.md:18`, `:22-26`).

## 3. D7 proposal content reviewed (XD-09 note, not flipped)

This review also read the D7 promotion proposal in
[D7 pilot evidence](xfx-xd-d7-pilot-2026-12-26.md): the owner decision at
`:11-15`, pins at `:17-47`, step 1 live attempt and quota block at `:64-100`,
step 2 runs A/B/C at `:102-200`, native `worker_rollback` at `:158-181`, the
not-proven/open list at `:202-220` and reproduction/rollback at `:222-279`.
The boundary in that proposal matches the code split above: usr owns
admission, leases and rollback, XFX owns the turn, and the XD durable owner is
not wired into usr. XD-09 still lacks the principal's D7 promotion answer
(G6/G7), so it stays `pending`; this record is only the independent read of the
proposal content.

## 4. Residual notes and limits

- **XD source not checked out here.** `/Users/josh/repos/xd` is absent on this
  host. The XD ownership statements above rest on the recorded in-tree
  evidence (`docs/xfx-xd-state.md`, `docs/verification/xd-d6-usr-evidence-2026-12-26.md`)
  and the wave-3 XD captain facts: xd is inspect/steer only with no
  daemon/server/run; one SQLite store with one owning process at a time,
  kernel lock plus generation fencing; no model, prompt, tool or permission
  semantics; no imports of xfx or usr. An XD checkout was not available to
  re-verify those statements directly.
- **XD driver not yet selected by usr.** The usr bridge keeps claims, leases and
  sandboxing and has no second coordinator, but it does not yet select the xd
  driver end to end (`docs/xfx-xd-state.md:236-239`; XD-01/XD-02 stay pending).
  The optional driver's idle gate socket is therefore not exercised from usr.
- **OS-boundary credential residual is orthogonal.** The same-uid credential
  store boundary recorded under CG-03
  (`docs/verification/xfx-xd-retirement-2026-12-26.md:81`,
  `xfx docs/x6-chatgpt-subscription.md:36-46`) concerns filesystem isolation of
  XFX credentials and does not add a coordinator, loop or daemon.
- **Read-only scope.** This review read code and documents; it did not run the
  live provider or re-run `check:xfx-adoption-d6` / `check:bridge-xfx-worker`
  (the checks cited by the XD-12 pass row).

## 5. Verdict

APPROVE for XD-12. usr owns policy, admission, claims and leases; XFX owns the
model request, tools, transcript and single turn loop; XD owns durable tasks,
storage and recovery; there is no second coordinator, duplicated agent loop or
new daemon. The XD-12 row can move to `pass` with this record cited.
