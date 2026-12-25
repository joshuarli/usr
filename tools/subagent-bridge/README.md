# subagent-bridge

One shared delegation bridge for coding assignments. The generated policy below and [orchestrate](../../dotfiles/base/.agents/skills/orchestrate/SKILL.md) define the enabled routes and each parent's native delegation rules. Parents own scoping, worktrees, verification, integration and cleanup. The MCP and CLI expose the same durable session state.

Use the runtime-neutral `subagent-bridge` and `subagent-bridge-reload` launchers. The old command names, MCP registration, internal package path and persisted state identifiers remain compatible during the migration.

The root `harnesses.json` switch `subagent-bridge` controls this entire bridge,
independently of native Pi and other harnesses. `make toggle-subagent-bridge` (legacy alias `make toggle-subagent-bridge`)
flips it, regenerates the affected configuration and instructions, and stages
the changes. When disabled, use native subagents directly: no bridge provider
probes, launches, resumes, fallback or scope registration. Existing MCP servers
list no worker tools. Help, `policy`, `inspect`, `watch` and `cancel` remain
available to recover existing work without starting replacements. The bridge
procedures below apply only while the switch is enabled.

New `scout`, `mechanic` and `worker` admissions prefer FX. `make bridge-use-pi` returns them to the Pi-first ladder, and `make bridge-use-fx` restores FX. Both commands regenerate and stage policy projections; repeating the same selection is a no-op. They do not enable disabled harnesses or providers, change model/effort pins, or remove the terminal ZDR route. FX is not a universal substitute for Pi, which stays the `expert` route and the lower-tier fallback; the existing route order and continuation checks remain in force. Switching back to Pi changes only new admissions: `fx-worker` is an admission preference, so admitted FX sessions keep resuming, steering and continuing while `fx` and `opencode-go` stay enabled. The canonical MCP/config/path rename remains follow-up work.

Runtime session restrictions apply before any provider probe or worker launch:

- The managed OpenCode, Devin, Antigravity and Copilot launchers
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
  bridge parent can still launch Codex as a leaf; the child's native
  marker prevents it from entering the bridge again. OpenCode Go remains a
  Pi SDK provider and does not become an OpenCode parent session.

These checks apply to the managed launchers and bridge entrypoints. They do
not remove persistent MCP registrations for other concurrent sessions or
replace the configured native harness permissions.

<!-- policy:begin routing-summary -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
Bridge tiers: `scout`, `mechanic`, `worker`, `expert`. The `expert` tier admits only Pi `opencode-go/deepseek-v4.1-flash` (`max`), Pi `vercel-ai-gateway/deepseek/deepseek-v4.1-flash-1214` (`max`), then the terminal OpenRouter route Pi `openrouter/deepseek/deepseek-v4.1-flash-1214` (`max`); later routes are admission-only, and unavailable or exhausted capacity blocks the lane. Devin is native-only and never supplies bridge workers. Codex bridge workers are disabled; native Codex is unaffected. The OpenRouter terminal route admits only `deepseek/deepseek-v4.1-flash-1214` at each tier's pinned effort, after every included route, under strict ZDR and spend gates that fail closed. The FX worker runtime puts an FX route first on scout, mechanic and worker; it fails closed when its pinned binary is unavailable or mismatched, and expert has no FX route. Claude Code expert assignments use native subagents pinned to `opus` at `medium`. Top-level OpenCode, Devin, Antigravity, Copilot CLI and Muse parents keep their native expert agents. The `god` tier is native to Codex and Claude Code only and never a bridge tier. The model families `gemini-4-carbon` and `gpt-6-astra` and `gpt-6.1-astra` and `gpt-6.2-astra` and `claude-fable` and `fable` are prohibited, including every effort variant.

| Tier | Primary | Fallback (in order) |
| --- | --- | --- |
| scout | FX `opencode-go/deepseek-v4.1-flash` (`low`, runtime `0.0.21`) | FX `gateway/deepseek/deepseek-v4.1-flash-1214` (`low`, runtime `0.0.21`); Pi `opencode-go/deepseek-v4.1-flash` (`low`); Pi `vercel-ai-gateway/deepseek/deepseek-v4.1-flash-1214` (`off`); Pi `openrouter/deepseek/deepseek-v4.1-flash-1214` (`off`) |
| mechanic | FX `opencode-go/deepseek-v4.1-flash` (`high`, runtime `0.0.21`) | FX `gateway/deepseek/deepseek-v4.1-flash-1214` (`high`, runtime `0.0.21`); Pi `opencode-go/deepseek-v4.1-flash` (`high`); Pi `vercel-ai-gateway/deepseek/deepseek-v4.1-flash-1214` (`low`); Pi `openrouter/deepseek/deepseek-v4.1-flash-1214` (`low`) |
| worker | FX `opencode-go/deepseek-v4.1-flash` (`high`, runtime `0.0.21`) | FX `gateway/deepseek/deepseek-v4.1-flash-1214` (`high`, runtime `0.0.21`); Pi `opencode-go/deepseek-v4.1-flash` (`high`); Pi `vercel-ai-gateway/deepseek/deepseek-v4.1-flash-1214` (`high`); Pi `openrouter/deepseek/deepseek-v4.1-flash-1214` (`high`) |
| expert | Pi `opencode-go/deepseek-v4.1-flash` (`max`) | Pi `vercel-ai-gateway/deepseek/deepseek-v4.1-flash-1214` (`max`); Pi `openrouter/deepseek/deepseek-v4.1-flash-1214` (`max`) |
<!-- policy:end routing-summary -->

Parents with native-only delegation use their prescribed native agents and check scope directly. Bridge-capable parents may use local scope registration for their native expert/fallback lanes, including sessions with `USR_DELEGATION=native`: `scope-check CWD SCOPE_JSON_FILE [BRANCH] --register TITLE` records a native lane, and `scope-check --lane ID` from its repository records its latest Git scope check. `campaign list` includes these lanes. This bookkeeping does not probe providers or admit a bridge worker (see `subagent-bridge scope-check -h`).

## Setup

Installation and MCP registration follow [`harnesses.json`](../../harnesses.json). `sh sync` installs Node.js and the enabled tools. When Pi is enabled, its 1.10.0 CLI/SDK plus the pinned subagents dependency comes **exclusively from the pinned, SHA-256-verified `pi-build` release archive** named in `tools/pi/runtime.pin.json`. The bridge links to the same selected dependency closure (no npm install). For enabled parents, sync registers the bridge MCP for Claude and Pi, while Codex uses tracked config. OpenCode never registers it (`sh sync` removes an owned OpenCode registration instead). `sh sync bridge` reconciles MCP registrations; foreign servers are preserved.

`sh sync plan`
`sh sync doctor`

The explicit CLI shim is installed at `~/.local/bin/subagent-bridge`. No OpenCode service or `pi -p` is needed. A scoped SDK host loads only pi-subagents and calls its `spawn`/`resume` RPC. The package owns detached child execution, session continuation, and completion artifacts. Interactive Pi loads the locally bundled subagents extension through its managed launcher; no `pi install`, `pi update`, npm or npx runs on the Pi setup path. The scoped SDK bridge continues to load only subagents and the required scoped extensions, never unrestricted Pi extension tools.

## Core-only installation and checks

The core runs on Node without npm production dependencies. Pi packages and YAML belong to the optional Pi adapter. Production routes and saved session formats remain unchanged. Missing Pi reports an unavailable optional route. Reading historical Pi process evidence does not require the SDK.

To register the bridge without installing Pi, run `sh tools/sync/run-xsh.sh bridge_worker claude install --core` from the repository root. `check --core` checks that registration. `bridge_worker pi` registers with Pi and also accepts `--core`. These commands preserve existing dependency links and companion files. Supply executable locations through `PATH`; caller locations take priority over conventional tool directories appended by the server.

For core development, run `./dev-install.sh --core` from this directory. Use a fresh checkout to verify package absence. The default developer installation includes the pinned optional adapter dependencies.

From this directory:

- `npm run test:core` checks core types and runs offline core fixtures without the optional adapter suites.
- `npm run test:no-pi` copies the source into a private fixture without runtime packages. It checks core registration, CLI admission, completion, continuation, MCP model checking, owner RPC, steering and command replay against a deterministic Codex executable. It traps Pi module loading, credential reads and Pi/npm/npx subprocesses.
- `npm run test:runtime-contract -- --adapter codex` runs the Codex, owner, session and no-Pi fixtures. Supported adapter selections are `codex` and `pi`. Without a selection it runs shared lifecycle fixtures for the subprocess adapters.
- `npm test` retains the full typecheck and fixture suite, including optional Pi adapter tests.

Fake executors prove bridge lifecycle behavior, not live provider entitlement. The core-only fixture does not qualify Linux binaries or agentctl integration.

## FX worker runtime and qualification experiment

The FX adapter has two transports, selected explicitly through `makeFxAdapter({ transport })`: `cli` runs one `fx ask --json` per turn under `src/process_supervisor.xsh`, and `acp` drives `fx acp` over stdio from the detached `src/fx_acp_supervisor.xsh`. Both supervisors are XSH programs started through `bootstrap/xsh-run`. Production routes use the `acp` transport against the sync-installed `~/.local/bin/fx`, and new admissions reach it while `fx`, `opencode-go` and `fx-worker` are enabled in `harnesses.json`, which is the default; `fx-worker: false` leaves the Pi/Codex ladder and `worker_start` has no per-run runtime selector. With `fx-worker` on, admission snapshots FX OpenCode Go first, then FX on the Vercel Token Pass gateway, then Codex, Pi OpenCode Go, Pi Vercel Token Pass and the terminal OpenRouter route for `scout`, `mechanic` and `worker`, with the resolver's pinned DeepSeek pins and `0.0.21` runtime; `expert` admits Pi OpenCode Go, then Pi Vercel Token Pass, then the terminal OpenRouter route at Max, with no FX route. The FX gateway route is FX's built-in `gateway` provider on `deepseek/deepseek-v4.1-flash-1214`: admission resolves the dedicated Token Pass key and delivers it only through a mode-0600 secret env file as `AI_GATEWAY_API_KEY`, and the route requires the `vercel-token-pass` switch as well as `fx-worker`. Admitted FX sessions continue while `fx` and `opencode-go` stay enabled, whatever `fx-worker` says. Admission checks the binary digest and version from the generated `src/policy-data.generated.ts`, mirroring `experiment/fx/pin.json`, and fails closed without substituting a different model. FX quota exhaustion is recorded like other routes and follows the same pre-edit fallback order. The experiment scripts, `spike:fx` transports and live qualification remain available. `experiment/fx/pin.json` pins the release artifact, archive and binary digests, and the qualified shell for macOS ARM64, Linux ARM64 and Linux x86-64. `experiment/fx/linux.sh arm64|amd64` runs the ACP pilot inside Alpine (musl), with Node.js from the checksum-pinned mirror artifact. Read the [original spike result](../../docs/verification/runtime-independence-fx.md) before using it.

FX writers get the shell permissions Pi writers get. Their settings ask about every shell command, and the ACP supervisor answers with `src/shell_guard.xsh`, which decides as the `shell-rule.js` guard that Pi children load does: it approves the command or rejects it, and the run continues. Bridge writers on both runtimes also run under the shared Git guard (`git-execution-guard.js` in Pi), which rejects `--no-verify` and keeps Git from opening an editor; FX gets the editor settings through its environment. FX picks its shell from the password database rather than `SHELL` and runs zsh for a login shell it does not support, so each new writer's private home also carries the approved `usr-hook shellrule` hook, which runs every command under sh emulation; the supervisor unwraps that before the guards read the command. The hook selects the shell and is not a guard: a session saved before it existed resumes without it, and a host without `usr-hook` runs commands in FX's own shell. The shell rule needs `usr-hook` too and allows a command when it cannot run it, for Pi and FX alike. Text typed into a running command goes through the same guards; polling or stopping one is approved. FX checks those session calls under its `terminal` permission, so the settings name it as well as `shell` and `bash`. Allow rules cannot replace the guards, because FX 0.0.21 matches them only against single static commands (no `&&`, pipes, redirects or double quotes), and its full-access mode ignores deny rules. Scouts keep `deny` for shell and edits. Any other permission request stops the run as blocked. Resuming a session saved under different permissions is refused as a changed configuration.

The ACP supervisor publishes the native session ID as soon as `session/new` or `session/resume` succeeds. Before prompting, it checks the effective provider, model and effort reported in `configOptions`. Cancellation, deadline and quota stops send `session/cancel`, then terminate the FX process group. A snapshot of FX's descendant tree confirms that every tool process stopped. Without that confirmation, the receipt is `unverified` and the run stays `unknown_or_interrupted`. A step-budget stop reports `turn_limit` and continues without consuming an attempt. The provider is selected in the private `settings.json`. FX 0.0.17 `acp --provider <configured name>` fails `session/new` with `-32603`.

With `delegation` set, an ACP root also receives a per-root MCP controller with `spawn`, `status`, `wait`, `cancel`, `steer` and `resume`. Children are one generation deep, and their pins come from the bridge's policy snapshot at root admission. They are bounded in count and concurrency, with one writer at a time, and capped at the root's deadline. The root's lease is held until every child is verified terminal.

The [FX migration campaign](../../docs/roadmap.md#campaign-runtime-independent-worker-bridge-and-fx) owns the remaining sequence and acceptance gates. Pi remains available until required routes and lifecycle contracts have qualified replacements.

- `npm run spike:fx -- --setup` installs the exact checked-in release into a scratch home under usr's `.work/`, using the existing verified installer.
- `npm run spike:fx -- --local-protocol` runs the real CLI against a loopback provider, including tools, continuation, hostile read-only calls and interruption.
- `npm run spike:fx -- --local-acp` runs the real binary over ACP through the shared bridge. The release binary admits only its approved connections, so the fixture serves the `omlx` one on `127.0.0.1:8000`; stop a local oMLX server first. It covers scout evidence, edits with parent checks, owner correction and replay, steering, interruption, deadline and cancellation recovery, failed-tool recovery, a writer's commit and push handoff with a rejected `--no-verify`, polling, typing into and stopping a long command, step-budget continuation, a hostile read-only run with ambient project configuration, and changed-configuration refusal.
- `npm run spike:fx -- --local` runs the CLI protocol pilot, the CLI bridge pilot and the ACP bridge pilot. No account credentials are required.
- `npm run test:fx` checks experiment types and offline supervisor/state fixtures. It does not download a binary or contact a provider.
- `npm run test:runtime-contract -- --adapter fx` adds saved-state, owner and no-Pi contracts.
- `npm run spike:fx -- --live [codex|opencode-go]` runs the bounded opt-in account pilot when its prerequisites are available. `--live codex` requires an FX-owned login and prints a handoff if absent; Go uses the intended OpenCode auth export with private secret files. Go quota exhaustion can advance through the approved fallback ladder. A fallback completion is recorded separately and does not qualify FX inference. See the [live pilot contract](../../docs/verification/runtime-independence-fx.md#live-pilot). The pilot never substitutes Gateway billing or scrapes unrelated credentials.
- `npm run bench:runtime` interleaves five adapter/bridge samples for the same local workload. Failed load gates discard timing samples and return exit 75. Native RSS samples and binary size are separate from live task performance.

New ordinary sessions write schema 4 (`codex-last`); sessions admitted under the earlier codex-first plan keep schema-2 writes, and experimental leaf sessions use schema 3. Versions 1 to 3 remain readable. FX resume tokens are runtime-tagged and bound to the original worktree, native session, model/provider/effort and private connection/control settings.

## Native-only Devin

Devin never supplies Pi or bridge workers. Its launcher, native agents, and free/Fusion switch remain independent. Existing bridge records can be inspected but cannot relaunch Devin.

## Bounded native Pi nesting

The Pi fallback is a real subagent runtime, not a prompt-only coordination promise. Its required child extension registers an inherited `allowedAgents` capability ceiling for each tier and blocks unapproved `subagent` launches (model/cwd/worktree overrides, workflow scripting, higher tiers). Upstream Pi separately enforces the depth cap at launch; an inner child cannot spawn a third layer. The bridge validates the typed tier contract against parsed agent YAML and the exact model scope **before a new child starts**. Nested calls must use `options: { agentScope: "user" }` to prevent project-scoped agent shadows; per-call model, worktree, and tool overrides fail before delegation. The pins and ceilings are authored in `tools/policy/policy_data.xsh`; the rules over them are `src/tier-policy.ts`, the required guard is `src/nested-guard.ts`, and the profile validator is `src/tier-profile.ts`.

<!-- policy:begin pi-nesting -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
| Pi parent | Allowed nested child |
| --- | --- |
| scout | scout |
| mechanic | scout, mechanic |
| worker | scout, mechanic, worker |
| expert (native Pi) | scout, mechanic, worker, expert |
<!-- policy:end pi-nesting -->

**Codex workers are leaves.** Nested Pi children share their first-level worktree, scope and write budget, and the outer parent still owns acceptance and review; native restrictions do not replace OS sandboxing, worktree diff review or acceptance proof. The CLI/MCP entrypoint is not an authorized child launcher.

## MCP tools

`worker_model_check(cwd, tier)` reports the approved routes and current availability for the requested tier. `make policy` exports the approved policy offline without probing account availability. A route whose quota is recorded as exhausted reports `available: false` with the time it resets.

`subagent-bridge claude-agent-guard` is Claude Code's `PreToolUse` hook for the `Agent` tool. It denies a native `sonnet` subagent while `worker_model_check` shows an available route for both the mechanic and worker tiers. It allows every other model, sessions with `USR_DELEGATION=native`, and a disabled bridge. If the check is still running after 10 seconds, the guard denies the call, because Claude Code would run it at the hook's own 20-second limit. If the check fails, such as outside a Git repository, the command exits 1 and Claude Code runs the call.

`worker_start(cwd, title, tier, scope, brief)` admits exactly one scoped assignment in a **clean linked worktree** at `<repo>/.work/wt/<name>`. It returns `usrw_*`; this means **admitted**, not complete. Its scope:

- `base_revision`: exact 40-character HEAD.
- `writable_paths`: no more than 20 exact relative files/prefixes; empty only for a read-only scout.
- `acceptance_proof`: one named check and expected result, or read-only file:line evidence.
- `attempt_limit`: 1 or 2, with the second only for a justified same-scope correction.
- `stop_on`: ambiguity, new dependencies, scope or contract changes, unavailable proof. One string, or a list of strings that is stored joined with `; `.

Invalid scope fields name the field, its expected type and limits, and show a one-line valid example (for example `stop_on must be one non-empty string, or a list of at most 20 non-empty strings, of at most 2000 characters in total, such as "Stop on: ambiguity; new dependency; ..."`).

When no route accepts the assignment, `worker_start` fails and releases the worktree lease, so the same worktree can be started again. A failure after a launch was attempted keeps the lease, because a worker may exist.

`worker_start` requires `cwd`. Every other tool defaults it to the directory the bridge process runs in, which for an MCP server is where the harness started. The CLI always takes `CWD`.

No backend runs in an OS sandbox, so workers have the network and host access of the user running the bridge. Records admitted with the retired `network` scope flag still decode; new requests that set it are rejected.

The admission result includes `watch`, a `subagent-bridge watch` command that blocks until the executor ends. Its idle threshold defaults to 45 minutes. While active it skips worktree scans and backs off polling from 15 to 60 seconds until output changes; inspection Git probes run at low priority when supported. A live descendant tool call is printed as `tool running for N min` and keeps the watch waiting, so a quiet log during one long command is not reported as a stall. When a Pi worker blocks on a pending supervisor question, `watch` exits 5 (distinct from uninspectable exit 4), prints the question ID, reason and body, and prints the exact `subagent-bridge reply <worktree> <session_id> <question_id> REPLY_FILE` command. The bridge has no completion callback, so run `watch` as a background task; a harness that only polls never learns that a worker finished.

`worker_status(cwd,session_id)` advances the session under its lock unless a pending-steer caller is alive (except a detached relaunch or an unacknowledged Pi steer) (pre-edit fallbacks, a blocked fallback, and releasing the lease of a terminal run), then reports what read-only inspection observes of the real backend, tier/effort, result, changed and out-of-scope paths, HEAD stability and fallback reason. It reports `pending_questions` (ID, reason and body) when a Pi worker blocks on a supervisor ask, and `tool` with the live descendant command and its age. A run with a pending question reports `attention: needs_attention`; a live tool call is progress evidence, not a stall. `owner_id`, `owner_generation` and `owner_active` name the control binding. The prompt requires the proof record to end with `ACCEPTANCE: met` or `ACCEPTANCE: not met`, and names the exact admitted provider/model id to use as the name in a `Co-Authored-By` commit trailer, so attribution comes from the record rather than the model's self-description. A run that exits cleanly without a final `ACCEPTANCE: met` reports state `incomplete`, `acceptance_claim` `not_met` or `missing`, `incomplete_reason` (for example `turn ended without an acceptance line; last assistant text: ...`), and `acceptance_blocked: true`; `incomplete` is resumable like any finished attempt. Resuming such a run with no ACCEPTANCE claim and no `STOPPED_ON` counts as a free continuation against `continuation_limit` instead of consuming an attempt while `continuations < continuation_limit`; after the cap is reached that incomplete turn consumes an attempt as before. The bridge never auto-resumes. It also reports `continuations` used against `continuation_limit`, and `steers` used against `steer_limit`. A requested attempt extension is only recorded when it is actually used; on a free continuation it is ignored and the response reports `extension_used: false` with a note. `usage` is one normalized record with measured `wall_ms`, optional token categories, reported or estimated USD `cost`, `provenance`, and the untouched provider value in `native`; fields the provider omits stay `null`, never zero. Pi runs populate `usage` from pi-subagents' completion artifacts and completion events: `<repo>/.work/worker-bridge/pi-sessions/subagent-artifacts/<runId>_<agent>_meta.json` records `usage: { input, output, cacheRead, cacheWrite, cost, turns }` (result payloads carry `results[].usage`, and emitted completion events carry top-level `totalTokens`/`totalCost`). The bridge does not parse Pi session JSONL at runtime; those files are schema evidence: `<repo>/.work/worker-bridge/pi-sessions/*.jsonl` per-assistant `message.usage` records `input`, `output`, `cacheRead`, `cacheWrite`, `reasoning`, `totalTokens` and `cost.total`, and observed `opencode-go` entries have `cost.totalFromProvider: false` because Pi computes cost from its model catalog pricing. When a Pi usage record supplies `totalFromProvider: true` (at the usage top level or as `cost.totalFromProvider`), the bridge records `cost.kind: "reported"`; otherwise its recorded numeric cost is `estimated`, with `provenance: "mixed"` when tokens are also reported. Values are read from those recorded fields only; nothing is estimated from text length. A Codex run whose recorded process is gone, or whose PID now has a different start time (a reused PID), is reported as the terminal `interrupted` state and its worktree lease is released; an alive PID with the recorded start time stays `running` and keeps the lease. The parent verifies the output and independently checks the diff; an assistant claim cannot count as test proof.

`worker_resume(cwd,session_id,feedback)` preserves the approved scope and either resumes the owned native pi-subagents child in its original SDK host session or the Codex thread. It refuses uncertain active runs, scope expansion, and depleted attempts. A `turn_limit` result, or a clean turn that ended with no ACCEPTANCE claim and no `STOPPED_ON`, is continued with `TURN_LIMIT_CONTINUATIONS` free continuations that do not consume attempts; the used count and cap are in `worker_status`.

`worker_steer(cwd,session_id,note)` redirects a **running** worker without changing its scope or write boundaries. On the Pi backend it forwards the note to the native pi-subagents `steer` RPC for the owned run. On Codex it verifies HEAD and the write boundary exactly as `worker_resume` does, interrupts the run, waits until the recorded process is proven gone, then resumes the same session and the original prompt plus `PARENT STEERING (same scope and write boundaries): <note>`. It never changes `attempts`; it is bounded by its own `steer_limit`, and it refuses to signal a PID that this bridge process does not own. A finished or non-running session is refused with a pointer to `worker_resume`.

`worker_reply(cwd,session_id,question_id,message)` answers one pending Pi supervisor ask through the native channel. It is different from `worker_steer`: the worker is blocked waiting for a decision, so a steer is refused until the question is answered. The question ID comes only from `worker_status.pending_questions`.

`worker_handoff(cwd,session_id)` rebinds a persisted job to the current owner generation after the owning MCP client restarts or the harness changes. It refuses while the recorded owner process still runs and leaves the job ID, worktree lease, process identity and command receipts intact.
`worker_cancel(cwd,session_id)` interrupts a run only while its recorded PID identity (start time, command line, cwd) still matches the record, for Codex even if started by the CLI or a restarted MCP worker; a reused PID is never signaled. A leader that exited while background descendants keep its process group alive is still signaled, because the group ID cannot be reused while the group lives. Pi interruption reaches only children held by the current process. Cancellation is not proof of termination. For Codex, a later `worker_status` can report `cancelled` and release the lease after proving the recorded process gone. Pi requires a terminal result: a dead host without one remains `unknown_or_interrupted` and keeps its lease until `worker_cancel` releases it. That call releases the lease only when no recorded process is live, any FX process tree was not reported unverified, and the worktree has no uncommitted changes; otherwise its note names what keeps the lease. It cannot see a process the record does not name, such as a detached Pi runner whose host was killed, so check for one first. A worker that already ended at a provider usage limit with partial edits (`blocked_partial_work`) is not signaled; once the parent has preserved the work, the call releases the worktree lease instead. It also releases the lease of a session whose admission never started a worker (`blocked_admission`), unless a Pi run is live in that worktree.

## Coordinating many workers

Use `subagent-bridge campaign` to discover persisted sessions, wait for notifications and print a JSON campaign snapshot, `subagent-bridge watch` to follow one session, and `subagent-bridge inspect` to print one session's snapshot. See [campaign coordination](../../docs/pi.md#coordinating-a-campaign) for commands and state-file locations.

The three commands run in XSH (`src/inspect.xsh`, `src/watch.xsh`, `src/campaign.xsh`) and share the readers under `src/session_snapshot.xsh`; `worker_status` uses the same rules in `src/inspect.ts` until the worker lifecycle moves. `test/snapshot-parity.test.ts` compares the two over the same sessions, damaged ones included, so change both together. The interpretation is read-only: provider receipts, Pi child records and the recorded process identity (start time, so a reused PID is `interrupted`). A live process is `running` even when a receipt already exists. Inspection never saves a session, creates a directory, signals a process or launches a provider; only `worker_status` advances a session. `inspect` and `watch` additionally release the worktree lease when they observe a terminal run (`succeeded`, `failed`, `turn_limit`, `cancelled`, `canceled`, `interrupted`, `timed_out`) held by that same session, so a parent `watch` releases the lease as the worker ends; they never release another session's lease. Campaign output does not release a lease, and a dead Pi host without a result is `unknown_or_interrupted`, which is not an accepted terminal result: check `worker_status` before reusing the worktree.

## CLI

Identical actions are available to harnesses without MCP:

```
subagent-bridge mcp
subagent-bridge policy
subagent-bridge model-check CWD TIER
subagent-bridge start CWD TITLE TIER SCOPE_JSON_FILE BRIEF_FILE
subagent-bridge status CWD SESSION_ID
subagent-bridge resume CWD SESSION_ID FEEDBACK_FILE [--extend-attempts N --reason TEXT]
subagent-bridge steer CWD SESSION_ID NOTE_FILE
subagent-bridge cancel CWD SESSION_ID
subagent-bridge inspect PATH SESSION_ID
subagent-bridge watch [--state] ROOT SESSION_ID [IDLE_MINUTES]
subagent-bridge campaign wait [--timeout DURATION] [ROOT...]
subagent-bridge campaign ack ID...
subagent-bridge campaign list [--json] [ROOT...]
```

Read-only session commands (`status`, `inspect`, `watch`) accept any path in the same repository (the primary checkout or any worktree, including another lane's) and resolve to the session's recorded worktree; if the recorded worktree was removed, they fall back to the input path's git-common-dir state directory. Mutating commands (`resume`, `steer`, `reply`, `handoff`, `cancel`) accept the primary checkout or the session's own worktree and require the recorded cwd to be a linked worktree under `<repo>/.work/wt/`, not the primary checkout; they refuse another repository or another lane worktree. `start` keeps its strict clean linked-worktree check under `<repo>/.work/wt/<name>`. `model-check` accepts any directory inside a repository.

For unmet acceptance, the worker ends with `STOPPED_ON: <condition>` followed by `ACCEPTANCE: not met`. Status and inspection report `stopped_on` and `stop_condition_valid`; an unlisted or missing condition makes the run incomplete, and `incomplete_reason` reports why a run without a final acceptance line is incomplete.

Inspection snapshots include `attention`: `active`, `finished`, `gone`, `needs_attention`, or `unknown`, alongside the detailed `execution_state`. Campaign wait reports every non-active session, including blocked and unknown sessions; timeout ticks count only active sessions. Watch exits 4 for sessions needing attention or with unknown state, and exits 5 for a pending worker question, printing its ID, reason, and exact `subagent-bridge reply ...` command.

A launcher that knows which coordinator session admits a job sets `USR_BRIDGE_PARENT_ID` in the environment of the MCP server or CLI. Each admission validates it as one line of 1 to 256 characters with no control characters, line separators or surrounding whitespace, and not `unknown`. An invalid value refuses the admission before the worktree lease is claimed. The value is stored unchanged as the record's optional `admitting_parent` and reported as `admitting_parent` in inspection, campaign and owner `status` snapshots. A record without the field (admitted without the variable, or before it existed) reports `"unknown"`; the bridge never infers a parent from worktrees, branches, owners or process trees. Scoped workers do not inherit the variable, so a nested admission cannot claim its coordinator's lineage.

`inspect`, `watch` and `campaign` only read bridge state except that `inspect` and `watch` release the observed session's own terminal lease (`campaign ack` writes its own acknowledgement file). `inspect` prints one JSON snapshot; `watch` and `campaign wait|ack|list` print text with documented exit codes (`watch`: 0 finished, 2 stalled, 3 exited without a terminal result, 4 uninspectable, 5 pending question). The other commands print one JSON result to stdout on success and a diagnostic on stderr on error. Run `mcp` explicitly to serve; no arguments prints usage and exits 2. Relative paths resolve against the process working directory. Pass a scope file rather than interpolating JSON into a shell command. Do not put credentials or private source into task briefs.

`subagent-bridge policy` exports approved routes, native Pi restrictions and
harness exceptions without loading the SDK, probing a provider, or reading home
configuration. `make policy` provides the same inspection directly from a checkout.
Edit the typed policy and run `make generate`; [policy projections](../policy/README.md)
explains generated ownership and read-only drift checks.

## Safety and durability

On a host with the experimental cgroup tree, every worker process the bridge spawns (Codex, the Pi SDK worker and FX supervisors) starts through `agent-admit` in its own `experimental/agent/bridge-<backend>-<id>` leaf with 4G of memory and 4096 pids, keeping its PID and environment (`src/admission.ts`, ported as `src/host_admission.xsh`). While the tree is full or the disk is below its floor, `worker_start` and `worker_resume` ask again for up to 45 s, then fail with a "host budget busy" error that gives the reason and release the admission lease; no unbudgeted worker starts. Before a fallback starts, `worker_status` removes the ended worker's leaf, waiting up to 5 s for its last process to leave, so the two never hold memory at once. If the host still has no room, the session reports `queued`, keeps its lease and its ended run, and the next `worker_status` starts the fallback. A host whose limit is below 4G, or that declares limits it does not enforce, refuses with an error that says retrying does not help. Hosts without the tree that declare no limits start workers directly, and `USR_ADMISSION=off` in the bridge's environment is the emergency opt-out. See [host admission](../../docs/host-admission.md).

Codex records process start time (Linux `/proc/<pid>/stat` field 22; macOS `ps -o lstart=`) to distinguish the owned child from a reused PID. An alive process with that identity keeps its lease; proven interruption releases it. Cross-process worktree leases and locks sit at the MCP/CLI boundary.

Codex runs use the signed-in ChatGPT account and do not use API keys. Codex runs with `--sandbox danger-full-access`, like every other backend. Codex write runs load the user's Codex config, so its goals, memories and instructions apply, with goals enabled and subagents disabled; the launch flags still pin the model, effort, sandbox and approval policy. Their prompt asks the worker to call `create_goal` with the acceptance proof as its objective. Codex scouts pass `--ignore-user-config`, because the user config can add plugins and MCP servers. Codex scouts disable shell, unified exec, computer-use, and browser tools (the code-mode host stays enabled because Codex routes every tool call, including the scout's MCP tools, through it) and expose read-only tools through a dedicated local MCP server; Codex's built-in patch tool cannot be disabled, so a scout write is caught by the Git scope check (scouts own no paths) rather than prevented.

The routing policy permits switching only for a missing executable, unavailable exact model/provider, or recognized usage limit before edits and with unambiguous admission. New admissions follow the switch-filtered route order in the generated table above; a tier with no enabled route blocks admission. A permitted pre-edit provider failure advances only through the admitted plan's enabled destinations. Sessions admitted under the earlier codex-first `fallback` plan keep their saved order, subject to the current harness switches. An admitted Pi session retains its provider. Task failures, uncertain admissions, missing completion receipts, and partial work do not authorize another start. `fallback_reason` summarizes a switch, `fallback_notice` describes its automatic handling, and `fallback_detail` retains the original provider diagnostic; a successful switch clears `error`.

Exception recovery accepts only the admitted run's matching metadata and paired output. Uncertain create or prompt dispatch retains the transition and lease without provider replay. New sessions snapshot their root plan at admission, including every pending Pi destination, and record the exact selection of each active state. Removed tiers cannot be admitted.

### Provider exhaustion memory

A recognized provider usage limit (`429`, rate/usage/quota, insufficient credits) observed by `worker_status` is recorded per repository in `.work/worker-bridge/exhaustion.json`, keyed by executor and pinned model (Pi by provider and model). A provider-stated reset (`resets in 5d`, `retry_after_s`) becomes an absolute deadline; an FX run that the provider's quota ended counts from the time FX logged the failure; without one the skip lasts one hour, capped at 30 days. `worker_start` then skips still-exhausted routes at admission and names each skip in `fallback_notice`, so a known-dead Codex or OpenCode Go route is not retried before the next route. The same check filters Pi fallback destinations; an already active run keeps its admitted provider. Expired entries are ignored, a malformed store fails loudly, and removing the file resets the memory.

### Pi run deadline

pi-subagents silently defaults an unset run deadline to 30 minutes; the bridge never lets that apply. One typed constant in `tools/policy/policy_data.xsh` (`PI_RUN_DEADLINE_MS`, 4 hours) is the single source for the deadline in Pi dispatches (`spawn`/`resume` carry `timeoutMs`) and in the generated native Pi profiles (`timeoutMs` frontmatter, verified at admission by `assertTierProfiles`). `worker_start` and `worker_status` surface the effective deadline as `run_deadline_ms` (`null` for backends with no wall-clock cap). A Pi run that reaches the deadline reports state `timed_out` with its partial output — distinct from a provider failure, and it releases the worktree lease without any automatic fallback or retry.

### Typed state

The routing policy is one `RootPlan` per tier (`ROOT_PLANS`, generated into `src/policy-data.generated.ts` from `tools/policy/policy_data.xsh`): `{ kind: "fallback", codex, command, pi }` with a non-empty ordered Pi list whose entries all carry an effort. `routesOf(plan)` is the one ordered view used by the policy export, the generated tables and the MCP routing summary. An unsupported arrangement does not type-check, so admission performs no route-order validation. The banned-model rule is a test over every plan and a generation-time check.

A session persists that plan snapshot next to an `Execution`. Every active state holds its selection: `process` (Codex with a `CliPin` and its run), `pi` (a `PiSelection`, effort required, and the Pi session) or `transition` (the destination executor and selection, plus the previous run or Pi session it must keep as evidence). Adapters receive one `LaunchRequest` per start (`src/launch.ts`): directory, log directory, prompt, the selection, a closed access union (`read-only` or `write`) and an optional resume token. Status, resume, steering and fallback read the selection from the execution and the destinations from the snapshot, never from current policy.

`schema_version: 5` is the current record and is written for `codex-last` plans; leaf and FX plans write 3, so an older bridge refuses a record it cannot follow. The optional `admitting_parent` is additive and keeps the version: older bridges ignore it (and drop it if they rewrite the record), and absence already means unknown. The top-level `backend`, `command_run` and `pi_id` fields remain as derived projections for outside readers; decoding ignores them. Records below schema 2, records carrying a retired Command Code plan pin, and records written under the retired legacy plan kinds are refused with a manual reconciliation diagnostic and are never replayed: a missing pin for the executor the record is on, a Pi pin without an effort, an `expert` or otherwise unknown tier, or a prohibited model. CLI continuations preserve complete snapshots. Native Pi still validates its installed capability policy: a retired native model may be refused on continuation or pending fallback, never replaced with the current pin. Unknown scope fields are rejected, matching the published schema.

MCP and CLI requests share one command spec (`src/commands.xsh`), from which the MCP input schemas and the command help (`src/help.xsh`) also derive. `src/cli.xsh` checks and decodes the raw arguments once and then replaces itself with `src/cli.ts --bridge-run`, which reads the decoded command from standard input and runs the worker lifecycle. `cli.ts` repeats none of these checks.

## Owner endpoint (v1)

The MCP server is XSH: `src/mcp.xsh` speaks MCP, `src/owner_endpoint.xsh` keeps the endpoint's files, answers and journal, and `src/owner.xsh` is the client. It runs each tool call (`src/cli.xsh --bridge-dispatch`) and each owner effect (`src/cli.ts --bridge-owner`, for `src/owner-effect.ts`) in a process of its own, which ends in the Node worker lifecycle. At most 24 tool calls run at once and 256 more wait; cancellations (8 and 256) and owner commands (16) have limits of their own. A waiting call is dropped when the client cancels it with `notifications/cancelled`, closes the server's input or goes away, and when the server gets SIGINT or SIGTERM; a call that already runs finishes. Node also reads the requests that XSH's JSON reader refuses, such as a text cut in the middle of an emoji (`--bridge-read`). Node keeps the compiled modules in the ignored `.cache/`, which can be deleted at any time.

One loop serves every repository, so it never waits: the first call for a repository runs `src/owner_prepare.xsh`, which asks Git for the state directory and takes the owner generation. An error in a repository's owner files fails the request that met it with `-32603` and nothing else. When a command's receipt cannot be journaled, that error and the server's stderr both name the receipt.

Long-lived `subagent-bridge mcp` processes expose a local, versioned newline-delimited JSON-RPC 2.0 endpoint per repository so external tools (`agentctl`) can observe and control jobs admitted by that bridge process without bypassing ownership, leases, attempts, or scope. CLI subcommands (`start`, `status`, `resume`, `cancel`, `steer`) never become owners. Every job that a tool call of the server starts belongs to its owner, also after a source change.

- **Identity and files**: Each MCP server process picks a random UUID `owner_id` and allocates a monotonic per-repo `owner_generation` (`>= 1`) persisted in `<repo>/.work/worker-bridge/owner/generation.json`. Taking one needs the `generation.flock` file lock, and the `generation.lock` directory that servers from before the XSH port use; a directory older than five seconds belongs to a process that died and is taken over. Once active for a repository (`--repo <dir>` on `mcp`, or any `worker_*` call targeting a repo), it creates `<repo>/.work/worker-bridge/owner/` (`0700`), binds `<owner_id>.sock` (`0600`), and writes `<owner_id>.json` (`0600`) containing `{ owner_protocol: 1, owner_id, owner_generation, pid, proc_start, socket, capabilities }`. Admitted sessions store `owner: { owner_id, owner_generation }` (backward-compatible; unowned records remain readable and uncontrollable). A restarted MCP server gets a new `owner_id` and incremented `owner_generation`, never adopts older jobs, and removes its `.json` and `.sock` on clean shutdown.
- **Methods** (`owner_protocol: 1`; unknown methods return JSON-RPC `-32601`, malformed envelopes `-32600`, unknown parameter or `target` fields `-32602`):
  - `hello` -> `{ owner_protocol: 1, owner_id, owner_generation, capabilities }` where `capabilities` is `["status", "steer", "interrupt", "resume"]`.
  - `jobs` -> read-only list `[{ job_id, run_id, owner_generation, state }]` of jobs admitted by this owner.
  - `status { target }` -> read-only job snapshot (`state`, `execution_state`, `job_id`, `run_id`, `owner_id`, `owner_generation`, `admitting_parent`, worktree and usage fields). `hello`, `jobs`, and `status` never mutate leases, counts, session records, campaign acks, or providers.
  - `steer { target, command_id, note }`, `interrupt { target, command_id }`, `resume { target, command_id, feedback }` -> run the process's existing steer, cancel, and resume checks with all invariants preserved. `interrupt` requires a running latest run and never releases a lease (including `blocked_partial_work`, which remains exclusive to MCP `worker_cancel`).
  - `command { command_id }` -> read-only lookup across any owner instance's journal (`<repo>/.work/worker-bridge/owner/<owner_id>/commands.jsonl`).
- **`target` and `run_id` definition**: `target` is `{ job_id, run_id, owner_generation }`. `run_id` (`run_<32-hex>`) deterministically hashes (`sha256`) the session's current executor run: `(executor, selection, run: { pid, output, errors, started_at, proc_start }, attempts, continuations, steers)` for process executors (`codex`); `(selection, session_id, pi_run: { pid, startedAt, runId, log }, attempts, continuations)` for Pi (stable across in-process Pi steering); and `(to, previous_run, pi_id, attempts, continuations, steers)` for `transition`. `run_id` changes whenever `resume`, `fallback`, or CLI `steer` starts a new run. Target mismatch (wrong generation, unowned job, or non-latest `run_id`) returns `{ receipt: "rejected", reason: "stale-target" }`; terminal state alone is not stale.
- **Receipts and journal**: Controlled commands append an `admitted` record to `<repo>/.work/worker-bridge/owner/<owner_id>/commands.jsonl` after pre-checks pass and before executing effects, then append a `result` record afterward. Receipts are strictly `{ receipt: "accepted", command_id }`, `{ receipt: "rejected", reason }`, `{ receipt: "pending", command_id }`, or `{ receipt: "uncertain", command_id }`. Retrying the same `command_id` returns the recorded receipt without a second effect; `admitted` without a `result` resolves to `{ receipt: "uncertain", command_id }` without replay (including across restarts via `command`).
- **CLI client**: `subagent-bridge owner <hello|jobs|status|steer|interrupt|resume|command> --repo <dir> --owner <owner_id> [--job <id> --run <id> --generation <n>] [--command <id>] [--note <text> | --note-file <path>] [--feedback <text> | --feedback-file <path>] [--timeout <ms>]` prints JSON.

## Reloading the server

Each MCP client runs its own bridge server. Every tool call uses the current source, so changes of the worker lifecycle and the tool schemas need no restart; a client that keeps an old tool list has to list the tools again. Changes of the server itself (`src/mcp.xsh` and the modules it uses) need one. `subagent-bridge-reload` stops the server that belongs to the calling client (`--all` stops every client's, `--dry-run` lists them). It signals only the server process: workers are separate processes with on-disk state, so running workers keep running. In Claude Code, `/mcp`, then Reconnect on `subagent-bridge`, restarts that session's server without the script. The script finds its target by walking up from the shell it runs in, so run it from a shell the client started, or pass `--all`.

State, prompt job files, SDK JSONL transcripts and Codex NDJSON results live under ignored `.work/worker-bridge/`. These files may contain code and model output; keep that directory private. This is *not* an OS sandbox: ignored files, absolute-path reads, and external processes are beyond Git write-scope detection.

## Tests

```
cd tools/subagent-bridge
./dev-install.sh   # once; installs the dev toolchain into .dev/ and links the installed Pi runtime
npm test
cd ../..
sh dotfiles/xsh-test.sh pi
sh dotfiles/xsh-test.sh orchestrate
TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh bridge-cli
TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh bridge-mcp
TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_bridge_worker
TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_xsh_bridges
```

`npm test` covers the worker lifecycle and the comparison of its readers with the XSH ones; `sh dotfiles/xsh-test.sh bridge-cli` covers the decoding of the worker commands and the tool schemas; `sh dotfiles/xsh-test.sh provider-access` covers credentials, the OpenRouter gate and the contributor rule; `sh dotfiles/xsh-test.sh bridge-mcp` covers the MCP server, the owner endpoint and its client; `sh dotfiles/xsh-test.sh bridge-sessions` covers `inspect`, `watch` and `campaign`. They use fixture logs and fake `sleep` executors, and no real provider. `npm test` is an explicit developer check requiring a supported Node; the production archive does not supply that test toolchain, so `./dev-install.sh` installs the exact-pinned dev dependencies (and the pinned runtime closure, for type declarations) into the ignored `.dev/` directory, leaving the runtime `node_modules` symlink untouched. Mock tests cover scope, fallback, locking, resumes, and protocol shape but do not prove live account access or SDK catalog compatibility. Before unattended use, complete a disposable one-file worktree test of each tier, pre-edit model/quota fallback, post-edit quota refusal, same-session resume and restart recovery. Never claim these checks passed without executing them.

A parent may extend a session by one or two attempts using `worker_resume` fields `extend_attempts` and `extension_reason`, or the corresponding CLI flags. The lifetime extension cap is two; status reports the total. An extension requested on a free continuation is not recorded and reports `extension_used: false`.

Steering persists `pending_steer` before signaling and records `last_steer` on completion or failure. Process relaunches record their planned output paths before spawning; status reconciles an abandoned caller using the replacement process identity or its output, retaining the original run if no replacement started. A pending steer blocks another. Every session operation holds a `<session>.json.lock` file recording its holder's PID and start time. A lock whose holder is provably gone (no such PID, or a different start time) is recovered by the next caller; a live holder is never displaced, and a lock with no recorded holder is refused with its path so it can be removed once no bridge process is running. A 12-second shared deadline bounds the external probes and asynchronous phases; a timed-out relaunch can return `steering` for status to reconcile. A Pi delivery awaiting acknowledgement remains pending under its request ID; `worker_status` settles it from the run's steer receipts as completed or failed, or as failed once the Pi run is terminal, so the lease can release and a later steer is accepted.

## Contributor data-use exclusion

Do not use Contributor-backed Pi or FX workers for non-shareable code. An empty `.agents/no-contributor` file tracked in the primary repo or `USR_CONTRIBUTOR_MODE=deny` causes the bridge to skip Contributor Pi fallback candidates and reject Contributor SDK/FX launches. Other native clients need independent controls. A disabled Contributor lane is not a provider outage authorizing an unapproved paid model; follow only preapproved non-Contributor routes. See `docs/model-economics.md` for subscription multipliers and controlled eval criteria.
