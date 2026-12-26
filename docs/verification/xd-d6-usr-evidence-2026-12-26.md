# XD D6 usr-side contract and isolated namespace inputs (2026-12-26)

Frozen usr-side input for the D6 controlled fleet pilot and later XR-7 review,
at usr revision `1ec3e4215d4f5e2a60fc29f5590baead0e47f243` on branch
`feat/a2-durable`. This document freezes what the real usr subagent-bridge
admits, stores, leases and journals so XD and XFX can build against it without
reading usr internals. It does not change any route, default or pin.

Agreed boundary: `xfx acp` over stdio is the D6 worker entrypoint, using the
same ACP contract usr already drives for FX in
`tools/subagent-bridge/src/fx_acp_supervisor.xsh`. An optional XD durable owner
(`xfx.turn xd tasks`) is a separately launched owner process, never an ACP flag,
and usr never talks to `xd` directly. Canonical state is
`~/.local/state/xfx` and `~/.local/state/xd`, overridable with
`XFX_STATE_HOME` and `XD_STATE_HOME`.

## 1. Usr admission, claim, lease and owner contract

### 1.1 Admission and the typed route ladder

A new worker is admitted only through the subagent-bridge CLI/MCP commands,
never by writing records. `worker_start.start` requires a clean linked worktree
immediately under `<repo>/.work/wt/`, computes the tier route list from
`harnesses.json`, drafts the record, requires `scope.base_revision == HEAD`,
settles any stale holder, claims the worktree lease, saves the record, and only
then asks `worker_routes.admit` to start the first serving route
(`tools/subagent-bridge/src/worker_start.xsh:125`). The worktree gate is
`tools/subagent-bridge/src/lane_git.xsh:94`; state lives in
`<repo>/.work/worker-bridge` derived from `git --git-common-dir`
(`tools/subagent-bridge/src/lane_git.xsh:112`), created private only when the
repository ignores it (`tools/subagent-bridge/src/lane_git.xsh:118`).

The typed policy at this revision (`tools/policy/policy_data.xsh`) defines
switches (`:4`), tiers `scout`, `mechanic`, `worker`, `expert` (`:115`), FX
providers `opencode-go` and `gateway` (`:18`), the `FxPin` pin with
`runtimeVersion` (`:41`), the `LadderPlan` where the FX gateway route follows
FX OpenCode Go (`:47`), and the `AdmissionPlan` `CodexLast` / `PiOnly` (`:51`).
`FX_WORKER_RUNTIME_VERSION` is `0.0.21` (`tools/policy/policy_data.xsh:193`) and
the platform binary digests and shells are `FX_TARGETS`
(`tools/policy/policy_data.xsh:194`). `fx_worker_enabled` requires the `fx`,
`opencode-go` and `fx-worker` switches (`tools/policy/policy_data.xsh:322`);
`routes_of` expands `fx-fallback` to FX OpenCode Go, FX gateway, Codex, then
the Pi OpenCode Go, Pi Token Pass and Pi OpenRouter routes
(`tools/policy/policy_data.xsh:346`); `fx_pin` and `fx_gateway_pin` derive the
tier pins (`tools/policy/policy_data.xsh:359`).

Current `harnesses.json` enables `subagent-bridge`, `claude`, `codex`, `pi`,
`opencode-go`, `fx`, `fx-worker`, `openrouter` and `vercel-token-pass`; it
leaves `codex-bridge-worker` false (`harnesses.json:1`). Therefore the current
default for `scout`, `mechanic` and `worker` is FX OpenCode Go first, then FX
gateway (when the Token Pass key resolves), then Pi OpenCode Go, Pi Token Pass
and the terminal OpenRouter route; `expert` is Pi-only at Max
(`tools/policy/policy_data.xsh:334`, `tools/policy/policy_data.xsh:350`).
Bridge refusals happen before launch: `worker_routes.admit` checks the
exhaustion store, serving state, contributor restrictions and OpenRouter
preflight, and returns `No enabled route could take the worker` without
starting anything when nothing serves (`tools/subagent-bridge/src/worker_routes.xsh:169`).

### 1.2 Session record (`usrw_*.json`)

One JSON file per session lives at
`<repo>/.work/worker-bridge/<session-id>.json`, mode `0600`, written atomically
(`tools/subagent-bridge/src/worker_record.xsh:82`). Session IDs match
`^usrw_[a-f0-9-]{36}$` and are minted as `usrw_<uuid>`
(`tools/subagent-bridge/src/session_record.xsh:55`,
`tools/subagent-bridge/src/worker_start.xsh:89`). Decoding accepts schema
versions 2–5 (`tools/subagent-bridge/src/session_record.xsh:348`); the initial
draft uses schema 5 (`tools/subagent-bridge/src/worker_start.xsh:91`), and
saving writes schema 5 for `codex-last`/`pi-only` plans and schema 3 for
`fx-fallback` (`tools/subagent-bridge/src/worker_record.xsh:85`). In the
current default `fx-worker` configuration the stored plan is `fx-fallback`, so
the persisted record is schema 3.

Required and meaningful members:

| Member | Contract and source |
| --- | --- |
| `id`, `cwd`, `title`, `task`, `tier` | `id` must equal the filename; `cwd` is the lane worktree; title ≤ 100, task ≤ 32000; tier in `TIERS` (`tools/subagent-bridge/src/session_record.xsh:348`). |
| `scope` | Exactly `base_revision`, `writable_paths`, `acceptance_proof`, `attempt_limit`, `stop_on`; scopes are read-only only for `scout`, writers need non-empty unique relative paths, `attempt_limit` is 1 or 2 (`tools/subagent-bridge/src/session_record.xsh:239`, `tools/subagent-bridge/src/session_record.xsh:41`). Its `base_revision` must be 40 lowercase hex and equal lane `HEAD` at admission. |
| `plan` | `plan_of` accepts `leaf`, `fx-fallback`, `codex-last`, `pi-only`; an `fx-fallback` record has `fx`, `fxGateway`, `codex`, `pi` (`tools/subagent-bridge/src/session_record.xsh:139`). With FX enabled, `worker_routes.plan` writes `fx-fallback` (`tools/subagent-bridge/src/worker_routes.xsh:38`). |
| `attempts` | Required non-negative integer in the record; first turn is 1 (`tools/subagent-bridge/src/session_record.xsh:371`, `tools/subagent-bridge/src/worker_routes.xsh:159`). Additional counters are `continuations`, `steers`, and `attempt_extensions` (lifetime cap 2) (`tools/subagent-bridge/src/session_record.xsh:273`). |
| `execution` | `kind: process` with `executor` (`fx` or `codex`; Pi is rejected as a process execution, `tools/subagent-bridge/src/session_record.xsh:196`), `selection`, and `run {pid, output, errors, started_at, proc_start}`; `kind: pi` with `session_id`; `kind: transition` with `to` and optional `previous_run`/`pi_id` (`tools/subagent-bridge/src/session_record.xsh:191`, `tools/subagent-bridge/src/worker_record.xsh:62`, `tools/subagent-bridge/src/worker_record.xsh:72`). The selected target must remain in the admitted plan (`tools/subagent-bridge/src/session_record.xsh:366`). |
| `execution.selection` | FX selection carries `{provider, model, effort, runtimeVersion}` (extra keys are not rejected); `fx_target` does not itself restrict the provider, while `fx_worker_target` (the `codex-last` path) and admission-time `fx_worker.checked` require `opencode-go` or `gateway`; runtime matches `^\d{1,4}\.\d{1,4}\.\d{1,4}$`, banned models are refused (`tools/subagent-bridge/src/session_record.xsh:99`, `tools/subagent-bridge/src/session_record.xsh:108`, `tools/subagent-bridge/src/fx_worker.xsh:28`, `tools/subagent-bridge/src/fx_worker.xsh:86`, `tools/subagent-bridge/src/session_record.xsh:38`). Pi selection is `{providerID, id, variant}` (`tools/subagent-bridge/src/session_record.xsh:114`); Codex selection is `{model, effort}`. |
| `lane_branch`, `admitting_parent` | Optional; branch limit 1024 (`tools/subagent-bridge/src/session_record.xsh:373`); parent is one line, ≤ 256 chars, not `"unknown"` (`tools/subagent-bridge/src/session_record.xsh:336`). `USR_BRIDGE_PARENT_ID` sets it at admission (`tools/subagent-bridge/src/worker_start.xsh:73`). |
| `owner` | Optional `{owner_id, owner_generation}`; owner ID is UUID, generation ≥ 1 (`tools/subagent-bridge/src/session_record.xsh:326`). MCP admits set it from `USR_BRIDGE_OWNER_ID`/`USR_BRIDGE_OWNER_GENERATION` (`tools/subagent-bridge/src/worker_control.xsh:223`, `tools/subagent-bridge/src/worker_start.xsh:96`); CLI admissions have no owner and their jobs are not controllable through an owner endpoint until `worker_handoff`. |
| `cancel_requested` | Optional boolean; absent decodes as false (`tools/subagent-bridge/src/session_record.xsh:374`). Set before signaling a cancel/interrupt attempt (`tools/subagent-bridge/src/worker_control.xsh:296`). |
| `fallback_reason`, `fallback_detail`, `fallback_blocked` | Optional notes; bounded 32000 (`tools/subagent-bridge/src/session_record.xsh:266`). A route fallback records reason/detail; a refused fallback records `fallback_blocked` (`tools/subagent-bridge/src/worker_status.xsh:39`). |
| `pending_steer`, `last_steer` | Optional steer intent/outcome; phases `signaling` or `relaunching`, caller PID > 0, previous output, optional `request_id`/`planned_run`; outcome `completed` or `failed` (`tools/subagent-bridge/src/session_record.xsh:289`, `tools/subagent-bridge/src/session_record.xsh:313`). |
| `command_run`, `backend` | Written by `save` as compatibility repeats: `command_run` copies the process run, `backend` is the current executor or transition marker (`tools/subagent-bridge/src/worker_record.xsh:82`, `tools/subagent-bridge/src/session_record.xsh:388`). |

Sanitized sample from the isolated fixture (`tools/xfx-adoption-d6/`), with
host paths replaced by placeholders and volatile identifiers canonicalized:

```json
{
  "schema_version": 3,
  "id": "usrw_11111111-1111-4111-8111-111111111111",
  "cwd": "<namespace>/home/repository/.work/wt/lane",
  "title": "Lane",
  "task": "D6 isolated fixture task\n",
  "tier": "worker",
  "lane_branch": "lane-a",
  "admitting_parent": "xd-d6-fixture",
  "backend": "fx",
  "attempts": 1,
  "scope": {
    "base_revision": "0123456789abcdef0123456789abcdef01234567",
    "writable_paths": ["src/"],
    "acceptance_proof": "fixture bounded worker meets its acceptance",
    "attempt_limit": 1,
    "stop_on": "scope expansion; new dependency"
  },
  "plan": {
    "kind": "fx-fallback",
    "fx": {"provider": "opencode-go", "model": "deepseek-v4.1-flash", "effort": "high", "runtimeVersion": "0.0.21"},
    "fxGateway": {"provider": "gateway", "model": "deepseek/deepseek-v4.1-flash-1214", "effort": "high", "runtimeVersion": "0.0.21"},
    "codex": {"model": "gpt-6.1-terra", "effort": "high"},
    "pi": [
      {"providerID": "opencode-go", "id": "deepseek-v4.1-flash", "variant": "high"},
      {"providerID": "vercel-ai-gateway", "id": "deepseek/deepseek-v4.1-flash-1214", "variant": "high"},
      {"providerID": "openrouter", "id": "deepseek/deepseek-v4.1-flash-1214", "variant": "high"}
    ]
  },
  "execution": {
    "kind": "process",
    "executor": "fx",
    "selection": {"provider": "opencode-go", "model": "deepseek-v4.1-flash", "effort": "high", "runtimeVersion": "0.0.21"},
    "run": {
      "pid": 12345,
      "output": "<state>/<nonce>.fx.json",
      "errors": "<state>/<nonce>.fx.json.stderr",
      "started_at": "2026-12-26T00:00:00.000Z",
      "proc_start": "<kernel start time or null>"
    }
  },
  "command_run": {
    "pid": 12345,
    "output": "<state>/<nonce>.fx.json",
    "errors": "<state>/<nonce>.fx.json.stderr",
    "started_at": "2026-12-26T00:00:00.000Z",
    "proc_start": "<kernel start time or null>"
  }
}
```

Optional members appear only when their condition holds: an MCP-owned session
adds `"owner": {"owner_id": "<uuid>", "owner_generation": 1}`; a cancelled or
interrupted session adds `"cancel_requested": true`; a steer or extension adds
`pending_steer`, `last_steer` or `attempt_extensions`. Timestamps are ISO UTC
written by `records.iso` (`tools/subagent-bridge/src/json_record.xsh:89`); run
identity `run_id` is `run_` plus 32 hex of the sha256 over the canonical
selection/run/attempts/continuations/steers text
(`tools/subagent-bridge/src/session_run.xsh:50`).

### 1.3 Worktree lease, session lock and state layout

The real state layout under `<repo>/.work/worker-bridge` at this revision is:

- `<repo>/.work/worker-bridge/<session-id>.json` — session record, mode 0600,
  atomic replace (`tools/subagent-bridge/src/worker_record.xsh:90`).
- `<repo>/.work/worker-bridge/<session-id>.json.lock` — session operation lock,
  JSON `{pid, proc_start, token}` mode 0600, hard-link acquisition, a lock whose
  holder has provably ended is reclaimed, a live holder is never displaced
  (`tools/subagent-bridge/src/session_lock.xsh:49`; used by
  `tools/subagent-bridge/src/worker_session.xsh:135`).
- `<repo>/.work/worker-bridge/.active-worktree-<sha256(cwd)>/` — **the worktree
  lease directory**, mode 0700, containing `owner.json` mode 0600 with exactly
  `{version: 1, cwd, session_id}` (`tools/subagent-bridge/src/worktree_lease.xsh:11`,
  `tools/subagent-bridge/src/worktree_lease.xsh:33`). There is no `leases/`
  subdirectory at this revision; if the pilot setup expects one, use this
  actual direct path. `claim` uses exclusive directory creation; `holder`
  rejects damaged, symlinked or mismatched leases; `release` removes only the
  lease whose recorded session matches (`tools/subagent-bridge/src/worktree_lease.xsh:16`,
  `tools/subagent-bridge/src/worktree_lease.xsh:62`). The lease outlives the
  worker process so a crash cannot free an in-use worktree; it is released when
  an ended session is settled (`tools/subagent-bridge/src/session_settle.xsh:10`)
  or explicitly cancelled (`tools/subagent-bridge/src/worker_control.xsh:265`).
- `<repo>/.work/worker-bridge/owner/` — mode 0700 owner endpoint directory,
  discovery files, sockets, generation files and per-owner command journals
  (below).
- `<repo>/.work/worker-bridge/exhaustion.json` and its lock — shared provider
  exhaustion store (`tools/subagent-bridge/src/exhaustion.xsh`), not a lease.
- Per-run output lives beside the record: `<nonce>.fx.json` (supervisor
  receipt), `.job.json` (launch record), `.native.json` (native session
  identity), `.acp.log`, `.events.ndjson`, `.stderr`, and the private
  `<nonce>.fx-home/` directory holding `settings.json` (0600), `hooks.json`
  (0600, writer only), optional secret file, and `sessions/v2/` (`tools/subagent-bridge/src/fx_worker.xsh:203`,
  `tools/subagent-bridge/src/fx_worker.xsh:185`). Supervisors write receipts
  atomically to a temp file then rename, mode 0600
  (`tools/subagent-bridge/src/fx_supervision.xsh:191`).

### 1.4 Owner endpoint and command journal

A long-lived `subagent-bridge mcp` process owns a repository's jobs. On start it
takes a fresh random UUID `owner_id` and an incremented `owner_generation`
(`tools/subagent-bridge/src/mcp.xsh:707`) through
`owner_endpoint.take_generation`, which holds `owner/generation.flock` and the
compatibility `owner/generation.lock` directory and persists
`owner/generation.json` as `{"generation": n}` mode 0600
(`tools/subagent-bridge/src/owner_endpoint.xsh:110`). `owner_prepare.xsh`
resolves the repository state directory and takes that generation before the
MCP process opens the endpoint (`tools/subagent-bridge/src/owner_prepare.xsh:7`).

Per-owner files under `<state>/owner/`:

- `<owner_id>/commands.jsonl` — append-only journal, mode 0600, member order
  `type, command_id, method, request_hash, owner_id, owner_generation, target,
  receipt, recorded_at` (`tools/subagent-bridge/src/owner_endpoint.xsh:17`,
  `tools/subagent-bridge/src/owner_endpoint.xsh:212`). `admitted` entries are
  written once before an effect (with `target`); `result` entries after it
  (with `receipt` and `recorded_at`) (`tools/subagent-bridge/src/owner_endpoint.xsh:220`,
  `tools/subagent-bridge/src/owner_endpoint.xsh:225`).
- `<owner_id>.json` — discovery file mode 0600 with member order
  `owner_protocol` (1), `owner_id`, `owner_generation`, `pid`, `proc_start`,
  `socket`, `capabilities` (`["status", "steer", "interrupt", "resume"]`)
  (`tools/subagent-bridge/src/owner_endpoint.xsh:16`,
  `tools/subagent-bridge/src/owner_endpoint.xsh:128`).
- `<owner_id>.sock` — Unix socket mode 0600 named by the discovery file
  (`tools/subagent-bridge/src/owner_endpoint.xsh:53`). The client validates
  protocol, owner ID, positive generation/pid, non-empty socket, capabilities
  list (`tools/subagent-bridge/src/owner.xsh:95`). Clean shutdown removes the
  socket and discovery file and leaves the journal
  (`tools/subagent-bridge/src/owner_endpoint.xsh:145`).

Owner protocol 1 methods (`tools/subagent-bridge/src/owner_endpoint.xsh:18`):

- `hello` → `{owner_protocol: 1, owner_id, owner_generation, capabilities}`.
- `jobs` → read-only list of owned jobs `{job_id, run_id, owner_generation,
  state}` (`tools/subagent-bridge/src/owner_endpoint.xsh:285`).
- `status {target}` → read-only full status for the current run; target is
  `{job_id, run_id, owner_generation}` (`tools/subagent-bridge/src/owner_endpoint.xsh:298`).
- `steer {target, command_id, note}`, `interrupt {target, command_id}`,
  `resume {target, command_id, feedback}` → controlled commands through the
  existing worker lifecycle (`tools/subagent-bridge/src/owner_endpoint.xsh:201`,
  `tools/subagent-bridge/src/worker_control.xsh:57`,
  `tools/subagent-bridge/src/worker_control.xsh:182`,
  `tools/subagent-bridge/src/worker_control.xsh:325`).
- `command {command_id}` → read-only lookup across every owner's journal under
  the repository; returns the recorded receipt, `pending` if in flight, or
  `{receipt: "rejected", reason: "unknown-command"}`
  (`tools/subagent-bridge/src/owner_endpoint.xsh:236`,
  `tools/subagent-bridge/src/owner_endpoint.xsh:325`).

Targets are strict (`{job_id, run_id, owner_generation}` only,
`tools/subagent-bridge/src/owner_endpoint.xsh:176`). A mismatch — wrong owner
generation, unowned job, non-latest run ID — returns
`{receipt: "rejected", reason: "stale-target"}`; terminal state is not itself
stale (`tools/subagent-bridge/src/owner_endpoint.xsh:272`,
`tools/subagent-bridge/src/owner_endpoint.xsh:279`). `run_id` changes on
resume/fallback/steer launches (`tools/subagent-bridge/src/session_run.xsh:50`).

Receipts are strictly `{receipt: "accepted", command_id}`,
`{receipt: "rejected", reason}`, `{receipt: "pending", command_id}`, or
`{receipt: "uncertain", command_id}` (`tools/subagent-bridge/src/owner_effect.xsh:37`,
`tools/subagent-bridge/src/owner_endpoint.xsh:232`). A duplicate `command_id`
with the same request hash returns the recorded receipt without a second
effect; a different hash/method returns `command-id-conflict`
(`tools/subagent-bridge/src/owner_endpoint.xsh:363`). A `command_id` must be
non-empty, ≤ 128 chars and contain no `/`, `\` or NUL
(`tools/subagent-bridge/src/owner_endpoint.xsh:170`). If the journal holds
`admitted` without `result`, lookup resolves to `uncertain` and never replays
it, including after a restart (`tools/subagent-bridge/src/owner_endpoint.xsh:236`,
`tools/subagent-bridge/src/owner_endpoint.xsh:363`). `outcome` reports
`uncertain` whenever admission cannot be disproved, including an unreadable
journal (`tools/subagent-bridge/src/owner_endpoint.xsh:375`,
`tools/subagent-bridge/src/owner_endpoint.xsh:385`).

The MCP process passes `USR_BRIDGE_OWNER_ID` and `USR_BRIDGE_OWNER_GENERATION`
to its child calls (`tools/subagent-bridge/src/mcp.xsh:95`), stores
`{owner_id, owner_generation}` in newly admitted records, and only lists or
serves jobs whose recorded owner matches its own ID and generation
(`tools/subagent-bridge/src/owner_endpoint.xsh:267`). The owner client CLI
`subagent-bridge owner ...` is the supported control surface; CLI worker
commands never become owners (`tools/subagent-bridge/src/owner.xsh:143`).
`worker_handoff` rebinds a session to the current owner only when the recorded
owner process is no longer active; it refuses while that owner runs
(`tools/subagent-bridge/src/worker_control.xsh:235`). Discovery liveness is
checked by reading the recorded owner discovery file and matching the process
start identity (`tools/subagent-bridge/src/session_snapshot.xsh:348`).

### 1.5 Cancel and result fields

`worker_cancel` / CLI `cancel` never touches the worktree or branch. For a
blocked partial-work or blocked-admission state `let_go` records
`cancel_requested: true` and releases the lease; for
`unknown_or_interrupted` `settle_unclear` releases only when no recorded
process is live and the worktree has no uncommitted changes, otherwise it
keeps the lease and names why; otherwise `stop` records `cancel_requested`
before signaling the verified process group
(`tools/subagent-bridge/src/worker_control.xsh:265`,
`tools/subagent-bridge/src/worker_control.xsh:282`,
`tools/subagent-bridge/src/worker_control.xsh:296`,
`tools/subagent-bridge/src/worker_control.xsh:312`). Signaling uses
`process_table.terminate`, which requires a live process whose recorded start
time, working directory and command name prove identity; otherwise it refuses
(`tools/subagent-bridge/src/process_table.xsh:115`). FX cancel asks the
supervisor process to stop (`tools/subagent-bridge/src/fx_worker.xsh:239`);
the ACP supervisor sends `session/cancel` for the open session, waits up to
`CANCEL_WAIT_MS` for a response, then closes stdin and terminates the process
tree (`tools/subagent-bridge/src/fx_acp_supervisor.xsh:585`,
`tools/subagent-bridge/src/fx_acp_supervisor.xsh:1030`). The supervisor's
receipt records `reason` (`cancelled` for that path), `stop_reason`,
`termination: "verified"` or `"unverified"`, session ID, usage, permission
count and policy violation (`tools/subagent-bridge/src/fx_acp_supervisor.xsh:441`,
`tools/subagent-bridge/src/fx_acp_supervisor.xsh:1074`).

`worker_status` returns `session_id`, `backend`, `tier`, `model`, `effort`,
`state`, `attention`, `acceptance_claim`, `changed_paths`,
`out_of_scope_paths`, `head_unchanged`, `head_on_lane`, `commits_since_base`,
`last_assistant_text` (tail 5000), `error`, `usage`, `pid`, `tool`,
`owner_id`, `owner_generation`, `owner_active`, `fallback_*`, steer fields,
`run_deadline_ms` and `run_step_limit` (`tools/subagent-bridge/src/worker_report.xsh:33`).
FX receipts are decoded only when schema 2, transport `acp`, nonce,
supervisor PID, usage fields and `termination: "verified"` all match; otherwise
the outcome is `failed` or `unknown_or_interrupted`, never success
(`tools/subagent-bridge/src/fx_run.xsh:116`,
`tools/subagent-bridge/src/fx_run.xsh:160`). Interactive permission denial maps
to `failed` with the blocked message; pin mismatch maps to `failed` before
prompting; `end_turn` requires a bound native session
(`tools/subagent-bridge/src/fx_run.xsh:130`).

### 1.6 ACP worker execution and the wrapper/environment surface

The FX execution chain at this revision:

1. `fx_worker.start` resolves the binary as literally
   `$HOME/.local/bin/fx`; there is no binary path or runtime selector on
   `worker_start` (`tools/subagent-bridge/src/fx_worker.xsh:65`). Availability
   requires the switches, a non-banned model, provider in `["opencode-go",
   "gateway"]`, a Token Pass key for `gateway`, an executable pinned shell, a
   SHA-256 match with `FX_TARGETS`, and `--version` stdout exactly equal to
   `FX_WORKER_RUNTIME_VERSION` (`tools/subagent-bridge/src/fx_worker.xsh:73`,
   `tools/subagent-bridge/src/fx_worker.xsh:82`). The gateway route resolves
   the dedicated Token Pass key and writes it to a mode-0600 file passed as
   `AI_GATEWAY_API_KEY`; callers' credentials are otherwise stripped
   (`tools/subagent-bridge/src/provider_access.xsh:57`,
   `tools/subagent-bridge/src/fx_worker.xsh:214`).
2. Admission requires the worktree beneath the user's home
   (`tools/subagent-bridge/src/fx_worker.xsh:128`), writes a private
   `FX_HOME/settings.json` with `permission` (`*` deny, read/glob/grep allow,
   edit allow, bash/shell/terminal ask for writers and deny for scouts,
   subagent/toolbox/web_fetch/web_search deny), `experimental.hooks: true`
   for writers, and `hooks.json` copied from `dotfiles/base/.fx/hooks.json`;
   it runs `fx hook trust --json` and fails closed if that command fails
   (`tools/subagent-bridge/src/fx_worker.xsh:98`,
   `tools/subagent-bridge/src/fx_worker.xsh:171`,
   `tools/subagent-bridge/src/fx_worker.xsh:185`). The hook runs
   `$HOME/.local/bin/usr-hook shellrule` with a 5-second timeout
   (`dotfiles/base/.fx/hooks.json:9`).
3. The child gets `env_clear: true` with only `HOME`, `PATH` (caller PATH
   plus `$HOME/.local/bin`, absolute-only), `SHELL`, `FX_AUTO_UPGRADE=0`,
   `FX_DISABLE_KEYCHAIN=1`, `FX_HERDR=0`, `FX_SOUND=off`, `FX_MAX_AGENT_STEPS`,
   `USR_SCOPED_WORKER=1`, `GIT_EDITOR=:`, `GIT_SEQUENCE_EDITOR=:`,
   `GIT_MERGE_AUTOEDIT=no`, `FX_HOME`, and `TMPDIR` (the bridge state
   directory); secrets are added only as paths in `env_files`
   (`tools/subagent-bridge/src/fx_worker.xsh:56`,
   `tools/subagent-bridge/src/fx_worker.xsh:211`,
   `tools/subagent-bridge/src/provider_access.xsh:160`). **The caller's
   `XFX_STATE_HOME` and `XD_STATE_HOME` do not pass through this whitelist.**
4. The supervisor launches `[executable, "acp", "--provider", P, "--model", M,
   "--effort", E, "--log-file", L]` in the worktree via `xsh_program.argv` and
   the host-admission wrapper (`tools/subagent-bridge/src/fx_worker.xsh:223`,
   `tools/subagent-bridge/src/xsh_program.xsh:6`,
   `tools/subagent-bridge/src/host_admission.xsh:82`). The job record written
   for the supervisor includes `nonce`, `cwd`, `fxHome`, `output`, `errors`,
   `prompt`, `selection`, `executable`, `args`, `acp_log`, `events`,
   `ungated_tools`, `approve_shell`, `mcp_servers`, `env`, `env_files`,
   `wallMs` (14400000), `deadlineAt`, `maxSteps` (1000), and `exhaustion`
   (`tools/subagent-bridge/src/fx_worker.xsh:203`,
   `tools/subagent-bridge/src/fx_worker.xsh:22`).
5. ACP handshake (`tools/subagent-bridge/src/fx_acp_supervisor.xsh:841`):
   `initialize` with protocolVersion 1 expects `result.agentInfo.version` to
   equal the admitted runtimeVersion exactly or the run stops with
   `protocol` (`tools/subagent-bridge/src/fx_acp_supervisor.xsh:849`); then
   `session/new` (or `session/resume` with the recorded ID) with `cwd` and
   `mcpServers` (`tools/subagent-bridge/src/fx_acp_supervisor.xsh:861`). The
   returned `sessionId` must match `^[a-zA-Z0-9_-]{1,128}$`
   (`tools/subagent-bridge/src/fx_acp_supervisor.xsh:21`,
   `tools/subagent-bridge/src/fx_acp_supervisor.xsh:883`); it is published to
   `<output>.native.json` with nonce, supervisor PID and child PID
   (`tools/subagent-bridge/src/fx_acp_supervisor.xsh:890`). `configOptions`
   must report `provider`, `model` and `effort` current values exactly equal
   to the admitted selection or the run stops with `pin_mismatch`
   (`tools/subagent-bridge/src/fx_acp_supervisor.xsh:900`). The session log is
   read from `<FX_HOME>/sessions/v2/<sessionId>/log.jsonl` for accounting and
   exhaustion (`tools/subagent-bridge/src/fx_acp_supervisor.xsh:948`,
   `tools/subagent-bridge/src/fx_supervision.xsh:59`).
6. `session/prompt` sends one text item and accepts these stop reasons:
   `end_turn`, `refused`, `max_tokens`, `cancelled`, or
   `max_turn_requests`; `stream/error` message `ConflictingIdentity` maps to
   `stream_error` (`tools/subagent-bridge/src/fx_acp_supervisor.xsh:965`,
   `tools/subagent-bridge/src/fx_acp_supervisor.xsh:973`,
   `tools/subagent-bridge/src/fx_acp_supervisor.xsh:1005`). Agent text arrives
   in `session/update` `agent_message_chunk`; tool calls named in
   `ungated_tools` (`web_fetch`, `web_search`) stop the run with `policy`
   (`tools/subagent-bridge/src/fx_acp_supervisor.xsh:640`,
   `tools/subagent-bridge/src/fx_worker.xsh:30`).
7. A `session/request_permission` for a writer is auto-decided only when the
   tool call name is `shell` and its `rawInput.action` is `run`, `interact` or
   `stop`: `run`/`interact` commands go through `shell_guard.agent_command`
   and the shell/Git rules (`reject_once` with a reason if blocked,
   `allow_once` otherwise); `stop` is allowed without text. Any other
   permission request is recorded denied, cancelled and the run stops with
   `permission`; the bridge has no interactive allow/deny queue
   (`tools/subagent-bridge/src/fx_acp_supervisor.xsh:618`,
   `tools/subagent-bridge/src/fx_acp_supervisor.xsh:663`,
   `tools/subagent-bridge/src/shell_guard.xsh:38`).
8. The supervisor writes a schema 2 receipt atomically (fields above) and
   `fx_run` verifies it; the native session is bound only when
   `<FX_HOME>/sessions/v2/<id>/log.jsonl` starts with
   `{"v":1,"kind":"session_created","id":...,"workspace":<cwd>,"role":"root"}`
   (`tools/subagent-bridge/src/fx_acp_supervisor.xsh:441`,
   `tools/subagent-bridge/src/fx_run.xsh:47`). The continuation token is
   `fx:<runtimeVersion>:<url-base64 of {cwd, fxHome, id, selection, maxSteps}>`;
   resume refuses a changed worktree, selection, saved `settings.json`, or
   missing configuration (`tools/subagent-bridge/src/fx_run.xsh:170`,
   `tools/subagent-bridge/src/fx_worker.xsh:142`).
9. Host admission wraps a detached worker in
   `agent-admit --class agent --name bridge-<executor>-<nonce> --memory-max 4G
   --pids-max 4096` when the host declares limits or has the experimental
   cgroup tree, forwards `USR_ADMISSION_TREE`, `USR_ADMISSION_LAUNCHER` and
   `USR_ADMISSION_REGISTRY` to the worker environment, and starts with
   `env_clear: true`, `/dev/null` stdin and a new session; busy hosts retry
   until the budget deadline, and ended leaves are released
   (`tools/subagent-bridge/src/host_admission.xsh:33`,
   `tools/subagent-bridge/src/host_admission.xsh:72`,
   `tools/subagent-bridge/src/host_admission.xsh:164`,
   `tools/subagent-bridge/src/host_admission.xsh:179`). `USR_ADMISSION=off`
   disables it; `USR_NATIVE_PARENT`, `USR_DELEGATION=native`, and native
   Devin/AI_AGENT markers block bridge commands before admission
   (`tools/subagent-bridge/src/bridge_access.xsh:29`,
   `tools/subagent-bridge/src/bridge_access.xsh:62`). The Claude hook guard
   denies native `sonnet` subagents while this bridge has an available route
   for the guarded tiers (`tools/subagent-bridge/src/native_guard.xsh:51`).

### 1.7 Current bridge launcher

`dotfiles/base/.local/bin/subagent-bridge` resolves its own checkout root,
maps `mcp`/`owner`/`inspect`/`watch`/`campaign`/`scope-check`/guards to the
corresponding XSH entry, sets `XSH_MODULE_PATH=<checkout>/tools/policy`, and
executes the pinned `bootstrap/xsh-run` runtime (`dotfiles/base/.local/bin/subagent-bridge:15`,
`dotfiles/base/.local/bin/subagent-bridge:18`,
`dotfiles/base/.local/bin/subagent-bridge:36`). Every CLI start and every MCP
tool call re-reads current source and switches; the copied-checkout fixtures
mirror exactly those files (`dotfiles/bridge_checkout.xsh:15`).

## 2. Exact incumbent and candidate D6 setup

### 2.1 Incumbent: pinned FX 0.0.21

Pin authority is `tools/subagent-bridge/experiment/fx/pin.json` (version
`0.0.21`, tag `release-aa4dc93ca90a0a2f4bb76766d0b90a59eeccb978`, source revision
`aa4dc93ca90a0a2f4bb76766d0b90a59eeccb978`) with these target digests
(`tools/subagent-bridge/experiment/fx/pin.json:1`):

| Target | Asset | Archive sha256 | Binary sha256 | Shell |
| --- | --- | --- | --- | --- |
| `darwin-arm64` | `fx-0.0.21-aarch64-apple-darwin.tar.xz` | `b41242dd708e785174c8b6e65e04e3dc7bd7a49f816b9a5a36ecb7a056dd3536` | `dd461d7fc59a1bb9c5ce2be2c2da88ded36b106a4bdcb491d6a39305dfb67597` | `/bin/sh` |
| `linux-arm64` | `fx-0.0.21-aarch64-unknown-linux-musl.tar.xz` | `1ab07f82f8e9db5dc0479dd31396e1e946239735d6d452a6ee3b7fd7e70c9a15` | `b4498250ac69aca70e6cecc450cb261e789aaaaf7903def1add8c3458dd2706e` | `/bin/bash` |
| `linux-x64` | `fx-0.0.21-x86_64-unknown-linux-musl.tar.xz` | `d90c3b60e3798bce25ab11442bb3698d00139594be04988a84629b0e0ef91875` | `689b2a5a3158c272019575c345a5735f172e3e1e64352b5a851f5d6abed30845` | `/bin/bash` |

The same digests are compiled into policy `FX_TARGETS`
(`tools/policy/policy_data.xsh:194`). Install the exact incumbent into a
scratch home under usr's `.work/tmp`:

```sh
TMPDIR="$PWD/.work/tmp" sh tools/subagent-bridge/experiment/fx/run-xsh.sh setup.xsh TARGET
```

with `TARGET` one of the three table names; `setup.xsh` requires its scratch
path to resolve to `<repo>/.work/tmp`, validates tag/asset shape, downloads
the buildlib library asset directly over HTTPS and checks it against
`xsh-library.lock`, maps the FX release archive through the offline URL fixture
(`SYNC_XSH_OFFLINE_URLS`), checks the archive SHA-256 and extracted binary
SHA-256 against `pin.json`, installs
under `<repo>/.work/tmp/fx-spike/<target>/installed-home/.local/bin/fx`, writes
the download receipt `<home>/.local/state/dl/fx` as
`<tag>:<archive-sha256>` and runs `sh sync tools fx` in an `env -i` environment
with `HOME=<installed-home>`, `TARGET=<installed-home>`, offline URL map and
sync cache (`tools/subagent-bridge/experiment/fx/setup.xsh:14`,
`tools/subagent-bridge/experiment/fx/setup.xsh:30`,
`tools/subagent-bridge/experiment/fx/setup.xsh:43`,
`tools/subagent-bridge/experiment/fx/setup.xsh:76`).

For an isolated comparison namespace, create a scratch HOME, a scratch Git
repository with `.work/` ignored, one linked lane worktree at
`<repo>/.work/wt/<lane>` and an empty private
`<repo>/.work/worker-bridge/`, then run the bridge launcher from a copied
checkout with `HOME=<scratch-home>`, `TMPDIR=<namespace>/tmp`,
`SYNC_XSH_CACHE=<namespace>/cache/usr-xsh`, `USR_ADMISSION=off` (offline
fixture only), parent markers and credentials removed, and the pinned FX
binary placed at `<scratch-home>/.local/bin/fx` (the only path usr reads)
with the matching policy digest in the copied checkout. `dotfiles/bridge-fx-test.xsh`
is the existing whole-session incumbent loopback harness: it accepts
`FX_BINARY` (default `<HOME>/.local/bin/fx`), copies that binary into the lab
HOME, copies production `policy_data.xsh` (so the binary must match the pin),
patches the provider base URL to a loopback `/v1` on `omlx`, removes auth,
sets the loopback route switches and writes a test `usr-hook` shell rule
(`dotfiles/bridge-fx-test.xsh:30`, `dotfiles/bridge-fx-test.xsh:48`). It can
drive a candidate only after the candidate's digest/version match policy or a
new pin; it does not bypass `genuine`, `hook trust`, `FX_HOME/settings.json`
or the `sessions/v2` log binding.

### 2.2 Candidate: `xfx acp` in the isolated namespace

The current usr tree has no `xfx` switch, no XFX route and no binary path or
digest override; `fx_worker.binary()` is hardcoded to `$HOME/.local/bin/fx`
and the digest/version come from the copied checkout's policy. The candidate
setup therefore stays wrapper-only and namespace-only until an opt-in usr route
lands:

1. Scratch HOME is `<namespace>/home`; the scratch repository is
   `<namespace>/home/repository` (inside HOME so `fx_worker`'s
   "worktree beneath HOME" admission check passes), with the lane at
   `home/repository/.work/wt/lane` and state at
   `home/repository/.work/worker-bridge`.
2. Put a `fx` wrapper at `<scratch-home>/.local/bin/fx`. It answers the current
   bridge's incumbent probes (`--version` prints the admitted runtime version;
   `hook trust --json` exits 0), maps `fx acp` to the candidate `xfx acp`
   binary/stand-in, and sets `XFX_STATE_HOME` and `XD_STATE_HOME` under the
   scratch HOME (`<home>/.local/state/xfx` and `<home>/.local/state/xd`). The
   wrapper refuses to run unless its HOME carries the namespace marker.
3. The copied checkout's `tools/policy/policy_data.xsh` `binarySha256`
   entries are rewritten to that wrapper's SHA-256 (the fixture patches only
   the copy). The production checkout, `harnesses.json` and source policy are
   untouched; the candidate route remains the incumbent `fx-fallback` plan
   with `runtimeVersion` `0.0.21` and `fx` as executor.
4. `tools/xfx-adoption-d6/run.sh [--scenario end-turn|cancel] [NAMESPACE]`
   builds this namespace under `<repo>/.work/tmp/`, seeds the pinned XSH
   runtime from the caller cache, drives `subagent-bridge start` through the
   real CLI admission and prints a JSON summary. `--scenario cancel` holds the
   ACP session open and drives `subagent-bridge cancel`. `test.sh` runs the XSH
   test covering the session record fields, job/settings/receipt/native log,
   lease release, candidate state layout, the cancel path, refusal of
   namespaces outside `.work/tmp`, and unchanged outer HOME, source checkout
   and production `.work/worker-bridge` journal.

### 2.3 Existing fixture compatibility and the XFX captain contract

What the current fixtures can and cannot drive unchanged:

- `dotfiles/xsh-test.sh bridge-routes`, `bridge-worker`, `bridge-effects` and
  the `fx-worker-test` fixture all use a fake `fx` installed at the scratch
  `$HOME/.local/bin/fx`, with the copied checkout's policy digest rewritten to
  that fake script. They cannot drive a real `xfx acp` binary unchanged because
  the binary path is hardcoded, the SHA-256 pin is compiled into policy,
  `--version` must equal `0.0.21`, writers require `hook trust --json` to exit
  0, and the settings/hook/session log conventions are FX-shaped.
  `dotfiles/bridge-mcp-test.xsh` only installs `real`/`faked` checkouts and
  replaces `cli.xsh`/`owner_effect.xsh` (no FX worker runs, no policy digest
  rewrite). `dotfiles/fx-supervisors-test.xsh` runs the supervisors directly
  with `tools/subagent-bridge/test/fx-acp-fixture.sh` as the job's
  `executable` (no `bridge_checkout` install, no `.local/bin/fx`, no digest
  rewrite), so its job-executable path can take another ACP binary subject to
  the ACP version/pin checks. `tools/subagent-bridge/test/fx-acp-fixture.sh`
  is an ACP stand-in only (initialize/version `0.0.21`, session/new/resume,
  configOptions provider/model/effort, prompt/update/cancel modes); it can
  exercise the supervisor and is reused behind our fake `xfx`, but it does not
  execute real XFX.
- `dotfiles/bridge-fx-test.xsh` drives the real FX binary on a loopback model
  and is the right incumbent comparison once an XFX-specific loopback route
  exists. Pointing `FX_BINARY` at `xfx` today fails the policy digest,
  version/name, hook and `FX_HOME` expectations; it must not be used as a
  silent compatibility shim.

Contract for XFX captain and the later opt-in usr route (all check points
must be explicit, not wrapper-lies in production):

| Point | Current usr expectation | Required XFX/D6 value or change |
| --- | --- | --- |
| Binary path | `$HOME/.local/bin/fx` only (`tools/subagent-bridge/src/fx_worker.xsh:65`) | Opt-in route should add a typed path/pin (for example a new `xfx` target/digest in policy and an explicit binary override) instead of relying on a fake `fx` name; until then D6 uses the scratch wrapper at that exact path. |
| Version | `--version` stdout and ACP `agentInfo.version` both exactly `FX_WORKER_RUNTIME_VERSION` = `0.0.21` (`tools/subagent-bridge/src/fx_worker.xsh:73`, `tools/subagent-bridge/src/fx_acp_supervisor.xsh:849`) | XFX needs either its own runtime pin field and route check (version format currently `^\d{1,4}\.\d{1,4}\.\d{1,4}$`) or a declared ACP protocol compatibility version; record the exact XFX release/build digest in the opt-in pin. |
| Digest | `hash.sha256(binary)` equals policy `FX_TARGETS[platform].binarySha256` (`tools/subagent-bridge/src/fx_worker.xsh:76`, `tools/policy/policy_data.xsh:194`) | Add per-target XFX binary/archive digest pin; D6 copied checkout patches only its copy to the scratch wrapper digest. A real XFX binary cannot match the FX 0.0.21 digest. |
| Hook | Writer admission runs `fx hook trust --json` in `FX_HOME` and fails closed on non-zero (`tools/subagent-bridge/src/fx_worker.xsh:171`) | XFX must accept and answer the hook-trust contract, or the opt-in route must make hook installation/trust XFX-native while preserving the same shell rule (`usr-hook shellrule`) and fail-closed behavior. |
| Settings/profile | Bridge writes `FX_HOME/settings.json` and `FX_HOME/hooks.json` in FX schema with permissions/models/providers (`tools/subagent-bridge/src/fx_worker.xsh:98`) | Generate XFX-native settings/profile from the shared typed policy (FX-06/SY-03), or have XFX read the generated policy projection; never hand-maintain a second settings source. |
| State | `XFX_STATE_HOME`/`XD_STATE_HOME` are not in the worker env whitelist (`tools/subagent-bridge/src/fx_worker.xsh:56`) | In D6 the scratch wrapper derives both from scratch `HOME`; the opt-in route must pass/own them explicitly or ensure XFX uses `$HOME/.local/state/xfx` and XD owner uses `$HOME/.local/state/xd`. Usr never talks to XD directly; the durable owner is launched separately. |
| Session log | Bridge reads `FX_HOME/sessions/v2/<id>/log.jsonl` and binds the first `session_created` line + workspace (`tools/subagent-bridge/src/fx_run.xsh:47`, `tools/subagent-bridge/src/fx_acp_supervisor.xsh:948`) | XFX's canonical state is `~/.local/state/xfx` with its observation interface; either XFX writes the FX-compatible per-run log under the job `FX_HOME` for the compatibility window, or the opt-in route must read XFX's own observation/usage records (A1) instead of this FX log. Do not silently assume the FX log exists. |
| ACP protocol | `initialize`/`session/new`/`session/resume`/`session/prompt`/`session/cancel`/`session/update` as implemented in `fx_acp_supervisor.xsh` (`:841`); one prompt text item; exact configOptions provider/model/effort; session ID regex; usage on prompt result; `end_turn` requires bound session | XFX `acp` must implement these methods and stop reasons, emit `agent_message_chunk` text and tool updates, and return usage; permission requests for shell follow the supervisor decision table above. If XFX's ACP schema differs, add a typed adapter in the opt-in usr supervisor rather than changing the FX path. |
| Env | Clear environment with only the whitelist (`tools/subagent-bridge/src/provider_access.xsh:160`, `tools/subagent-bridge/src/fx_worker.xsh:56`) | XFX worker must not depend on caller env; pass only what the route policy allows, including the dedicated Token Pass secret file path for gateway if used. |

## 3. Evidence and redaction rules

For D6 evidence sent from the isolated namespace to XD or committed here:

- Whitelist only: closed enums (`state`, `backend`, `tier`, `executor`,
  `provider`, `model` id where policy-approved, `effort`, `receipt`,
  `reason`, `decision`, `termination`, `stop_reason`), integers (attempts,
  continuations, steers, owner_generation, PID only where needed, token counts
  if separately approved, exit codes) and opaque IDs (session ID, run ID,
  owner ID, command ID). Include hashes of exact artifacts instead of their
  contents where useful.
- Never include prompts, task/brief text, steer or feedback notes, model or
  tool output, assistant text, tool commands, file paths (worktree, state,
  `FX_HOME`, HOME, cache, repository), stderr/stdout, environment values,
  credentials, tokens, API keys, or provider response bodies. Sanitized
  fixtures shown to XD use placeholders such as `<namespace>`, `<state>`,
  `<usrw-id>`, `<owner-id>`.
- Raw evidence (session records, receipts, ACP events, logs, journals, native
  session logs) stays private in the isolated namespace under `.work/tmp` and
  is not copied into XD or commits. XD fixtures should carry only the
  sanitized enum/int/opaque-id fixtures derived from this contract.
- The fixture at `tools/xfx-adoption-d6/` runs under `.work/tmp` and writes
  only there (its namespace plus `XSH_PREPARED_CACHE` under `.work/tmp`),
  reading a warm caller XSH cache; its test uses one scratch directory per
  case and removes it at exit, and asserts that the outer HOME, the source
  policy, `harnesses.json` and the repository's production bridge state
  directory derived from `git rev-parse --git-common-dir` are unchanged.

## 4. Recovery test matrix

Each case must record the expected usr outcome and evidence under the
whitelist above; raw artifacts remain in the namespace. "No lost acknowledged
commit" means commits already created in the lane worktree stay reachable in
Git; usr never resets or deletes a worktree or branch on cancel/recovery
(`tools/subagent-bridge/src/worker_control.xsh:265`).

| Case | Usr mechanism (citations) | Expected outcome | Evidence to record |
| --- | --- | --- | --- |
| Kill coordinator (MCP server) | Owner generation increments under `generation.flock`; new server gets a new `owner_id`/`owner_generation` and only lists/serves jobs owned by it (`tools/subagent-bridge/src/owner_endpoint.xsh:110`, `tools/subagent-bridge/src/owner_endpoint.xsh:267`). Discovery liveness checks PID and start time (`tools/subagent-bridge/src/session_snapshot.xsh:348`). In-flight commands with `admitted` and no `result` resolve `uncertain` and never replay (`tools/subagent-bridge/src/owner_endpoint.xsh:236`). | Fenced: old target returns `stale-target`; new owner refuses to control old jobs until `worker_handoff` after the old owner is gone (`tools/subagent-bridge/src/worker_control.xsh:235`). Detached worker and its lease continue. A command admitted before the kill is `uncertain`, not retried. | Old/new owner IDs and generations (opaque), `hello` generation, `status`/`command` receipts, handoff result, lease presence, lane commit hashes. |
| Reboot host | Session lock/lease files persist; dead holders are reclaimed by PID/proc_start checks (`tools/subagent-bridge/src/session_lock.xsh:31`, `tools/subagent-bridge/src/process_table.xsh:115`); stale worker has no live process or verified receipt (`tools/subagent-bridge/src/fx_run.xsh:160`). `worker_status` settles ended sessions and releases leases unless work is blocked or partial (`tools/subagent-bridge/src/session_settle.xsh:10`, `tools/subagent-bridge/src/worker_status.xsh:72`). | Reconciled/refused: no duplicate launch on an active lease (`worktree_lease.claim` fails `Taken`); a dead run reports `unknown_or_interrupted` or terminal state; a clean worktree releases the lease, dirty/partial work keeps it for review; ack commits remain in Git. | Session state, owner generation, lease holder before/after, `cancel`/`status` notes, commit hashes. |
| Disconnect/reconnect worker (ACP stream/process dies or client disconnects) | Supervisor observes EOF/exit and writes a receipt; missing/terminated receipt gives `unknown_or_interrupted` (`tools/subagent-bridge/src/fx_run.xsh:160`). Continuation requires bound native session identity and unchanged saved settings; resume token is `fx:<runtime>:<base64>` (`tools/subagent-bridge/src/fx_run.xsh:170`, `tools/subagent-bridge/src/fx_worker.xsh:142`). Process termination is signaled only when PID identity is proven (`tools/subagent-bridge/src/process_table.xsh:115`). | Fenced: an unverified PID is not signaled; a new run does not start until the old run is terminal and the lease is free. A clean disconnect yields failed/unknown, not success; resume continues the same native session only when identity/settings match, otherwise refused. | Reason/termination enum, session ID, whether resume was accepted/refused, lease holder, error category only. |
| Duplicate event / command | Owner commands deduplicate by `command_id` + request hash and return the stored receipt; conflicting payload gets `command-id-conflict`; `journaled` resolves an admitted-only record to `uncertain` (`tools/subagent-bridge/src/owner_endpoint.xsh:363`, `tools/subagent-bridge/src/owner_endpoint.xsh:236`). ACP updates are appended once per received line; no effect replay is derived from a duplicate line; prompt result is the terminal outcome (`tools/subagent-bridge/src/fx_acp_supervisor.xsh:640`). | Reconciled: one effect per command ID, duplicate call returns the same accepted/pending/uncertain receipt; conflicting duplicate is refused without effect; duplicate ACP updates do not launch a second worker or change pins. | Command ID (opaque), receipt enum, effect count, event count if needed, no duplicate launcher PID. |
| Pending approval via shell permission ask | Writer settings make bash/shell/terminal ask; `shell_decision` auto-approves a `shell` request only when `approve_shell` is true and `shell_guard` allows; denied commands receive `reject_once` with a reason; non-shell/malformed requests are denied, cancelled and stop the run with `permission` (`tools/subagent-bridge/src/fx_worker.xsh:98`, `tools/subagent-bridge/src/fx_acp_supervisor.xsh:618`, `tools/subagent-bridge/src/fx_acp_supervisor.xsh:663`). The shell rule hook has a 5-second timeout (`dotfiles/base/.fx/hooks.json:9`, `tools/subagent-bridge/src/shell_guard.xsh:43`). | Refused/fenced, never left pending: allowed guarded shell runs with `allow_once`; blocked command gets `reject_once` with reason; malformed/non-shell ask is denied and run stops as `permission` (failed, blocked), with no interactive approval queue to leak across restarts. | Permission request count, decision enum (`allow_once`/`reject_once`/denied), stop reason `permission`, receipt state, no secret/command text. |
| Stale owner generation | Target owner_generation must equal the endpoint generation and the session's recorded owner ID+generation; otherwise `current_run` returns null and status/commands return `stale-target` without effect (`tools/subagent-bridge/src/owner_endpoint.xsh:272`, `tools/subagent-bridge/src/owner_endpoint.xsh:279`). `worker_handoff` refuses while the old owner process is active (`tools/subagent-bridge/src/worker_control.xsh:235`). | Refused/fenced: stale target receives `rejected/stale-target`; no owner effect; a live old owner cannot be displaced; generation only increases under the election lock. | Target generation int, receipt enum/reason, owner_active bool, no new effect. |
| Uncertain effect after crash | `admitted` is journaled before the effect; a crash before `result` leaves `uncertain` on lookup/retry and `outcome` returns `uncertain` when the journal cannot prove no admission (`tools/subagent-bridge/src/owner_endpoint.xsh:375`, `tools/subagent-bridge/src/owner_endpoint.xsh:385`). For worker runs, `fx_run.outcome` reports `unknown_or_interrupted` when process/receipt proof fails; cancel keeps the lease for dirty work or live FX descendants (`tools/subagent-bridge/src/worker_control.xsh:258`, `tools/subagent-bridge/src/session_settle.xsh:10`). | Uncertain/fenced, never auto-replayed: `command` and repeated ID return `uncertain`; operator inspects the recorded effect and resolves outside usr (XD owns effect resolution); a run without a verified receipt never reports success and keeps partial work/lease for review. | Receipt enum `uncertain`, command ID (opaque), run state, lease held bool, commit hashes. |
| Handoff and wakeup (A2/XD-07) | `worker_handoff` rebinds only after the recorded owner process is gone (`tools/subagent-bridge/src/worker_control.xsh:235`); the new owner gets `stale-target` for old targets until target generation/run match; resume rebuilds from the same session identity (`tools/subagent-bridge/src/fx_run.xsh:170`). Durable wakeup/claim recovery is XD-owned; usr exposes no second coordinator and never talks to `xd` directly. | Reconciled: handoff after owner death updates owner generation; same session/lease continues; old generation commands are refused; a wakeup reattaches to the existing claim/lease rather than starting a duplicate worker. | Owner/handoff IDs+generation, session/run IDs, lease holder, state enum, commit hashes. |

## 5. Rollback

Until the principal approves D7, the incumbent remains untouched:

- FX 0.0.21 pins in `tools/subagent-bridge/experiment/fx/pin.json`,
  `tools/policy/policy_data.xsh:193` (the `harnesses.json` switches are unchanged) are unchanged; no
  usr default route changed. The fixture copies the checkout and patches only
  its copy; all candidate state lives under the isolated namespace
  (`<namespace>/home/.local/state/xfx`, `<namespace>/home/.local/state/xd`,
  scratch repo `.work/worker-bridge`).
- A D6 pilot cannot take production claims because bridge state is derived
  from the repository path passed to the command (`lane_git.state_directory`
  from `git --git-common-dir`, `tools/subagent-bridge/src/lane_git.xsh:112`),
  the lease identity hashes that worktree path
  (`tools/subagent-bridge/src/worktree_lease.xsh:11`), and HOME/state/cache
  are namespace paths. The repository's production bridge state directory (from
  `git rev-parse --git-common-dir`) and source files are explicitly
  fingerprinted unchanged before/after in the fixture and test.
- Rollback is deleting the namespace (or stopping its processes and removing
  `.work/tmp/xfx-adoption-d6.*`); the incumbent scratch FX install, production
  FX install, harness defaults and history remain intact. Do not delete
  historical FX/Pi/Codex state or the pinned incumbent as part of rollback.

## 6. Fixture verification

```sh
TMPDIR="$PWD/.work/tmp" sh tools/xfx-adoption-d6/test.sh
TMPDIR="$PWD/.work/tmp" sh tools/xfx-adoption-d6/run.sh --scenario end-turn
```

The test asserts the persisted record schema/fields, plan `fx-fallback`,
execution selection/run, job/settings/hooks/native identity/receipt, native
session log binding, lease release and session lock cleanup, candidate
`XFX_STATE_HOME`/`XD_STATE_HOME` markers, cancel behavior, and isolation of
the outer HOME and production `.work/worker-bridge`. See
`tools/xfx-adoption-d6/README.md` for the wrapper and namespace details.
