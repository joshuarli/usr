# Pi

Enabled coding harnesses follow the tier routes and native-parent rules in [orchestrate](../dotfiles/base/.agents/skills/orchestrate/SKILL.md), generated from the root [harness switches](../harnesses.json) and typed policy. When the shared bridge is enabled, its Pi routes invoke the versioned Pi SDK delegation RPC directly, without `pi -p` or an LLM-driven subagent decision. The bridge owns cross-harness worktree leases and provider selection; pi-subagents owns native execution, completion events and retained-session continuation. See the [bridge reference](../tools/subagent-bridge/README.md#safety-and-durability).

<!-- policy:begin routing-summary -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
Bridge tiers: `scout`, `mechanic`, `worker`, `expert`. The `expert` tier admits only Pi `openai/gpt-6.3-astra` (`medium`), Pi `opencode-go/deepseek-v4.1-flash` (`max`), Pi `vercel-ai-gateway/deepseek/deepseek-v4.1-flash-1214` (`max`), then the terminal OpenRouter route Pi `openrouter/deepseek/deepseek-v4.1-flash-1214` (`max`); later routes are admission-only, and unavailable or exhausted capacity blocks the lane. Devin is native-only and never supplies bridge workers. Codex bridge workers are disabled; native Codex is unaffected. The `pi-codex-api` bridge route spends direct OpenAI API credits. It limits the requests of each turn, leaves the spending limit to the OpenAI key, and permits Astra only as its pinned expert model and effort. The OpenRouter terminal route admits only `deepseek/deepseek-v4.1-flash-1214` at each tier's pinned effort, after every included route, under strict ZDR and spend gates that fail closed. The FX worker runtime adds FX routes to scout, mechanic and worker; they fail closed when the pinned binary is unavailable or mismatched, and expert has no FX route. Claude Code expert assignments use native subagents pinned to `opus` at `medium`. Top-level OpenCode, Devin, Antigravity, Copilot CLI and Muse parents keep their native expert agents. The `god` tier is native to Codex and Claude Code only and never a bridge tier. The model families `gemini-4-carbon` and `gpt-6-astra` and `gpt-6.1-astra` and `gpt-6.2-astra` and `claude-fable` and `fable` are prohibited, including every effort variant.
<!-- policy:end routing-summary -->

For optional Nexus inference using the native Fireworks provider, see [Fireworks Nexus](nexus.md).

## Pinned, npm-free Pi runtime

Pi 1.10.0, its SDK and `pi-subagents` are built with their transitive dependencies by [`pi-build`](https://github.com/joshuarli/pi-build). That repository owns source snapshots, patches, locks, provenance and archives. [`tools/pi/runtime.pin.json`](../tools/pi/runtime.pin.json) selects the release URL, builder revision, profile, version, provenance digest, and each target archive's name, SHA-256 and size. GitHub's "latest" release flag does not select it. Supported platforms are macOS ARM64, Linux x64 and Linux ARM64, including Linux musl. The tracked settings seed `lastChangelogVersion` from the checked-in pin, so interactive startup does not rewrite the linked file; `dotfiles/pi-test.xsh` enforces the match, and a pin bump updates both in the same commit.

`sh sync tools pi` verifies the pinned archive (`pi-<profile>-<version>-<rust triple>.tar.xz`) against the pin, the release `provenance.json` and `SHA256SUMS`. The cache is `${XDG_CACHE_HOME:-$HOME/.cache}/usr/pi-releases`. Verified generations live under `${XDG_DATA_HOME:-$HOME/.local/share}/pi-runtime/releases/<sha256>`; an atomic `pi-runtime/current` symlink selects the closure shared by the launcher and bridge. An unchanged valid installation makes no network request. Each upgrade keeps the new generation and the one it replaced for rollback and removes the older ones (the version retention rule in [sync](sync.md)); reverting a pin to the previous generation reuses it without a download. A recognized previous runtime at `${XDG_DATA_HOME:-$HOME/.local/share}/pi` is preserved until explicit removal or managed uninstall.

Pi setup and bridge registration do not invoke npm, npx, or `pi install/update`. `/pi-update` is the explicit maintainer update workflow.

Pi's launcher loads `pi-subagents` from the installed local directory. Cross-host coordination is [agent mail](mail.md), which `sh sync` registers as the `agent-mail` MCP server for Pi together with the other harnesses; Pi's own extension set carries no messaging transport. Scoped SDK children do not load the mail MCP server.

The committed pin selects the `headless-usr` profile. To select another reviewed release (for example the `full` profile or a newer headless build), set `USR_PI_RUNTIME_PIN` to the absolute path of its pin file before running `sh sync tools pi`; a reviewed `full` pin can be taken from Git history. A missing selected pin fails installation without falling back. Both profiles share one runtime selection and the same bridge dependency link. Reverting a pin reuses its retained verified generation without downloading it.

The `headless-usr` profile precompiles bundled extensions. It omits maps, SDK declarations, `tsx`, esbuild, and AWS/Smithy. Bedrock requests fail with an explicit unsupported-profile error. Docs, examples, images, the interactive CLI, and OpenCode Go's existing protocols remain available.

**Changes to the Pi runtime go through `pi-build`, never local edits.** If the Pi runtime or a bundled extension (pi-subagents) needs a change, it is made in [`pi-build`](https://github.com/joshuarli/pi-build) as a snapshot update or local patch, released there, and adopted in `usr` through a reviewed release pin. Do not hand-patch the runtime or add unmanaged extensions. Tracked first-party configuration (bridge, profiles, settings) lives in `usr` and is changed there; it never requires touching the runtime.

The sole third-party exception is [pi-goal](../dotfiles/base/.pi/agent/extensions/pi-goal/PROVENANCE.md), a pinned source snapshot in `usr`. `sh sync links` exposes it to plain Pi; `pi-codex-api-interactive` explicitly loads it for the terminal UI. It is not added to the API print, batch, or child extension lists. Neither path uses the Pi package installer.

The first-party bridge, harness configuration, the consumer pin, installation and registration remain in `usr`. The [Pi build campaign](roadmap.md#campaign-pi-build) tracks the remaining headless-profile work.

**Scope:** unrelated `usr` tools may still install or update themselves with npm. This guarantee is about the Pi executable, SDK, bridge dependencies, and Pi extension setup, not every tool in full `sh sync`.

## API-credit batch jobs

[`pi-codex-api`](agent-setup.md#pi-codex-api-direct-api-credit-runs) uses the pinned
SDK with a private invocation profile and `CODEX_API_KEY` from vault. It selects
OpenAI's ordinary Responses API, holds the parent and native worker to one model
and effort (`gpt-6.2-sol` at medium, or `--model` and `--effort`), and rejects
Astra and alternate billing routes. The
normal managed Pi profile and saved credentials are unchanged. The helper
requires the verified Pi 1.10.0 release; it fails before reading vault when the
installed runtime is older, missing, or modified.

Bridge workers use a separate route on the same transport, with their own pins and request limits. It
includes a pinned Astra expert, which these launchers still refuse. See
[direct OpenAI API credit](../tools/subagent-bridge/README.md#direct-openai-api-credit-pi-codex-api).

## Interactive API-credit sessions

`pi-codex-api-interactive` opens Pi's native terminal UI on the same direct API
route. It uses the existing Pi 1.10.0 release, including its editor, file and shell
tools, skills, model picker, compaction, and session navigation. It does not require
a clean Git tree.

```sh
pi-codex-api-interactive
pi-codex-api-interactive 'Review the failing tests'
pi-codex-api-interactive --continue
pi-codex-api-interactive --resume
pi-codex-api-interactive --list-models
```

The parent defaults to `openai/gpt-6.2-sol` with `medium` reasoning. `/model`,
`--model`, and the normal thinking controls can select other direct OpenAI
Responses models and supported reasoning levels. The model picker contains only
eligible GPT models from the pinned runtime's catalog; every Astra model is
excluded. The request guard independently checks the model, endpoint, API-key
placeholder, and standard service tier before attaching the real vault key.
`--list-models` lists that catalog without opening vault or making API requests.

Native delegation uses an economical, interactive-only lane policy:

| Agent | Direct OpenAI model | Reasoning |
| --- | --- | --- |
| `pi-codex-api-scout` | `gpt-6-luna` | medium |
| `pi-codex-api-mechanic` | `gpt-6-luna` | medium |
| `pi-codex-api-worker` | `gpt-6.2-sol` | medium |
| `pi-codex-api-expert` | `gpt-6.2-sol` | medium |

There is no god tier. The parent retains its Sol/medium default and manual model
picker. The scout has only read/search/list tools. Each role has a strict
model scope, and the required child guard checks the selected model/effort pair.
Preflight checks all three direct OpenAI IDs against the pinned offline catalog
before unlocking vault; missing models fail closed, and actual account access is
only established by a live API response. Model failures are reported without
automatic fallback or escalation. The batch helper, normal Pi, and other
harnesses retain their existing policy. Children execute inside Pi in the
foreground and share the guarded API transport. Background processes, remote runners,
launch overrides, workflows and grandchildren are disabled. The subagent
extension's launch slash commands are disabled so they cannot bypass this policy;
ask the parent to delegate through its native `subagent` tool. Ordinary Pi
commands such as `/new`, `/resume`, `/fork`, `/tree`, and `/compact` remain available.

Parent sessions persist under `${XDG_DATA_HOME:-$HOME/.local/share}/pi-codex-api/sessions`
with private permissions. Use this launcher to resume them: stock Pi's exit
message can show a generic `pi` command referencing its temporary profile.
The wrapper prints the correct continuation command afterward. Invocation
settings and worker scratch state are removed on exit, while parent history and
project edits remain. `--no-session` opts out of parent history. When the terminal
supplies `OSC7577_TOKEN`, the launcher removes it from Pi's environment and
publishes an authenticated resume report for `pi-codex-api-interactive --continue`
with the launcher PID, clearing it on ordinary exit and keeping it after signal
death; print, list, version and no-session modes do not report. The batch helper
strips the token and never reports.

The launcher verifies the installed runtime and policy before unlocking vault,
keeps the key in an anonymous pipe and process memory, and preserves the real
terminal for both vault and Pi. It does not copy saved Pi logins into the API
profile. `/login` cannot save credentials there; change the key with
`vault set CODEX_API_KEY`. Ambient extensions, MCP and project configuration
remain disabled across reload and session changes. Project instructions and
skills still load. As with the batch helper, native model restrictions are not an
OS sandbox or an account spending limit.

After pulling a change that adds the command, run `sh sync links` and
`sh sync tools pi`. Plain `pi` retains its existing OpenCode Go profile; this
named command selects API billing explicitly.

## Retired Intercom companion installs

Earlier releases pinned Claude, Codex and OpenCode Intercom adapters beside the Pi
runtime and installed them under `${XDG_DATA_HOME:-$HOME/.local/share}/agent-intercom`.
USR-160 replaced them with [agent mail](mail.md). The pin no longer carries the
companions, the Pi launcher loads no Intercom extension, and `sh sync` (and
`sh sync uninstall`) removes the retired launchers in `~/.local/bin`,
the install trees, the `claude-intercom` MCP entry, `~/.pi/agent/intercom`, and an
owned OpenCode `plugins` registration. Unrecognized files in those locations are
preserved and reported. The `agent-mail` registration replaces them; see
[harness registration](mail.md#harness-registration).

## Pinned models

The generated [bridge model table](../tools/subagent-bridge/README.md) lists exact models, efforts and ordered fallbacks. `make policy` exports the same approved policy as JSON without live account checks.

Pi parent session defaults are authored in [`tools/policy/templates/pi-settings.json`](../tools/policy/templates/pi-settings.json); `make generate` renders the installed settings with only enabled provider profiles. The generated subagent fields and native profile frontmatter follow the typed nested policy. The native Pi `expert` profile and the bridge `expert` plan are separate allocations. The standard native Pi profiles all use `opencode-go/deepseek-v4.1-flash` (1214), with medium/high/high/max for scout/mechanic/worker/expert respectively. The native expert follows the Go tier policy; the bridge expert uses OpenCode Go DeepSeek 1214 Max, then Token Pass DeepSeek 1214 Max, with the pinned ZDR OpenRouter Max route as an admission-only fallback. Devin is native-only. Native Pi Go, Token Pass and OpenRouter profiles remain separate; an arbitrary OpenRouter model is not authorized for managed delegation. The SDK validates model, effort and tool allowlists independently of project overrides. Contributor Muse routes permit Meta to use prompts, code and outputs for training. The Muse SDK subscription worker lane is retired; historical Contributor Spark pins are not admitted by the current typed allowlist.

### OpenCode Go model overlay

Pi's interactive model picker reads the generated `dotfiles/base/.pi/agent/models.json` overlay, rendered from [`tools/policy/templates/pi-models.json`](../tools/policy/templates/pi-models.json) by `make generate`. It adds `muse-ember-1.1` because the pinned pi-build runtime's bundled `opencode-go.json` catalog only contains the deprecated `muse-ember-1.1-free` entry, which the live API rejects with `410 ModelDeprecated`. The authored fields follow the live OpenCode Go model list at `https://opencode.ai/inference/go/openai/v1/models` on 2026-12-17: `openai-responses` at `https://opencode.ai/inference/go/openai/v1`, `1048576` context and `270000` max output tokens, `$0.07` input and `$0.35` output per million tokens with `$0.002` cache reads, text and image input, and the `minimal` through `max` reasoning efforts with `off` hidden. Generation rejects credential fields, provider-wide overrides, unexpected providers or model ids, zero or negative pricing, and malformed limits before writing the overlay. The model-level definition adds `muse-ember-1.1` while Pi's built-in provider catalog and the pinned worker models remain unchanged. Because `models.json` merges entries by id and can only add or replace a model, the stale `muse-ember-1.1-free` picker entry cannot be removed there; removing it requires an upstream pi-build catalog update and a reviewed runtime pin.

The overlay also adds `deepseek/deepseek-v4.1-flash-1214` under `vercel-ai-gateway`, because the pinned pi-build runtime's bundled `vercel-ai-gateway.json` catalog stops at the `1017` checkpoint while the live gateway serves `1214` (verified 2026-12-20: the live `/v1/models` list and the model record, `1048576` context, `262144` max tokens, text/image input, reasoning efforts `none`/`low`/`high`/`max`). The entry deliberately omits `baseUrl` so Pi inherits the built-in `https://ai-gateway.vercel.sh` endpoint and the restricted `VERCEL_TOKEN_PASS_API_KEY` auth path; generation rejects any `baseUrl`, credential, or non-zero cost for this entry. Without it, the bridge's Token Pass probe (`runtime.getModel`) returns `null` and every Token Pass lane reports `available: false` even with a valid key.

## Why Zen is not a pin

`opencode/inkling-2-small-free` looked like a zero-cost fit for scout and mechanic, and was pinned for them. It cannot work from a headless SDK worker: **every free Zen model answers non-official-client requests with `429 FreeUsageLimitError`, regardless of account, API key, IP, session headers or quota window.** The upstream gateway only serves free capacity to traffic carrying the official OpenCode client's `User-Agent` (`opencode/…`); the `x-opencode-client`, `x-opencode-session` and `x-opencode-version` headers do not unlock it, and non-opencode User-Agents get the 429 from anywhere. Interactive opencode sessions keep working, which masks the gate completely. Verified locally against the live endpoint on 2026-11-12 (see the bridge admission logs). opencode has confirmed this is intended: "Free models are meant for use inside OpenCode … for an application integration, use a paid model or Go" ([issue](https://github.com/anomalyco/opencode/issues/43786), [issue](https://github.com/anomalyco/opencode/issues/42074), [issue](https://github.com/anomalyco/opencode/issues/42029), [issue](https://github.com/anomalyco/opencode/issues/58205)). Routing bridge traffic through the official client path would mean spoofing the client's `User-Agent`, an anti-abuse gate the bridge deliberately does not evade; a local `opencode serve` passthrough was rejected as fragile and unsupported. DeepSeek on OpenCode Go is the subscription-backed pin for the standard native Pi profiles and the bridge plans; the bridge expert has its own ordered admission plan.

## Install

Run `sh sync plan`, `sh sync`, and `sh sync doctor` from the `usr` checkout. The default tool set includes Node.js and the harnesses enabled in [`harnesses.json`](../harnesses.json). The bridge uses the SHA-256-verified local Pi runtime. When the bridge is enabled, its MCP entry is registered for Claude and Pi, and Codex uses its tracked MCP entry; when disabled, sync removes owned bridge registrations and the generated Codex config omits the bridge. The `mail-mcp` task in `tools/sync/sync_bridges.xsh` registers the `agent-mail` MCP server for Claude (`~/.claude.json`) and Pi (`~/.pi/agent/mcp.json`); Codex and OpenCode read their tracked entries, and the tracked Claude hooks call `agent-mail hook` ([details](mail.md#harness-registration)). OpenCode never registers the bridge (see `orchestrate`); sync removes an owned OpenCode registration. Sync migrates recognized legacy `usr-opencode-worker` registrations on the Claude and Pi paths without disturbing unrelated MCP connections.

The normal managed Pi profile authenticates to OpenCode Go using the existing OpenCode login. `sh sync` and the targeted `sh sync tools pi` seed this automatically when Pi and OpenCode Go are enabled: the `pi-auth` task ensures `~/.pi/agent/auth.json` carries the `opencode-go` entry below. A targeted tools run skips this seeding when `PI_CODING_AGENT_DIR` selects a separate profile. Tokens are never copied or stored — the key is a runtime command — and existing entries (a user-customised `opencode-go` or other providers) are preserved. `sh sync uninstall` leaves the credential file untouched. In the **untracked and private** `~/.pi/agent/auth.json`:

```json
{
  "opencode-go": {
    "type": "api_key",
    "key": "!opencode auth export opencode | jaq -r '.[] | select(.active) | .value.access'"
  }
}
```

When the Pi Go provider is enabled, Pi resolves the credential command at runtime. The managed OpenCode CLI remains available for credential export even if native OpenCode sessions are disabled. Pi authenticates only to OpenCode Go with that credential (exported as `OPENCODE_API_KEY`); there is no Zen access from the Pi path. Other enabled executors use their own authentication. The [generated route table](../tools/subagent-bridge/README.md) defines the current ordering. No credentials are committed.

“No models available” can occur when this authentication entry was never seeded,
even though Pi's offline catalog contains the configured models. Rerun
`sh sync tools pi` to repair a missing entry. A valid existing OpenCode login,
working credential export, and `jaq` are still required; seeding cannot repair
an expired or missing login. The API launcher has its own vault authentication
and does not depend on that OpenCode login.

`sh sync` does **not** run `pi install`, `pi update`, or npm for Pi. The tracked package list is empty and a nonempty Pi package list is treated as a sync conflict; the CLI explicitly loads its locally vendored extensions. `sh sync plan` and `sh sync doctor` inspect local postconditions without writing. The bridge uses the single installed Pi runtime, and the tracked user profiles in `~/.pi/agent/agents/` enforce the same tier contract for interactive Pi.

## Worker runtime

Each assignment gets a clean linked worktree under `.work/wt/` and an explicit scope (base HEAD, writable paths, acceptance proof, bounded attempts, stop conditions). On a Pi route, a dedicated SDK host loads the pinned pi-subagents extension and calls `subagents:rpc:v1:request` (`spawn`, async) with the exact tier/model/task. Corrections reopen the same durable SDK host session and use native `resume` with the previous run ID. Native worktree allocation is disabled because the external parent already owns the worktree.

The [bridge contract](../tools/subagent-bridge/README.md#safety-and-durability) defines permissible pre-edit fallback and persisted admission snapshots. A fallback notice or worker success record is insufficient evidence by itself. The parent independently checks proof, changed paths, HEAD, and the diff; task failures and uncertain admissions do not authorize another provider start.

This is a Git write-scope check, not an OS sandbox. Ignored paths and host-side effects require additional containment such as `sbx` or a VM.

## Coordinating a campaign

Sessions are recorded per repository under `.work/worker-bridge/`, so a parent does not need a hand-maintained lane table. Every consumer reads them through one read-only interpretation, `inspect`: it combines the saved admission, the provider receipts (Pi child records included), the recorded process identity (start time, so a reused PID is `interrupted`), and Git facts. Inspection never saves a session, creates a directory, changes a lease, signals a process, or launches a provider. Only `worker_status` advances a session (fallbacks and releasing a terminal lease) before it inspects. `worker_status.usage` is one normalized record: measured `wall_ms`, optional token categories, a reported or estimated USD cost, `provenance`, and the untouched backend value in `native`. Missing fields are `null`, never zero, so routes remain comparable without hiding what the provider did not report. Pi runs fill tokens and cost from pi-subagents' recorded artifact/event `usage` field; the bridge does not parse Pi session JSONL at runtime (those files record per-assistant `message.usage`, with `cost.totalFromProvider: false` in observed `opencode-go` entries because Pi computes cost from catalog pricing). When a usage record supplies `totalFromProvider: true`, cost is recorded as reported; otherwise Pi's recorded numeric cost is estimated with mixed provenance. An incomplete run without an ACCEPTANCE line also reports `incomplete_reason`, and resuming it with no ACCEPTANCE claim and no `STOPPED_ON` is a free continuation while `continuations < continuation_limit`; after that it consumes an attempt. A requested attempt extension is not recorded on a free continuation and reports `extension_used: false`. A worker run ending with `ACCEPTANCE: not met` and an unmatched or absent `STOPPED_ON` is automatically continued once in the same session with the fixed note "No listed stop condition applies; continue until the acceptance proof holds or a listed stop condition is established", counted against `continuation_limit`, when the worktree is untouched and no question is pending; the parent sees it in `continuations`. Runs with a valid listed stop or `ACCEPTANCE: met` are not continued, and `watch` and `inspect` remain read-only.

```
subagent-bridge inspect PATH SESSION_ID
subagent-bridge watch [--state] ROOT SESSION_ID [IDLE_MINUTES]
subagent-bridge campaign wait [--timeout DURATION] [ROOT...]
subagent-bridge campaign ack ID...
subagent-bridge campaign list [--json] [ROOT...]
```

`inspect` prints one JSON snapshot; `PATH` may be any path in the same repository (primary checkout or any worktree, including another lane's), and inspection falls back to the input's git-common-dir state when the recorded worktree was removed; another repository is refused. `watch` follows one session, polling every 15 seconds. It prints `finished: <state>` and up to 2000 characters of the final text or error and exits 0 on terminal evidence; exits 3 with `exited without terminal result (pid N); last event: ...` when the executor is gone without a receipt (or its PID was reused); exits 2 with `stalled: no executor output for M min; ...` after `IDLE_MINUTES` (default 45) only when no descendant tool process is live; prints `tool running for N min (pid P): command` and keeps waiting while one is; exits 5 when a pending worker question is waiting, printing the question ID, reason, and exact `subagent-bridge reply ...` command; exits 6 with a [resource warning](../tools/usr-hook/README.md#resource-warnings) while the worker still runs; and exits 4 with a reason when the session cannot be inspected or is blocked. A live process is `running` even if a receipt already exists. `--state` prints one state word and exits 0.

A Pi worker that asks its supervisor for a decision is blocked. `worker_status` reports `pending_questions` with the question ID, reason and body, and `attention: needs_attention`; `worker_reply` answers that exact ID through the native channel. `watch` exits 5 for that pending question and prints the exact reply command, so a background watcher does not mistake a blocked question for an uninspectable session (exit 4). An ordinary steer is refused until the question is answered, so a non-Pi parent never needs a Pi-internal tool or a transcript grep. `worker_status.tool` keeps liveness and progress distinct: a live descendant command is reported with its age, while a quiet worker with no tool running is eligible for a stall report.

Control ownership is recorded on each job. A source reload forwards the running MCP's owner identity into the fresh dispatch, so a new admission keeps its owner. After the owning client itself restarts, `worker_handoff` rebinds the persisted job to the current generation only after confirming the recorded owner process is gone; job IDs, worktree leases, process identities and command receipts survive.

`campaign wait` exits 0 and prints one `<id> <state> <cwd> <title>` line per newly terminal session (`succeeded`, `failed`, `turn_limit`, `cancelled`, `interrupted`, `timed_out`, `unknown_or_interrupted`), or exits 2 with a one-line `tick: N running` summary after `--timeout` (for example `30m`). Roots may instead be given colon-separated in `$WORKER_CAMPAIGN_ROOTS`. `campaign ack` records IDs under `${XDG_STATE_HOME:-$HOME/.local/state}/worker-campaign/acked`; it is idempotent. `campaign list` prints state, age, worktree, and any continuation/steer budgets used. `campaign list --json` prints an array of inspection snapshots: observation time, session identity, worktree, base revision and current HEAD, backend, model and effort, execution state, changed and out-of-scope paths, the worker's acceptance claim and incomplete reason, and continuation and steer budgets. Evidence that cannot be established is the string `"unknown"`, never omitted. Execution state, the acceptance claim, and scope facts are separate fields; the snapshot is a point-in-time observation, not a scheduler, daemon, or ledger.

Watch and campaign output does not release a lease or authorize reusing a worktree: a dead Pi host without a result is `unknown_or_interrupted`, and `worker_status` keeps its lease. Check `worker_status` and the actual proof before reusing a worktree.

## One-level native Pi nesting

The tracked native Pi profiles (scout, mechanic, worker, expert, and the `openrouter-*` lanes) expose `subagent` and declare ordered descendant allowlists. Every profile pins `timeoutMs: 14400000` (4 hours) so the pi-subagents 30-minute backstop never silently applies, and the bridge's own Pi dispatches carry the same deadline from one typed constant in [`policy_data.xsh`](../tools/policy/policy_data.xsh). `worker_start` and `worker_status` surface the effective deadline as `run_deadline_ms` (`null` for Codex, which has no wall-clock cap). A Pi run that reaches the deadline reports state `timed_out` with its partial output — distinct from a provider failure, and never a reason to auto-fallback or auto-retry. A required child extension registers the capability ceiling from `policy_data.xsh` in each first-level child and its descendants. The bridge checks parsed YAML profile parity and the exact modelScope before a new root launch. Nested/async children inherit that ceiling and `maxSubagentDepth = 2`; second-level agents cannot delegate again. A permitted nested launch uses `subagent({ agent: "mechanic", task: "...", options: { agentScope: "user" } })`; all other nested options are rejected.

The generated [nesting table](../tools/subagent-bridge/README.md#bounded-native-pi-nesting) lists the permitted descendants, including the native Pi expert lane. A nested call cannot select a model, override tools/provider, create a new worktree, change cwd or use workflow-script launch modes: a code-installed tool-call guard rejects those paths, alongside the upstream `allowedAgents` and depth admission checks. Nested children remain in the assigned worktree; the outer parent must check the combined diff and acceptance proof. This is *not* an OS sandbox against arbitrary shell commands.

**Nested delegation is limited to admitted native Pi routes. Process-based bridge executors remain leaves.** Their current position in the route order does not grant nesting; a separate typed, authenticated child-delegation interface would be required.

## CLI entrypoint

The `subagent-bridge` executable in `~/.local/bin` invokes the same SDK bridge when a harness cannot speak MCP:

```
subagent-bridge model-check /absolute/repo/.work/wt/task worker
subagent-bridge start /absolute/repo/.work/wt/task "Fix one bug" worker /path/scope.json /path/brief.txt
subagent-bridge status /absolute/repo/.work/wt/task usrw_SESSION_ID
subagent-bridge resume /absolute/repo/.work/wt/task usrw_SESSION_ID /path/feedback.txt
subagent-bridge cancel /absolute/repo/.work/wt/task usrw_SESSION_ID
```

`model-check` accepts any directory inside a repository. Read-only session commands (`status`, `inspect`, `watch`) accept any path in the same repository and fall back to its git-common-dir state if the recorded worktree was removed. Mutating commands (`resume`, `steer`, `reply`, `handoff`, `cancel`) accept the primary checkout or the session's own worktree and require the recorded cwd to be a linked worktree under `<repo>/.work/wt/`, not the primary checkout; `start` keeps its strict clean linked-worktree check.

It also exposes `subagent-bridge mcp` for JSON-RPC. See the [bridge reference](../tools/subagent-bridge/README.md) for schema and live acceptance checks.

### Owner endpoint (`owner_protocol: 1`)

A running `subagent-bridge mcp` server publishes a local Unix domain socket under `<repo>/.work/worker-bridge/owner/<owner_id>.sock` (`<owner_id>.json` metadata, monotonic per-repo `owner_generation`, and append-only `<owner_id>/commands.jsonl` command journal) so external coordinators can read job state (`hello`, `jobs`, `status`, `command`) and issue idempotent control operations (`steer`, `interrupt`, `resume`) targeted by `{ job_id, run_id, owner_generation }`, or via `subagent-bridge owner <subcommand> --repo <dir> --owner <owner_id> ...`. Restarted MCP servers get a new `owner_id` and generation without adopting prior jobs, and CLI commands never become owners; see [the bridge README](../tools/subagent-bridge/README.md#owner-endpoint-v1) for the full schema, `run_id` derivation, and receipt rules.

## Verification

Run `TMPDIR="$PWD/.work/tmp" sh tools/sync/run-xsh.sh test_pi_release_install` and `TMPDIR="$PWD/.work/tmp" sh tools/pi/tests/test.sh offline`, then the affected [bridge checks](../tools/subagent-bridge/README.md#tests). The runtime suite installs the pinned archive from `.work/cache/pi-releases`, downloading it once from the pinned release when that cache is empty. It skips runtime checks without a supported Node; skips are not SDK or extension proof. Offline fixtures cannot prove live provider compatibility, authentication refresh, quota, or successful account-backed tool execution. Record those separately using the disposable-worktree live gate.

The direct API checks include a fresh native TUI process without importing Pi
ahead of the launcher. Its network-disabled HTTP dispatcher checks that parent
and native worker requests carry the fixture credential, including after Pi
configures its transport. This covers the startup order that could otherwise
replace the credential guard and send the placeholder key. SDK fixtures also
check model and effective reasoning settings, including input configuration
updates used by models that support changing effort within a conversation.

Pi SDK: https://pi.dev/docs/latest/sdk · pi-subagents RPC: https://github.com/nicobailon/pi-subagents/blob/main/docs/extension-api.md
