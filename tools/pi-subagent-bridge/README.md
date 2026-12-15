# pi-subagent-bridge

One shared delegation bridge for coding assignments. The generated policy below and [orchestrate](../../dotfiles/base/.agents/skills/orchestrate/SKILL.md) define the enabled routes and each parent's native delegation rules. Parents own scoping, worktrees, verification, integration and cleanup. The MCP and CLI expose the same durable session state.

The root `harnesses.json` switch `pi-subagent-bridge` controls this entire bridge,
independently of native Pi and other harnesses. `make toggle-pi-subagent-bridge`
flips it, regenerates the affected configuration and instructions, and stages
the changes. When disabled, use native subagents directly: no bridge provider
probes, launches, resumes, fallback or scope registration. Existing MCP servers
list no worker tools. Help, `policy`, `inspect`, `watch` and `cancel` remain
available to recover existing work without starting replacements. The bridge
procedures below apply only while the switch is enabled.

Runtime session restrictions apply before any provider probe or worker launch:

- The managed OpenCode, Devin, Command Code, Antigravity and Copilot launchers
  set `USR_NATIVE_PARENT`. Any nonempty value blocks every bridge entrypoint,
  including help, policy, inspection and cancellation. The marker survives
  nested harness launches. Devin's existing `USR_DEVIN_NATIVE`,
  `DEVIN_SESSION_ID` and documented `AI_AGENT` markers also retain the ban.
- `USR_DELEGATION=native` selects native work in otherwise bridge-capable
  parents. It blocks model probes, start, resume, steer, reply, handoff and
  `worker_status`; status can advance a provider fallback. MCP registrations
  expose no worker tools and do not initialize providers or owners. Use the
  CLI's `inspect`, `watch` and `cancel` for existing work. While the global
  bridge switch is enabled, local `scope-check`, campaign bookkeeping and
  owner reads/interruption remain available. Owner resume/steer requests are
  rejected before contacting an existing owner socket.
- `USR_SCOPED_WORKER=1` does not waive a parent restriction. A permitted
  bridge parent can still launch Command Code as a leaf; the child's native
  marker prevents it from entering the bridge again. OpenCode Go remains a
  Pi SDK provider and does not become an OpenCode parent session.

These checks apply to the managed launchers and bridge entrypoints. They do
not remove persistent MCP registrations for other concurrent sessions or
replace the configured native harness permissions.

<!-- policy:begin routing-summary -->
<!-- Generated from tools/pi-subagent-bridge/src/policy.ts; run make generate. -->
Bridge tiers: `scout`, `mechanic`, `worker`, `expert`. The `expert` tier admits only Pi `devin/swe-2.1` (`max`) and has no fallback; unavailable or exhausted capacity blocks the lane. Devin bridge lanes are currently blocked by free-tier throttling. Claude Code expert assignments use native subagents pinned to `opus` at `xhigh`. Top-level OpenCode, Devin, Antigravity, Copilot CLI and Muse parents keep their native expert agents. The `god` tier is Codex-native only and never a bridge tier. The model families `gemini-4-carbon` and `gpt-6-astra` and `gpt-6.1-astra` and `gpt-6.2-astra` and `gpt-6.1-terra` and `claude-fable` and `fable` are prohibited, including every effort variant.

| Tier | Primary | Fallback (in order) |
| --- | --- | --- |
| scout | Pi `opencode-go/muse-spark-1.3-contributor` (`medium`) | Codex `gpt-6-luna` (`medium`) |
| mechanic | Pi `opencode-go/muse-spark-1.3-contributor` (`high`) | Codex `gpt-6-luna` (`high`) |
| worker | Pi `opencode-go/deepseek-v4.1-flash` (`high`) | Codex `gpt-6.2-sol` (`medium`) |
| expert | Pi `devin/swe-2.1` (`max`) | **None. Fail closed.** |

Selectable per-lane routes (`start --route ROUTE`):
- scout `pi` (default): Pi `opencode-go/muse-spark-1.3-contributor` (`medium`)
- scout `codex`: Codex `gpt-6-luna` (`medium`)
- mechanic `pi` (default): Pi `opencode-go/muse-spark-1.3-contributor` (`high`)
- mechanic `codex`: Codex `gpt-6-luna` (`high`)
- worker `pi` (default): Pi `opencode-go/deepseek-v4.1-flash` (`high`)
- worker `codex`: Codex `gpt-6.2-sol` (`medium`)
- worker `ember` (opt-in): Command Code `meta/muse-ember` (`max`)
- expert `pi` (default): Pi `devin/swe-2.1` (`max`)
<!-- policy:end routing-summary -->

Parents with native-only delegation use their prescribed native agents and check scope directly. Bridge-capable parents may use local scope registration for their native expert/fallback lanes, including sessions with `USR_DELEGATION=native`: `scope-check CWD SCOPE_JSON_FILE [BRANCH] --register TITLE` records a native lane, and `scope-check --lane ID` from its repository records its latest Git scope check. `campaign list` includes these lanes. This bookkeeping does not probe providers or admit a bridge worker (see `pi-subagent-bridge scope-check -h`).

## Setup

Installation and MCP registration follow [`harnesses.json`](../../harnesses.json). `sh sync` installs Node.js and the enabled tools. When Pi is enabled, its 1.10.0 CLI/SDK plus the pinned subagents dependency comes **exclusively from the pinned, SHA-256-verified `pi-build` release archive** named in `tools/pi/runtime.pin.json`. The bridge links to the same selected dependency closure (no npm install). For enabled parents, sync registers the bridge MCP for Claude and Pi, while Codex uses tracked config. OpenCode never registers it (`sh sync` removes an owned OpenCode registration instead). `sh sync bridge` reconciles MCP registrations; foreign servers are preserved.

`sh sync plan`
`sh sync doctor`

The explicit CLI shim is installed at `~/.local/bin/pi-subagent-bridge`. No OpenCode service or `pi -p` is needed. A scoped SDK host loads only pi-subagents and calls its `spawn`/`resume` RPC. The package owns detached child execution, session continuation, and completion artifacts. Interactive Pi loads the locally bundled subagents extension through its managed launcher; no `pi install`, `pi update`, npm or npx runs on the Pi setup path. The scoped SDK bridge continues to load only subagents and (when needed) the Devin provider, never unrestricted Pi extension tools.

## Core-only installation and checks

The core runs on Node without npm production dependencies. Pi packages and YAML belong to the optional Pi adapter. Production routes and saved session formats remain unchanged. Missing Pi reports an unavailable optional route. Reading historical Pi process evidence does not require the SDK.

To register the bridge without installing Pi, run `sh tools/sync/run-xsh.sh bridge_worker claude install --core` from the repository root. `check --core` checks that registration. `bridge_worker pi` registers with Pi and also accepts `--core`. These commands preserve existing dependency links and companion files. Supply executable locations through `PATH`; caller locations take priority over conventional tool directories appended by the server.

For core development, run `./dev-install.sh --core` from this directory. Use a fresh checkout to verify package absence. The default developer installation includes the pinned optional adapter dependencies.

From this directory:

- `npm run test:core` checks core types and runs offline core fixtures without the optional adapter suites.
- `npm run test:no-pi` copies the source into a private fixture without runtime packages. It checks core registration, CLI admission, completion, continuation, MCP model checking, owner RPC, steering and command replay against a deterministic Codex executable. It traps Pi module loading, credential reads and Pi/npm/npx subprocesses.
- `npm run test:runtime-contract -- --adapter codex` runs the Codex, owner, session and no-Pi fixtures. Supported adapter selections are `codex`, `command-code` and `pi`. Without a selection it runs shared lifecycle fixtures for the subprocess adapters.
- `npm test` retains the full typecheck and fixture suite, including optional Pi adapter tests.

Fake executors prove bridge lifecycle behavior, not live provider entitlement. The core-only fixture does not qualify Linux binaries or agentctl integration.

## FX qualification experiment

The FX adapter has two transports, selected explicitly through `makeFxAdapter({ transport })`: `cli` runs one `fx ask --json` per turn, and `acp` drives `fx acp` over stdio from a detached supervisor. Both are available only through `experiment/fx/spike.mjs`. Installing them does not change production routes or add a runtime selector to `worker_start`. `experiment/fx/pin.json` pins the release artifact, archive and binary digests, and the qualified shell for macOS ARM64, Linux ARM64 and Linux x86-64. `experiment/fx/linux.sh arm64|amd64` runs the ACP pilot inside Alpine (musl), with Node.js from the checksum-pinned mirror artifact. Read the [original spike result](../../docs/verification/runtime-independence-fx.md) before using it.

The ACP supervisor publishes the native session ID as soon as `session/new` or `session/resume` succeeds. Before prompting, it checks the effective provider, model and effort reported in `configOptions`. Cancellation, deadline and quota stops send `session/cancel`, then terminate the FX process group. A snapshot of FX's descendant tree confirms that every tool process stopped. Without that confirmation, the receipt is `unverified` and the run stays `unknown_or_interrupted`. A step-budget stop reports `turn_limit` and continues without consuming an attempt. The provider is selected in the private `settings.json`. FX 0.0.17 `acp --provider <configured name>` fails `session/new` with `-32603`.

With `delegation` set, an ACP root also receives a per-root MCP controller with `spawn`, `status`, `wait`, `cancel`, `steer` and `resume`. Children are one generation deep, and their pins come from the bridge's policy snapshot at root admission. They are bounded in count and concurrency, with one writer at a time, and capped at the root's deadline. The root's lease is held until every child is verified terminal.

The [FX migration campaign](../../docs/roadmap.md#campaign-runtime-independent-worker-bridge-and-fx) owns the remaining sequence and acceptance gates. Pi remains available until required routes and lifecycle contracts have qualified replacements.

- `npm run spike:fx -- --setup` installs the exact checked-in release into a scratch home under usr's `.work/`, using the existing verified installer.
- `npm run spike:fx -- --local-protocol` runs the real CLI against a loopback provider, including tools, continuation, hostile read-only calls and interruption.
- `npm run spike:fx -- --local-acp` runs the real binary over ACP through the shared bridge. It covers scout evidence, edits with parent checks, owner correction and replay, steering, interruption, deadline and cancellation recovery, failed-tool recovery, step-budget continuation, a hostile read-only run with ambient project configuration, and changed-configuration refusal.
- `npm run spike:fx -- --local` runs the CLI protocol pilot, the CLI bridge pilot and the ACP bridge pilot. No account credentials are required.
- `npm run test:fx` checks experiment types and offline supervisor/state fixtures. It does not download a binary or contact a provider.
- `npm run test:runtime-contract -- --adapter fx` adds saved-state, owner and no-Pi contracts.
- `npm run spike:fx -- --live [codex|opencode-go]` runs the bounded opt-in account pilot when its prerequisites are available. `--live codex` requires an FX-owned login and prints a handoff if absent; Go uses the intended OpenCode auth export with private secret files. Go quota exhaustion can advance through the approved fallback ladder. A fallback completion is recorded separately and does not qualify FX inference. See the [live pilot contract](../../docs/verification/runtime-independence-fx.md#live-pilot). The pilot never substitutes Gateway billing or scrapes unrelated credentials.
- `npm run bench:runtime` interleaves five adapter/bridge samples for the same local workload. Failed load gates discard timing samples and return exit 75. Native RSS samples and binary size are separate from live task performance.

New ordinary sessions write schema 4 (`codex-last`); sessions admitted under the earlier codex-first plan keep schema-2 writes, and experimental leaf sessions use schema 3. Versions 1 to 3 remain readable. FX resume tokens are runtime-tagged and bound to the original worktree, native session, model/provider/effort and private connection/control settings.

## Devin SWE-2.1

`devin/swe-2.1` is an explicitly pinned **last** Pi fallback for every bridge
tier, each at its own free thinking level: `low` for `devin-scout`, `medium`
for `devin-mechanic`, `high` for `devin-worker` and `max` for `devin-expert`.
The default Codex/Command/OpenCode routes and the other Pi routes are
unchanged. The provider is supplied by a hash-verified `pi-build` release,
never a local `pi install`. See [pi-build PR #5](https://github.com/joshuarli/pi-build/pull/5).
Only the four admitted variants are allowed by the typed tier policy; the
free-but-not-pinned `xhigh` and the metered `-lightning` variants are not
admitted. Unavailability cannot authorize another effort level or tier.

On the target machine, `sh sync` installs the Devin CLI (`sh sync tools
devin`) and the pinned `pi-build` runtime that bundles `pi-devin-local`.
Sign in once with `devin auth login`, then seed Pi's credential store and
model catalog without the interactive `/login` flow: run the bundled
`pi-devin-local` extension through the Pi SDK with `PI_OFFLINE` unset
(a single `-p` prompt is enough — extension startup refreshes
`~/.cache/pi-devin/models.json`), and store the CLI `windsurf_api_key`
as the provider's `oauth` entry in `~/.pi/agent/auth.json`. Verify that
`swe-2-1-low`, `swe-2-1-medium` and `swe-2-1-high` appear in the catalog.
`devin models` and `devin models list --format json` report the SWE-2.1 family
with `cost_tier: "Free"` and no `cost_summary` on the current Max plan;
`devin auth status` reports the plan. A catalog entry alone does not prove
entitlement. For an explicit experiment, launch a native `devin-*` profile
through the Pi subagent tool. Scoped bridge workers start `PI_OFFLINE=1`,
so no live catalog bootstrap is attempted; missing credentials/cache fail
before admission. No tokens or account data are copied into the repo.

Offline fixture checks do not prove free entitlement, streaming or tool
loops; the owner must run an actual SWE-2.1 tool-and-resume test.

The retired SWE-2 Flash lane was observed in production (2026-11-24, stuff and
buildlib) to meet narrow, well-specified acceptance proofs with sound code and
behaviour tests, but under a mutation gate it deleted an archive path-escape
check and other defensive code to kill surviving mutants, and its tests
assumed the macOS host triple, failing on Linux runners. That observation is
about the retired model, not evidence for SWE-2.1; brief and review Devin work
as the
[orchestrate skill](../../dotfiles/base/.agents/skills/orchestrate/SKILL.md)
describes.

## Bounded native Pi nesting

The Pi fallback is a real subagent runtime, not a prompt-only coordination promise. Its required child extension registers an inherited `allowedAgents` capability ceiling for each tier and blocks unapproved `subagent` launches (model/cwd/worktree overrides, workflow scripting, higher tiers). Upstream Pi separately enforces the depth cap at launch; an inner child cannot spawn a third layer. The bridge validates the typed tier contract against parsed agent YAML and the exact model scope **before a new child starts**. Nested calls must use `options: { agentScope: "user" }` to prevent project-scoped agent shadows; per-call model, worktree, and tool overrides fail before delegation. The central rules are `src/tier-policy.ts`, the required guard is `src/nested-guard.ts`, and the profile validator is `src/tier-profile.ts`.

<!-- policy:begin pi-nesting -->
<!-- Generated from tools/pi-subagent-bridge/src/policy.ts; run make generate. -->
| Pi parent | Allowed nested child |
| --- | --- |
| scout | scout |
| mechanic | scout, mechanic |
| worker | scout, mechanic, worker |
| expert (native Pi) | scout, mechanic, worker, expert |
<!-- policy:end pi-nesting -->

**Codex and Command Code workers are leaves.** Nested Pi children share their first-level worktree, scope and write budget, and the outer parent still owns acceptance and review; native restrictions do not replace OS sandboxing, worktree diff review or acceptance proof. The CLI/MCP entrypoint is not an authorized child launcher.

## MCP tools

`worker_model_check(cwd, tier)` reports the approved routes, each tier's selectable route ids (`selectable`, including opt-in routes), and current availability. `make policy` exports the approved policy offline without probing account availability. The worker tier admits `meta/muse-ember` at `max` as the opt-in `ember` route while the default worker routes stay unchanged; the bridge admits its worker Command Code route only when a lane explicitly selects `ember`, using the leaf marker while the top-level Command Code harness switch stays off, and scout and mechanic keep their existing routing. Opt-in route availability is probed from the managed Command Code CLI and active exhaustion records. With Command Code disabled, sync does not link its settings or managed `AGENTS.md`, so that leaf lacks the managed attribution override and usr instructions.

`worker_start(cwd, title, tier, scope, brief, route?)` admits exactly one scoped assignment in a **clean linked worktree** at `<repo>/.work/wt/<name>`. The optional `route` selects one named route from `worker_model_check.selectable` (or a full admitted model id), for example worker `ember`, `pi` or `codex`; an unknown or unadmitted route fails admission without fallback, and an explicitly selected route that is unavailable or exhausted at admission also fails admission without fallback. If an admitted explicitly selected route fails before edits, the tier's existing provider-fallback rules continue on the next enabled route (Pi then Codex) and emit a distinct `fallback_notice` naming the selected route id, stating it was replaced and including the cause (for example credit/billing exhaustion); after edits it never falls back. `route_id` records the active route and `selected_route_id` records the explicit selection when fallback replaces it. It returns `usrw_*`; this means **admitted**, not complete. Its scope:

- `base_revision`: exact 40-character HEAD.
- `writable_paths`: no more than 20 exact relative files/prefixes; empty only for a read-only scout.
- `acceptance_proof`: one named check and expected result, or read-only file:line evidence.
- `attempt_limit`: 1 or 2, with the second only for a justified same-scope correction.
- `stop_on`: ambiguity, new dependencies, scope or contract changes, unavailable proof.

Invalid scope fields name the field, its expected type and limits, and show a one-line valid example (for example `stop_on must be one non-empty string of at most 2000 characters, such as "Stop on: ambiguity; new dependency; ..."`). The accepted schema is unchanged.

No backend runs in an OS sandbox, so workers have the network and host access of the user running the bridge. Records admitted with the retired `network` scope flag still decode; new requests that set it are rejected.

The admission result includes `watch`, a `pi-subagent-bridge watch` command that blocks until the executor ends. Its idle threshold defaults to 45 minutes. While active it skips worktree scans and backs off polling from 15 to 60 seconds until output changes; inspection Git probes run at low priority when supported. A live descendant tool call is printed as `tool running for N min` and keeps the watch waiting, so a quiet log during one long command is not reported as a stall. When a Pi worker blocks on a pending supervisor question, `watch` exits 5 (distinct from uninspectable exit 4), prints the question ID, reason and body, and prints the exact `pi-subagent-bridge reply <worktree> <session_id> <question_id> REPLY_FILE` command. The bridge has no completion callback, so run `watch` as a background task; a harness that only polls never learns that a worker finished.

`worker_status(cwd,session_id)` advances the session under its lock unless a pending-steer caller is alive (except a detached relaunch or an unacknowledged Pi steer) (pre-edit fallbacks, a blocked fallback, and releasing the lease of a terminal run), then reports what read-only inspection observes of the real backend, tier/effort, result, changed and out-of-scope paths, HEAD stability and fallback reason. It reports `pending_questions` (ID, reason and body) when a Pi worker blocks on a supervisor ask, and `tool` with the live descendant command and its age. A run with a pending question reports `attention: needs_attention`; a live tool call is progress evidence, not a stall. `owner_id`, `owner_generation` and `owner_active` name the control binding. The prompt requires the proof record to end with `ACCEPTANCE: met` or `ACCEPTANCE: not met`, and names the exact admitted provider/model id to use as the name in a `Co-Authored-By` commit trailer, so attribution comes from the record rather than the model's self-description. A run that exits cleanly without a final `ACCEPTANCE: met` reports state `incomplete`, `acceptance_claim` `not_met` or `missing`, `incomplete_reason` (for example `turn ended without an acceptance line; last assistant text: ...`), and `acceptance_blocked: true`; `incomplete` is resumable like any finished attempt. Resuming such a run with no ACCEPTANCE claim and no `STOPPED_ON` counts as a free continuation against `continuation_limit` instead of consuming an attempt while `continuations < continuation_limit`; after the cap is reached that incomplete turn consumes an attempt as before. The bridge never auto-resumes. It also reports `continuations` used against `continuation_limit`, and `steers` used against `steer_limit`. A requested attempt extension is only recorded when it is actually used; on a free continuation it is ignored and the response reports `extension_used: false` with a note. `usage` is one normalized record with measured `wall_ms`, optional token categories, reported or estimated USD `cost`, `provenance`, and the untouched provider value in `native`; fields the provider omits stay `null`, never zero. Pi runs populate `usage` from pi-subagents' completion artifacts and completion events: `<repo>/.work/worker-bridge/pi-sessions/subagent-artifacts/<runId>_<agent>_meta.json` records `usage: { input, output, cacheRead, cacheWrite, cost, turns }` (result payloads carry `results[].usage`, and emitted completion events carry top-level `totalTokens`/`totalCost`). The bridge does not parse Pi session JSONL at runtime; those files are schema evidence: `<repo>/.work/worker-bridge/pi-sessions/*.jsonl` per-assistant `message.usage` records `input`, `output`, `cacheRead`, `cacheWrite`, `reasoning`, `totalTokens` and `cost.total`, and observed `opencode-go` entries have `cost.totalFromProvider: false` because Pi computes cost from its model catalog pricing. When a Pi usage record supplies `totalFromProvider: true` (at the usage top level or as `cost.totalFromProvider`), the bridge records `cost.kind: "reported"`; otherwise its recorded numeric cost is `estimated`, with `provenance: "mixed"` when tokens are also reported. Values are read from those recorded fields only; nothing is estimated from text length. A Codex or Command Code run whose recorded process is gone, or whose PID now has a different start time (a reused PID), is reported as the terminal `interrupted` state and its worktree lease is released; an alive PID with the recorded start time stays `running` and keeps the lease. Untracked files under `.commandcode/`, Command Code's own state directory, are harness bookkeeping rather than lane edits: they neither appear in `changed_paths` nor block a pre-edit fallback, and a fallback removes the directory when the repository tracks nothing under it. The parent verifies the output and independently checks the diff; an assistant claim cannot count as test proof.

`worker_resume(cwd,session_id,feedback)` preserves the approved scope and either resumes the owned native pi-subagents child in its original SDK host session, the Codex thread, or the Command Code session. It refuses uncertain active runs, scope expansion, and depleted attempts. A `turn_limit` result, or a clean turn that ended with no ACCEPTANCE claim and no `STOPPED_ON`, is continued with `TURN_LIMIT_CONTINUATIONS` free continuations that do not consume attempts; the used count and cap are in `worker_status`.

`worker_steer(cwd,session_id,note)` redirects a **running** worker without changing its scope or write boundaries. On the Pi backend it forwards the note to the native pi-subagents `steer` RPC for the owned run. On Codex and Command Code it verifies HEAD and the write boundary exactly as `worker_resume` does, interrupts the run, waits until the recorded process is proven gone, then resumes the same session and the original prompt plus `PARENT STEERING (same scope and write boundaries): <note>`. It never changes `attempts`; it is bounded by its own `steer_limit`, and it refuses to signal a PID that this bridge process does not own. A finished or non-running session is refused with a pointer to `worker_resume`.

`worker_reply(cwd,session_id,question_id,message)` answers one pending Pi supervisor ask through the native channel. It is different from `worker_steer`: the worker is blocked waiting for a decision, so a steer is refused until the question is answered. The question ID comes only from `worker_status.pending_questions`.

`worker_handoff(cwd,session_id)` rebinds a persisted job to the current owner generation after the owning MCP client restarts or the harness changes. It refuses while the recorded owner process still runs and leaves the job ID, worktree lease, process identity and command receipts intact. Source reloads forward ownership into the fresh dispatch, so new admissions keep the running owner; `worker_handoff` covers a full client restart.

`worker_cancel(cwd,session_id)` interrupts a run only while its recorded PID identity (start time, command line, cwd) still matches the record, for Codex and Command Code even if started by the CLI or a restarted MCP worker; a reused PID is never signaled. A leader that exited while background descendants keep its process group alive is still signaled, because the group ID cannot be reused while the group lives. Pi interruption reaches only children held by the current process. Cancellation is not proof of termination. For Codex and Command Code, a later `worker_status` can report `cancelled` and release the lease after proving the recorded process gone. Pi requires a terminal result: a dead host without one remains `unknown_or_interrupted` and keeps its lease. A worker that already ended at a provider usage limit with partial edits (`blocked_partial_work`) is not signaled; once the parent has preserved the work, the call releases the worktree lease instead.

## Coordinating many workers

Use `pi-subagent-bridge campaign` to discover persisted sessions, wait for notifications and print a JSON campaign snapshot, `pi-subagent-bridge watch` to follow one session, and `pi-subagent-bridge inspect` to print one session's snapshot. See [campaign coordination](../../docs/pi.md#coordinating-a-campaign) for commands and state-file locations.

All of them, and `worker_status`, share one read-only interpretation (`src/inspect.ts`): provider receipts, Pi child records and the recorded process identity (start time, so a reused PID is `interrupted`). A live process is `running` even when a receipt already exists. Inspection never saves a session, creates a directory, signals a process or launches a provider; only `worker_status` advances a session. `inspect` and `watch` additionally release the worktree lease when they observe a terminal run (`succeeded`, `failed`, `turn_limit`, `cancelled`, `canceled`, `interrupted`, `timed_out`) held by that same session, so a parent `watch` releases the lease as the worker ends; they never release another session's lease. Campaign output does not release a lease, and a dead Pi host without a result is `unknown_or_interrupted`, which is not an accepted terminal result: check `worker_status` before reusing the worktree.

## CLI

Identical actions are available to harnesses without MCP:

```
pi-subagent-bridge mcp
pi-subagent-bridge policy
pi-subagent-bridge model-check CWD TIER
pi-subagent-bridge start CWD TITLE TIER SCOPE_JSON_FILE BRIEF_FILE [--route ROUTE]
pi-subagent-bridge status CWD SESSION_ID
pi-subagent-bridge resume CWD SESSION_ID FEEDBACK_FILE [--extend-attempts N --reason TEXT]
pi-subagent-bridge steer CWD SESSION_ID NOTE_FILE
pi-subagent-bridge cancel CWD SESSION_ID
pi-subagent-bridge inspect PATH SESSION_ID
pi-subagent-bridge watch [--state] ROOT SESSION_ID [IDLE_MINUTES]
pi-subagent-bridge campaign wait [--timeout DURATION] [ROOT...]
pi-subagent-bridge campaign ack ID...
pi-subagent-bridge campaign list [--json] [ROOT...]
```

Read-only session commands (`status`, `inspect`, `watch`) accept any path in the same repository (the primary checkout or any worktree, including another lane's) and resolve to the session's recorded worktree; if the recorded worktree was removed, they fall back to the input path's git-common-dir state directory. Mutating commands (`resume`, `steer`, `reply`, `handoff`, `cancel`) accept the primary checkout or the session's own worktree and require the recorded cwd to be a linked worktree under `<repo>/.work/wt/`, not the primary checkout; they refuse another repository or another lane worktree. `start` keeps its strict clean linked-worktree check under `<repo>/.work/wt/<name>`. `model-check` accepts any directory inside a repository.

For unmet acceptance, the worker ends with `STOPPED_ON: <condition>` followed by `ACCEPTANCE: not met`. Status and inspection report `stopped_on` and `stop_condition_valid`; an unlisted or missing condition makes the run incomplete, and `incomplete_reason` reports why a run without a final acceptance line is incomplete.

Inspection snapshots include `attention`: `active`, `finished`, `gone`, `needs_attention`, or `unknown`, alongside the detailed `execution_state`. Campaign wait reports every non-active session, including blocked and unknown sessions; timeout ticks count only active sessions. Watch exits 4 for sessions needing attention or with unknown state, and exits 5 for a pending worker question, printing its ID, reason, and exact `pi-subagent-bridge reply ...` command.

A launcher that knows which coordinator session admits a job sets `USR_BRIDGE_PARENT_ID` in the environment of the MCP server or CLI. Each admission validates it as one line of 1 to 256 characters with no control characters, line separators or surrounding whitespace, and not `unknown`. An invalid value refuses the admission before the worktree lease is claimed. The value is stored unchanged as the record's optional `admitting_parent` and reported as `admitting_parent` in inspection, campaign and owner `status` snapshots. A record without the field (admitted without the variable, or before it existed) reports `"unknown"`; the bridge never infers a parent from worktrees, branches, owners or process trees. Scoped workers do not inherit the variable, so a nested admission cannot claim its coordinator's lineage.

`inspect`, `watch` and `campaign` only read bridge state except that `inspect` and `watch` release the observed session's own terminal lease (`campaign ack` writes its own acknowledgement file). `inspect` prints one JSON snapshot; `watch` and `campaign wait|ack|list` print text with documented exit codes (`watch`: 0 finished, 2 stalled, 3 exited without a terminal result, 4 uninspectable, 5 pending question). The other commands print one JSON result to stdout on success and a diagnostic on stderr on error. Run `mcp` explicitly to serve; no arguments prints usage and exits 2. Relative paths resolve against the process working directory. Pass a scope file rather than interpolating JSON into a shell command. Do not put credentials or private source into task briefs.

`pi-subagent-bridge policy` exports approved routes, native Pi restrictions and
harness exceptions without loading the SDK, probing a provider, or reading home
configuration. `make policy` provides the same inspection directly from a checkout.
Edit the typed policy and run `make generate`; [policy projections](../policy/README.md)
explains generated ownership and read-only drift checks.

## Safety and durability

Codex and Command Code record process start time (Linux `/proc/<pid>/stat` field 22; macOS `ps -o lstart=`) to distinguish the owned child from a reused PID. An alive process with that identity keeps its lease; proven interruption releases it. `--verbose` records the Command Code session identity before the result so steering can resume the same session. Cross-process worktree leases and locks sit at the MCP/CLI boundary.

Codex runs use the signed-in ChatGPT account and do not use API keys. Codex runs with `--sandbox danger-full-access`, like every other backend. Codex write runs load the user's Codex config, so its goals, memories and instructions apply, with goals enabled and subagents disabled; the launch flags still pin the model, effort, sandbox and approval policy. Their prompt asks the worker to call `create_goal` with the acceptance proof as its objective. Codex scouts pass `--ignore-user-config`, because the user config can add plugins and MCP servers. Codex scouts disable shell, unified exec, computer-use, and browser tools (the code-mode host stays enabled because Codex routes every tool call, including the scout's MCP tools, through it) and expose read-only tools through a dedicated local MCP server; Codex's built-in patch tool cannot be disabled, so a scout write is caught by the Git scope check (scouts own no paths) rather than prevented.

The routing policy permits switching only for a missing executable, unavailable exact model/provider, or recognized usage limit before edits and with unambiguous admission. New admissions follow the switch-filtered route order in the generated table above; a tier with no enabled route blocks admission. A permitted pre-edit provider failure advances only through the admitted plan's enabled destinations. Sessions admitted under the earlier codex-first `fallback` plan keep their saved order, subject to the current harness switches. An admitted Pi session retains its provider. Task failures, uncertain admissions, missing completion receipts, and partial work do not authorize another start. `fallback_reason` summarizes a switch, `fallback_notice` describes its automatic handling, and `fallback_detail` retains the original provider diagnostic; a successful switch clears `error`.

Exception recovery accepts only the admitted run's matching metadata and paired output. Uncertain create or prompt dispatch retains the transition and lease without provider replay. New sessions snapshot their root plan at admission, including every pending Pi destination, and record the exact selection of each active state. Removed tiers cannot be admitted.

### Provider exhaustion memory

A recognized provider usage limit (`429`, rate/usage/quota, insufficient credits) observed by `worker_status` is recorded per repository in `.work/worker-bridge/exhaustion.json`, keyed by executor and pinned model (Pi by provider and model). A provider-stated reset (`resets in 5d`, `retry_after_s`) becomes an absolute deadline; without one the skip lasts one hour, capped at 30 days. `worker_start` then skips still-exhausted routes at admission and names each skip in `fallback_notice`, so a known-dead Command Code or OpenCode Go route is not retried before the next route. The same check filters Pi fallback destinations; an already active run keeps its admitted provider. Expired entries are ignored, a malformed store fails loudly, and removing the file resets the memory.

### Pi run deadline

pi-subagents silently defaults an unset run deadline to 30 minutes; the bridge never lets that apply. One typed constant in `src/tier-policy.ts` (`PI_RUN_DEADLINE_MS`, 4 hours) is the single source for the deadline in Pi dispatches (`spawn`/`resume` carry `timeoutMs`) and in the generated native Pi profiles (`timeoutMs` frontmatter, verified at admission by `assertTierProfiles`). `worker_start` and `worker_status` surface the effective deadline as `run_deadline_ms` (`null` for backends with no wall-clock cap). A Pi run that reaches the deadline reports state `timed_out` with its partial output — distinct from a provider failure, and it releases the worktree lease without any automatic fallback or retry.

### Typed state

The routing policy is one `RootPlan` per tier (`ROOT_PLANS` in `src/policy.ts`): `{ kind: "codex-last", command, commandId?, optInRoutes?, bridgeCommand?, pi, codex }` with a non-empty ordered Pi list whose entries all carry an effort. `commandId` names the default Command Code route id; `optInRoutes` lists named Command Code pins admitted only when a lane explicitly selects them through `worker_start(..., route)`; `bridgeCommand: true` is written only into a persisted plan admitted through such an opt-in selection and admits that route through the bridge switch while the top-level Command Code harness stays off, never in `ROOT_PLANS`. `routesOf(plan)` keeps the default route order unchanged; `selectableRoutes(plan)` appends the opt-in routes separately. Both are the ordered views used by the policy export, the generated tables, `worker_model_check` and the MCP routing summary. An unsupported arrangement does not type-check, so admission performs no route-order validation. The banned-model rule is a test over every plan and a generation-time check.

A session persists that plan snapshot next to an `Execution`, plus the active route id (`route_id`) and the explicit selection (`selected_route_id`); an explicitly selected `command-code` route writes its exact pin into the plan snapshot's `command` field and an opt-in selection persists `bridgeCommand: true` and `commandId`. Every active state holds its selection: `process` (Codex or Command Code with a `CliPin` and its run), `pi` (a `PiSelection`, effort required, and the Pi session) or `transition` (the destination executor and selection, plus the previous run or Pi session it must keep as evidence). Adapters receive one `LaunchRequest` per start (`src/launch.ts`): directory, log directory, prompt, the selection, a closed access union (`read-only` or `write`), an optional resume token and the bridge-admitted leaf marker used by the managed `cmd` shim only for a bridge-admitted Command Code route. Status, resume, steering and fallback read the selection from the execution and the destinations from the snapshot, never from current policy.

`schema_version: 4` is the current record and is written for `codex-last` plans; leaf and FX plans write 3 and the earlier plans write 2, so an older bridge refuses a record it cannot follow. The optional `admitting_parent` is additive and keeps the version: older bridges ignore it (and drop it if they rewrite the record), and absence already means unknown. The top-level `backend`, `command_run` and `pi_id` fields remain as derived projections for outside readers; decoding ignores them. Decoding converts `schema_version: 1` and unversioned records whenever the execution has its own selection. The session's plan is the arrangement the record admitted: the root plans, plus the legacy `fallback-unresolved-pi` (Codex and Command Code pins but no exact Pi snapshot, such as symbolic Muse/Go destinations), `command-first` and `command-first-unresolved-pi` (no Codex lane) and `pi-first` (no execution order: Pi falls back to Command Code and Command Code is terminal). Only a plan with resolved Pi destinations can start the Pi fallback; from an unresolved plan that attempt alone fails with the "Legacy Pi fallback has no exact model snapshot; manual reconciliation required" diagnostic, and observation, resume, steering and cancellation work as before. Symbolic destinations are never resolved against current policy. Records that cannot be converted without guessing fail with a manual reconciliation diagnostic and are never replayed: a missing pin for the executor the record is on, a missing Command Code pin on a Codex or Pi record, a Pi pin without an effort, an `expert` or otherwise unknown tier, or a prohibited model. CLI continuations preserve complete snapshots. Native Pi still validates its installed capability policy: a retired native model may be refused on continuation or pending fallback, never replaced with the current pin. Unknown scope fields are rejected, matching the published schema.

MCP and CLI requests share one command spec (`src/commands.ts`). Raw arguments decode once into a typed `Command`, the MCP input schemas derive from the same field list, and both entry points dispatch on the decoded command.

## Owner endpoint (v1)

Long-lived `pi-subagent-bridge mcp` processes expose a local, versioned newline-delimited JSON-RPC 2.0 endpoint per repository so external tools (`agentctl`) can observe and control jobs admitted by that bridge process without bypassing ownership, leases, attempts, or scope. CLI subcommands (`start`, `status`, `resume`, `cancel`, `steer`) never become owners. An MCP server checks changed source against its advertised tool names and input schemas. If they still match, calls run in a fresh process, so newly started jobs have no owner; changed schemas require a server restart and identify the affected tools.

- **Identity and files**: Each MCP server process picks a random UUID `owner_id` and allocates a monotonic per-repo `owner_generation` (`>= 1`) persisted in `<repo>/.work/worker-bridge/owner/generation.json`. Once active for a repository (`--repo <dir>` on `mcp`, or any `worker_*` call targeting a repo), it creates `<repo>/.work/worker-bridge/owner/` (`0700`), binds `<owner_id>.sock` (`0600`), and writes `<owner_id>.json` (`0600`) containing `{ owner_protocol: 1, owner_id, owner_generation, pid, socket, capabilities }`. Admitted sessions store `owner: { owner_id, owner_generation }` (backward-compatible; unowned records remain readable and uncontrollable). A restarted MCP server gets a new `owner_id` and incremented `owner_generation`, never adopts older jobs, and removes its `.json` and `.sock` on clean shutdown.
- **Methods** (`owner_protocol: 1`; unknown methods return JSON-RPC `-32601`, malformed envelopes `-32600`, unknown parameter or `target` fields `-32602`):
  - `hello` -> `{ owner_protocol: 1, owner_id, owner_generation, capabilities }` where `capabilities` is `["status", "steer", "interrupt", "resume"]`.
  - `jobs` -> read-only list `[{ job_id, run_id, owner_generation, state }]` of jobs admitted by this owner.
  - `status { target }` -> read-only job snapshot (`state`, `execution_state`, `job_id`, `run_id`, `owner_id`, `owner_generation`, `admitting_parent`, worktree and usage fields). `hello`, `jobs`, and `status` never mutate leases, counts, session records, campaign acks, or providers.
  - `steer { target, command_id, note }`, `interrupt { target, command_id }`, `resume { target, command_id, feedback }` -> run the process's existing steer, cancel, and resume checks with all invariants preserved. `interrupt` requires a running latest run and never releases a lease (including `blocked_partial_work`, which remains exclusive to MCP `worker_cancel`).
  - `command { command_id }` -> read-only lookup across any owner instance's journal (`<repo>/.work/worker-bridge/owner/<owner_id>/commands.jsonl`).
- **`target` and `run_id` definition**: `target` is `{ job_id, run_id, owner_generation }`. `run_id` (`run_<32-hex>`) deterministically hashes (`sha256`) the session's current executor run: `(executor, selection, run: { pid, output, errors, started_at, proc_start }, attempts, continuations, steers)` for process executors (`codex`, `command-code`); `(selection, session_id, pi_run: { pid, startedAt, runId, log }, attempts, continuations)` for Pi (stable across in-process Pi steering); and `(to, previous_run, pi_id, attempts, continuations, steers)` for `transition`. `run_id` changes whenever `resume`, `fallback`, or CLI `steer` starts a new run. Target mismatch (wrong generation, unowned job, or non-latest `run_id`) returns `{ receipt: "rejected", reason: "stale-target" }`; terminal state alone is not stale.
- **Receipts and journal**: Controlled commands append an `admitted` record to `<repo>/.work/worker-bridge/owner/<owner_id>/commands.jsonl` after pre-checks pass and before executing effects, then append a `result` record afterward. Receipts are strictly `{ receipt: "accepted", command_id }`, `{ receipt: "rejected", reason }`, `{ receipt: "pending", command_id }`, or `{ receipt: "uncertain", command_id }`. Retrying the same `command_id` returns the recorded receipt without a second effect; `admitted` without a `result` resolves to `{ receipt: "uncertain", command_id }` without replay (including across restarts via `command`).
- **CLI client**: `pi-subagent-bridge owner <hello|jobs|status|steer|interrupt|resume|command> --repo <dir> --owner <owner_id> [--job <id> --run <id> --generation <n>] [--command <id>] [--note <text> | --note-file <path>] [--feedback <text> | --feedback-file <path>] [--timeout <ms>]` prints JSON.

## Reloading the server

Each MCP client runs its own bridge server. Source changes with unchanged tool schemas apply to subsequent tool calls; schema changes require a restart. `pi-subagent-bridge-reload` stops the server that belongs to the calling client (`--all` stops every client's, `--dry-run` lists them). It signals only the server process: workers are separate processes with on-disk state, so running workers keep running. In Claude Code, `/mcp`, then Reconnect on `pi-subagent-bridge`, restarts that session's server without the script. The script finds its target by walking up from the shell it runs in, so run it from a shell the client started, or pass `--all`.

State, prompt job files, SDK JSONL transcripts, Codex and Command Code NDJSON results live under ignored `.work/worker-bridge/`. These files may contain code and model output; keep that directory private. This is *not* an OS sandbox: ignored files, absolute-path reads, and external processes are beyond Git write-scope detection.

## Tests

```
cd tools/pi-subagent-bridge
./dev-install.sh   # once; installs the dev toolchain into .dev/ and links the installed Pi runtime
npm test
cd ../..
sh dotfiles/xsh-test.sh pi
sh dotfiles/xsh-test.sh orchestrate
TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_bridge_worker
TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_bridges
```

`npm test` covers inspection, `watch` and `campaign` (fixture logs and fake `sleep` executors; no real provider). It is an explicit developer check requiring a supported Node; the production archive does not supply that test toolchain, so `./dev-install.sh` installs the exact-pinned dev dependencies (and the pinned runtime closure, for type declarations) into the ignored `.dev/` directory, leaving the runtime `node_modules` symlink untouched. Mock tests cover scope, fallback, locking, resumes, and protocol shape but do not prove live account access or SDK catalog compatibility. Before unattended use, complete a disposable one-file worktree test of each tier, pre-edit model/quota fallback, post-edit quota refusal, same-session resume and restart recovery. Never claim these checks passed without executing them.

A parent may extend a session by one or two attempts using `worker_resume` fields `extend_attempts` and `extension_reason`, or the corresponding CLI flags. The lifetime extension cap is two; status reports the total. An extension requested on a free continuation is not recorded and reports `extension_used: false`.

Steering persists `pending_steer` before signaling and records `last_steer` on completion or failure. Process relaunches record their planned output paths before spawning; status reconciles an abandoned caller using the replacement process identity or its output, retaining the original run if no replacement started. A pending steer blocks another. Every session operation holds a `<session>.json.lock` file recording its holder's PID and start time. A lock whose holder is provably gone (no such PID, or a different start time) is recovered by the next caller; a live holder is never displaced, and a lock with no recorded holder is refused with its path so it can be removed once no bridge process is running. A 12-second shared deadline bounds the external probes and asynchronous phases; a timed-out relaunch can return `steering` for status to reconcile. A Pi delivery awaiting acknowledgement remains pending under its request ID; `worker_status` settles it from the run's steer receipts as completed or failed, or as failed once the Pi run is terminal, so the lease can release and a later steer is accepted.

## Contributor data-use exclusion

Do not use Contributor-backed Pi or FX workers for non-shareable code. An empty `.agents/no-contributor` file tracked in the primary repo or `USR_CONTRIBUTOR_MODE=deny` causes the bridge to skip Contributor Pi fallback candidates and reject Contributor SDK/FX launches. Other native clients need independent controls. A disabled Contributor lane is not a provider outage authorizing an unapproved paid model; follow only preapproved non-Contributor routes. See `docs/model-economics.md` for subscription multipliers and controlled eval criteria.
