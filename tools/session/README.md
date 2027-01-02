# Session inspector

`session-inspect` turns one local coding-agent session into a normalized record
and renders the existing Markdown handoff draft from it. It is read-only: it
never launches the source CLI, resumes a session, imports credentials, or writes
into the source harness's state.

It reads Claude Code, Codex, Pi, OpenCode, Devin, Antigravity and FX, plus XFX
sessions through XFX's versioned `session.observe/v1` producer interface and XD
tasks through `xd.xsh` JSON lines. The other harnesses documented in
`resume-session` (including OMP, best effort) still use their native transcript
paths manually until a tested reader exists.

XFX and XD adoption is tracked by the [XFX + XD adoption campaign](../../docs/roadmap.md#campaign-xfx--xd-adoption-and-harness-retirement). The XFX
reader runs `xfx observe --json` against the canonical `$XFX_STATE_HOME` store
and consumes the structured records; it never scrapes checkpoint, transcript or
log files, and XD tasks are read only through `xd.xsh` JSON lines, never by
opening the XD SQLite stores. The existing FX reader stays available for
pre-migration FX history under `$FX_HOME/sessions/v2` (`~/.fx` default), which
migration must never overwrite or delete, and for historical audit evidence
after uninstall; the Pi and Codex readers stay available for the same historical
evidence. [XFX and XD state](../../docs/xfx-xd-state.md) documents the canonical
layout, env overrides, migration boundary, backup/restore and retention rules.

The `session.observe/v1` golden fixtures are frozen from the signed contract
(`docs/session-observation.md` at XFX `6438739`) and the landed emitter at XFX
`e81fe44705354581b728f1200842a11e1a6f1c9b`; the embedded xd element fixture
follows xd `e9fcb1e` (`xd.xsh observe STORE --jsonl`). XFX `main` `8639817`
later emits per-request usage rows additively within v1 (request id, purpose,
token/cache/unknown fields, and aborted/interrupted rows); the consumer accepts
both shapes, and the fixtures keep the earlier summary-row shape. See
[`fixtures/observe-v1`](fixtures/observe-v1/README.md).

## Commands

```sh
session-inspect inspect claude <ID>
session-inspect inspect codex <ID> --json
session-inspect inspect pi latest --dir /repo --json
session-inspect inspect xfx latest --dir /repo --json
session-inspect inspect xd <TASK-ID> --json
session-inspect handoff pi <ID> --output ~/handoff.md
session-inspect handoff xfx <ID> --output ~/handoff.md
session-inspect scan claude --since 2026-12-20T16:54:58Z --match '"is_error":true' '.timestamp'
session-inspect scan xfx --since 2026-12-20T16:54:58Z '.usage[] | select(.purpose == "aborted")'
session-inspect cost claude --since 2026-12-21T00:00:00Z
session-inspect cost codex --since 2026-12-21T00:00:00Z
session-inspect cost xfx --since 2026-12-21T00:00:00Z --json
```

`scan` runs a `jaq` filter over every Claude Code, Codex, Pi or XFX record in a
time window. For Claude Code, Codex and Pi it reads one file and one record at a
time, so its memory follows the longest record rather than the store, and on a
host with a [memory budget](../../docs/host-admission.md) it runs in its own 4G
leaf; Pi resolves `$PI_CODING_AGENT_SESSION_DIR`, `$PI_CODING_AGENT_DIR/sessions`
then `~/.pi/agent/sessions`. The filter cannot use `input` or `inputs`; aggregate
the rows outside it. Lines that are not JSON are skipped, the transcript count
goes to stderr, and a missing store exits 1. For XFX it reads one validated
`session.observe/v1` document per session as a single structured record, so the
window compares the document's latest recorded timestamp, `--match` is refused,
and filters traverse `.entries`, `.usage`, `.tool_calls`, `.skills`, `.lifecycle`
and `.xd`; only the JSON observation record path is covered, not a raw XFX
stream. For XFX every document in the store is validated first and the selected
ones are held in memory together, so memory follows the whole store plus the window's selected sessions.

`cost` shows where the tokens of Claude Code sessions went: one row per session
and subagent, grouped by model, in the same window and budget as `scan`. It counts a
model call once, although a transcript repeats it for each content block and a
forked session copies it. Shares use assumed list-price ratios (uncached input 1,
5-minute cache write 1.25, 1-hour cache write 2, cache read 0.1, output 5), so they
compare work and are not a bill. The header line gives the two costs a session
structure can cut: calls that wrote more than 40,000 cache tokens after the first,
and calls that did nothing but `Poll`. `--json` prints the exact counts. For quota
and balances use [`usage`](../usage/README.md).

`cost xfx` reads the structured `usage` arrays. It counts each model request
once by `request_id` (falling back to session and row position when the emitter
leaves it null), separates `primary`, `auxiliary`, `compaction`, `aborted` and
`interrupted` requests, and keeps unknown token fields unknown (never zero). A
request without a recorded timestamp uses the session `updated_at` for the
window and is counted in `session_timestamp_fallback_calls`; when neither is
recorded it is counted in `unknown_timestamp_calls` outside the window. The
current emitter reports per-turn totals in `usage` with `request_id`, reasoning
and cache fields null and listed in `unknown`; XFX `8639817` later emits
per-request rows additively within v1. Every emitted row is still counted once.
This is the JSON observation record path; it does not depend on an emitter
stream shape. Unresolved xd effects in `doubt` or `unknown` state are listed in `unresolved_effects` regardless of the window until resolved.

`inspect xd <TASK-ID>` invokes `xd.xsh observe <store> --jsonl` in the canonical
XD store and selects one task element in the `session.observe/v1` xd task shape,
with explicit unknowns for fields the observation does not report (workspace,
payload/input/checkpoint/result content). It neither opens the database nor
starts an owner.

`inspect` verifies the exact session ID before printing anything. A missing or
mismatched ID exits 1, an invalid ID or unknown harness exits 2, and a match in
more than one location is refused rather than guessed. `--home DIR` reads
harness state under another home directory.

A session ID of `latest` (for `inspect` or `handoff`) resolves the most recently
active root session whose own recorded workspace matches the directory, using
`pwd -P` by default or `--dir DIR`. Subagent and child sessions are excluded;
matching sessions rank by their last recorded event timestamp, falling back to
transcript modification time only when the matching set records no timestamps.
No match, missing or mixed timestamps, and tied newest activity exit 1 rather
than choosing. Antigravity transcripts record no workspace, so `latest` fails
for that harness. XD tasks record no workspace, so `latest` fails for XD and
needs an exact task ID.

`inspect --json` is raw local evidence: transcript text is not redacted. Do
not paste it into a shared channel; use `handoff` for the redacted draft.

`handoff` writes a new file with mode 0600 when `--output` is given, refusing to
overwrite an existing path, or prints the draft to stdout. It redacts common
credential shapes, but it is still a local session export: review it before
sharing. The draft follows the `session-handoff` sections; source claims are
labeled as claims, and no workspace check is implied. Text that Claude Code
records as a user message but writes itself, such as hook output, skill bodies
and compaction summaries, is a system event and never the user's goal.

## Normalized record

`inspect --json` prints one object:

```json
{
  "schema": 1,
  "harness": "claude",
  "session": {
    "id": "...",
    "workspace": "/repo",
    "transcript": "/home/me/.claude/projects/...",
    "extent": {"kind": "jsonl", "bytes": 1, "lines": 1, "records": 1, "malformed_lines": 0}
  },
  "lineage": {"parent_id": null, "relation": "root", "agent_id": null},
  "events": [{"index": 0, "role": "user", "kind": "message", "text": "..."}],
  "unknowns": ["token and cost usage not extracted"]
}
```

Events are in source order and carry only fields the source actually records:
`role`, `kind` (`message`, `tool_call`, `tool_result`, `summary`, `system`,
`compaction`), `text`, `timestamp`, `tool`, `call_id`, `status`, `origin`,
`truncated`, and for XFX `committed`. `origin` is `script` for a call that a
Code Mode `REPL` script made rather than the model; the handoff draft labels
those calls and uncommitted entries. Text is capped at 20,000 characters and
tool input at 4,000; a cap sets `truncated`.

For XFX the record is additive: `session` carries `store_root`, `provenance`,
`producer` and any `worktree`; `lineage` carries `resumed_from`; events carry
`committed`; and the top-level record includes `usage`, `tool_calls`, `skills`,
`lifecycle` and `xd` arrays copied from the `session.observe/v1` document after
validation. Each validation requires the v1 fields and types, refuses another
major schema version, ignores additive unknown fields, and reports digest-only
or truncated text, missing roles/workspace/timestamps and unknown token fields
in `unknowns` instead of filling them with guesses.

`extent` states what was read: JSONL byte, line, record, and malformed-line
counts, SQLite message counts, or `observe-v1` section counts. `trailing_incomplete`
marks a malformed final record. `unknowns` names fields the reader could not
establish, such as a missing workspace, parent, timestamps, or usage; those are
never filled with guesses.

## Readers

| Harness | Source | Exact ID |
| --- | --- | --- |
| Claude Code | `$CLAUDE_CONFIG_DIR/projects` (default `~/.claude/projects`) | `sessionId`, or the subagent file stem |
| Codex | `$CODEX_HOME/sessions` and `archived_sessions` | `session_meta.payload.id` or `session_id` |
| Pi | `$PI_CODING_AGENT_SESSION_DIR`, then `$PI_CODING_AGENT_DIR/sessions`, then `~/.pi/agent/sessions` | session record `id`, or the filename suffix |
| OpenCode | `$XDG_DATA_HOME/opencode/opencode.db` | `session_v2.id` |
| Devin | `$DEVIN_SESSIONS_DIR` or `$XDG_DATA_HOME/devin/cli/transcripts`; `sessions.db` supplies metadata | root `session_id` |
| Antigravity | `$ANTIGRAVITY_HOME/brain` (default `~/.gemini/antigravity-cli/brain`) | conversation directory name |
| FX | `$FX_HOME/sessions/v2` (default `~/.fx/sessions/v2`) | session directory name and first `session_created` record's `id` |
| XFX | `$XFX_STATE_HOME` (default `~/.local/state/xfx`) via `xfx observe --json`; legacy `$FX_HOME/sessions/v2` is read through the producer when no compact session exists | `session.id` in `session.observe/v1`, verified against the requested ID |
| XD | `xd.xsh observe` over `$XD_STATE_HOME/interactive.sqlite` (default `~/.local/state/xd/interactive.sqlite`) | `task_id` in the `xd.xsh observe` JSON line |

FX logs include only turns with a `turn_committed` record; uncommitted trailing
events and interrupted turns are skipped. A tool result uses its stored blob from
`blobs/` when `artifact_ref` names one, falling back to the inline `preview`.
The FX historical reader is unchanged and remains separate from XFX; the XFX
reader never parses those files directly and migration never overwrites or
deletes FX, Pi or Codex history.

SQLite databases are opened read-only through the runtime's `sqlite` module. JSONL files are read as bytes and parsed
one record at a time, so a malformed line is counted and skipped instead of
hiding the rest of the session.

`cost codex` reads rollout transcripts under `$CODEX_HOME/sessions` and
`$CODEX_HOME/archived_sessions` (default `~/.codex`), in the same window as
`scan codex` and read-only: no `codex` binary is invoked. Each `event_msg`
`token_count` record with a timestamp in the window counts one model call,
keyed by session and record `ordinal` (falling back to record position), so a
copied or archived duplicate is skipped. Token fields come from
`info.last_token_usage`: `input_tokens`, `output_tokens`,
`reasoning_output_tokens`, `cached_input_tokens` as cache-read, and
`cache_write_input_tokens` as cache-write. The model is the most recent
`turn_context` record's `model`, else `unknown`. A `token_count` without
`info.last_token_usage` still counts as a call with all token fields unknown and
increments `missing_usage_calls`; records without a timestamp are counted in
`unknown_timestamp_calls` outside the window. A missing `sessions` and
`archived_sessions` store exits 1.

`cost pi` reads Pi assistant `message.usage` records (`input`, `output`,
`cacheRead`, `cacheWrite`, `reasoning`) from `$PI_CODING_AGENT_SESSION_DIR`,
`$PI_CODING_AGENT_DIR/sessions`, then `~/.pi/agent/sessions`, in the same window
as `scan pi`. It counts each model request once by `responseId` (falling back to
the record id), keeps missing or null token fields unknown (never zero) with the
same totals and `unknown` counts as `cost xfx`, and reports assistant messages
without a usage object in `missing_usage_calls` and requests without a recorded
timestamp in `unknown_timestamp_calls`. Pi's recorded catalog `cost` object is
not used; the report counts tokens only.

Pi and Codex cost reports read transcript records as a stream and do not invoke
`jaq`. The decoder selects top-level fields before converting their values.
An oversized integer or invalid UTF-8 inside an unselected value does not
discard the row. Selected values, including entire message and payload
objects, still have to fit XSH integers and use valid UTF-8. Malformed
JSON lines are skipped. Codex rejects a non-null `last_token_usage` that
is not an object. To check byte-for-byte report parity on the two ignored
field cases, use a checkout of `7008648d` and the pinned jaq 3.1.2 executable.
Run the witness on the pinned XSH runtime (macOS arm64 shown; use the host
triple from `bootstrap/xsh-runtime.lock`):

```sh
JAQ=/path/to/jaq sh bootstrap/xsh-run aarch64-apple-darwin bootstrap/xsh-runtime.lock \
  tools/session/tests/parity-gaps.xsh /path/to/checkout
```

The witness checks the jaq SHA-256 before running.

`cost xfx` also prints `unresolved_effects` for embedded xd effects in `doubt`
or `unknown` state, from every session in the store regardless of the time
window, until an operator resolves them with `xd.xsh resolve`; `unknown` stays
explicit in `state` and `note`. `inspect xd` and `inspect xfx --json` show the
same states read-only. See [XFX and XD state](../../docs/xfx-xd-state.md) for
the backup/restore and resolve boundary.

The `xd-fixture-cli.sh` and `xfx-fixture-observe.sh` test fixtures model the
landed XD operator CLI and producer boundary for scratch-home backup/restore
and unresolved-effect tests without a live `xd.xsh` or `xfx` binary.

## Worker records MCP adapter

`tools/session/records_mcp.xsh` (run as `sh tools/session/records-mcp.sh`) is a thin read-only
MCP server for the bridge-free witness: it answers `worker_list`,
`worker_status` and `worker_receipts` from XFX and XD durable records with no
bridge execution engine and no `.work/worker-bridge` state. The XFX child,
XFX journal and XD store readers it shares with the bridge's durable
`inspect`/`watch`/`campaign` reporting live in `tools/session/xd_records.xsh`;
this file keeps the MCP protocol, tool schemas and result projection. It speaks
line-delimited JSON-RPC 2.0 MCP on standard input and output: `initialize`,
`notifications/initialized`, `ping`, `tools/list` and `tools/call`. Successes
return `{content: [{type: "text", text: <JSON>}]}`; failures return the same
with `isError: true` and text `Error: <message>`. Failures are classified as
invalid arguments, missing resource, dependency failure or corrupt record,
and rendered to text once at that MCP boundary. An unknown tool is JSON-RPC
error `-32602`, an unknown method `-32601`.

It reads only these sources, resolved from the environment it is given:

- `FX_HOME` (default `$HOME/.fx`, with `HOME` required for defaults): child
  records at `sessions/v2/<session>/child.json` (the workspace match uses the
  resolved `cwd` against the record's `workspace`). `worker_list` lists the
  session directories whose `child.json` exists; a corrupt record anywhere
  fails the list (all-or-nothing). Records are validated as XFX `v: 1`
  records: foreign versions, missing or mistyped fields and unknown state or
  route-status values are errors, not defaults. Missing `sessions/v2` is an
  MCP error.
- `XFX_STATE_HOME` (default `$HOME/.local/state/xfx`) and `FX_HOME`: passed to
  `XFX_EXEC observe --json --session <session>` (or `xfx` on `PATH`) and
  validated through `tools/session/observe.xsh` as `session.observe/v1`; the
  usage rows and totals come from this document. A missing session is an MCP
  error for `worker_receipts`; `worker_list` reports `totals: null` for a
  child with no journal, segment or checkpoint in either store yet.
- `XFX_XD_STORE`, else `XD_STATE_HOME/fleet.sqlite` (with `XDG_STATE_HOME/xd`
  and `$HOME/.local/state/xd` defaults): the XD delegation store. A missing
  store file is an MCP error. `interactive.sqlite` is not read.
- `XD_SRC` naming the XD checkout (`<XD_SRC>/xd.xsh` runs through the current
  XSH runtime with `XSH_MODULE_PATH=<XD_SRC>`), else `xd.xsh` on `PATH`. It
  runs `xd.xsh observe <store> --jsonl` and `xd.xsh show <store> <task>`
  (read-only XD commands; `show` briefly takes XD's store gate sidecar and
  starts no owner; the SQLite file is never opened directly). XD records are
  consulted when the child record names `worker` or `lease_epoch`, and only
  the named tasks are validated: `observe` lines must be JSON objects with a
  `task_id`; the named task's element must match the `session.observe/v1`
  task shape, `xd.worker` or `xd.lease` kind and version 1, and its `show` row
  must carry the same task id and kind, task phase, verdict and a `v: 1`
  worker or lease state. A task with both a checkpoint and an outcome is
  corrupt. The lease of a worker is its recorded `lease`, else the first
  `<lease>` segment of its `<lease>/<worker>` task id.

`HOME` supplies the defaults above; `XFX_EXEC` overrides the `xfx` executable.
Every tool requires the FX_HOME child store, the XD store and the XD command;
`worker_list` and `worker_receipts` also require the XFX observe executable.

All three tools take an optional `cwd` (resolved workspace, default the
server's working directory); `worker_status` and `worker_receipts` require
`session_id`, which must match `[A-Za-z0-9][A-Za-z0-9_-]{0,127}` and is
checked before any store is opened. Unknown arguments are rejected.

- `worker_list(cwd?)` returns `{workspace, source, workers}`. Each worker row
  has `session`, `state`, `owner`, `parent`, `owner_history`
  (`[{session, at}]`), `worktree`, `branch`, `lease`, `lease_epoch`, `worker`,
  `route` (`{provider, model, effort}` or null), `worker_phase`,
  `worker_verdict` and `totals`. Rows are the child records whose recorded
  `workspace` equals `cwd`, sorted by session id.
- `worker_status(cwd?, session_id)` returns `{session, workspace, state,
  owner, parent, owner_history, lineage: {parent, relation}, pending_question,
  steers, pending_steers, route, route_status, worktree, branch, lease,
  lease_record, worker, worker_record, source}`. `pending_question` is
  `{id, text, asked_at}` while unanswered and null otherwise. `steers` is the
  recorded `steer_count` and `pending_steers` the queued notes. `lease_record`
  is `{task_id, kind, phase, verdict, state, epoch, awaiting, holder, target,
  base, branch, writable, refused, claimed_at, effects}` from the `xd.lease`
  record (`state` is `held` or `free`; `awaiting` is the next command key
  number). `worker_record` is `{task_id, kind, phase,
  task_phase, verdict, pid, start, exit, effects}` from the `xd.worker`
  record: `phase` is the worker state (`running`, `exited`, `stopped`,
  `cancelled`, `failed`), `task_phase` the XD task phase (`ready`,
  `sleeping`, `performing`, `closing`, `done`), `pid` and `start` the recorded
  identity, `verdict` the XD task verdict and `exit` the exit status when
  recorded.
- `worker_receipts(cwd?, session_id)` returns `{session, workspace, rows,
  totals, xd, source}` where `xd` is `{store, lease, worker}` with the same
  lease and worker records (null when the child has none). Each usage row is
  `{request_id, purpose, status, model, effort, input_tokens, output_tokens,
  reasoning_tokens, cache_read_tokens, cache_write_tokens, unknown}` copied
  from the XFX observation; `purpose` is `primary`, `auxiliary`, `compaction`,
  `aborted` or `interrupted`, and `status` is `completed`, `aborted`,
  `interrupted` or `failed`. `totals` has `calls`, the five token sums,
  and `unknown` (per-field count of null values). A token sum adds only rows
  that report the field and is `null` when none do; `totals` equals the sum of
  `rows` and never fills a null with zero.

It is read-only: it never starts, signals, steers or resumes a worker, writes
no state, reads no bridge state or `harnesses.json` switch, and does not
require `subagent-bridge: true`. No generated harness MCP configuration
registers this adapter while the bridge is off; start it explicitly from a
checkout (`sh tools/session/records-mcp.sh`), or point a harness MCP entry at
that command when you want the inspection tools in a session. `sh tools/xfx-adoption-witness-mcp/test.sh`
(`check:xfx-adoption-witness-mcp`) drives it over stdio against a scratch
FX_HOME and a real XD store with `xd.lease`/`xd.worker` records, including a
`harnesses.json` with `subagent-bridge: false`.

`sh tools/xfx-adoption-witness/test.sh` (`check:xfx-adoption-witness`,
[tools/xfx-adoption-witness](../xfx-adoption-witness/README.md)) is the
end-to-end bridge-free witness: it extracts a real packaged XFX archive
(`XFX_REAL_ARTIFACT`, else `~/repos/xfx/out/xfx-darwin-arm64.tar.xz`, and skips
when absent or built without `integrations/xd`), starts two scoped XD-leased
children through the packaged `xfx` and a loopback provider, kills the parent,
has a second parent session recover ownership, answer, steer, wait and cancel,
and then reads the durable receipts through this adapter with the archive's
own `xd/` directory as `XD_SRC`.

## Boss CLI adapter

`tools/session/boss_adapter.xsh` (execute layer `tools/session/boss_command.xsh`, XFX-side helper
`tools/session/boss_xfx.xsh`) serves Boss's `subagent-bridge` CLI contract
(`boss/boss/bridge.xsh`) over XFX child records (`$FX_HOME/sessions/v2/<id>/child.json`) and XD
delegation records (`tools/session/xd_records.xsh`) with no bridge engine and no
`.work/worker-bridge` state. When `harnesses.json` has `subagent-bridge: false`, the
`dotfiles/base/.local/bin/subagent-bridge` shim dispatches Boss's contract verbs to it:
`campaign list --json [ROOT...]`, `campaign ack ID...`, `status`/`cancel`/`reply`/`steer`/`resume`
on 32-hex XFX child ids, and a `start` carrying `USR_BRIDGE_PARENT_ID`. With the bridge switch on,
and for legacy `usrw_…` sessions, `campaign wait`, plain `campaign list` or a `start` without
Boss's parent key, the shim keeps the legacy bridge programs. The adapter reads no `harnesses.json`
switch.

- `campaign list --json [ROOT...]` (roots also from `WORKER_CAMPAIGN_ROOTS`) lists each root's XFX
  children whose recorded workspace belongs to the repository (worktree or repository root, matched
  by Git common dir) as the snapshot entries Boss reads: `id`, `admitting_parent` (the child
  record's `parent`, set from `USR_BRIDGE_PARENT_ID` at `start`), `worktree`, `base_revision`,
  `execution_state`, `attention`, `pending_questions` and the report fields below. The listing is
  read-only.
- `status CWD ID` reconciles a child that links an XD worker through the XD delegation CLI
  (`xd_delegate_cmd.xsh -- status STORE FX_HOME ID`: one poll observation and the lease release
  when the worker ended at its holder and epoch, as XFX's own `subagent status` does), then reads
  the durable records and answers Boss's `Report` keys: `state`, `attention`, `pending_questions`,
  `last_assistant_text`, `acceptance_claim`, `stopped_on`, `incomplete_reason`, `reason`, `error`,
  `changed_paths`, `out_of_scope_paths`, `commits_since_base` (plus `id`, `admitting_parent`,
  `worktree`, `base_revision`, `execution_state`, `head`, `head_unchanged`, `head_on_lane`,
  `title`, `backend`, `model`, `effort`, `observed_at`, `last_activity`, `xd_lease`, `xd_worker`).
  An unknown id exits 1 with `no session record at <path>`, and `CWD` must belong to the child's
  repository. States keep the bridge words: `queued`; `running` (a `question` child is `running`
  with attention `needs_attention` and `pending_questions` `[{id, reason: "question", body}]`);
  `succeeded`; `incomplete` (no `ACCEPTANCE: met` and no valid `STOPPED_ON` stop); `cancelled`;
  `failed`; `interrupted`. A child that ended (`failed`, `interrupted` or `cancelled`) while its
  XD `xd.lease` is still `held` is a held lane: `blocked_admission` when no worker or runner ever
  started, `blocked_fallback` when XFX exhausted its routes or recorded a `fallback_detail`,
  otherwise `blocked_partial_work`. Attention is `active` while `queued`/`running`, `finished` for
  settled states, `gone` for `interrupted`, and `needs_attention` for a pending question or a held
  lane.
- `cancel CWD ID` answers Boss's `Release` `{released, note}`. A held lane releases its XD lease
  with `xd_delegate_cmd.xsh -- release STORE FX_HOME ID`; an active child is cancelled through the
  XFX `subagent` cancel surface (`session.child.cancel`, which stops a recorded runner or XD
  worker by identity and releases the lease when it ends at its holder and epoch), with a still-held
  lease released the same way; an ended lane releases a held lease or answers `released: false`
  with a note.
- `start ROOT TITLE TIER SCOPE_JSON_FILE BRIEF_FILE` validates the scope (`base_revision`,
  `writable_paths` — empty only for a scout, non-empty for writers —, `acceptance_proof`,
  `attempt_limit`, `stop_on`) and reads `USR_BRIDGE_PARENT_ID` as the child's `parent` (`unknown`
  when absent, refused when invalid). It calls the installed XFX release's `subagent` start surface
  (`composition.child.perform` with the tier profile settings from
  `$FX_HOME/profiles/<tier>/settings.json`, `home` = `$FX_HOME`, and `admission` = worktree `ROOT`
  plus the scope fields). The child prompt is `TITLE`, a blank line and `BRIEF`.
- `reply CWD ID QID REPLY_FILE`, `steer CWD ID NOTE_FILE` and `resume CWD ID FEEDBACK_FILE` call
  the XFX `subagent` answer, steer and background-resume surfaces (`session.child.answer_question`,
  `session.child.request_steer`, and `composition.child.perform` `start` with `session` using the
  profile matching the recorded effort: `low` → `scout`, `max` → `expert`, else `worker`).
- `campaign ack ID...` records the ids in `$XDG_STATE_HOME/worker-campaign/acked` (private modes,
  merged and sorted under a lock) and prints nothing; the positional verbs validate their
  arguments and print one JSON answer (or one `subagent-bridge: Error:` line and exit 1).

Mutations run `tools/session/boss_xfx.xsh` under the installed release's own runtime (`bin/xsh`
with `src`, `modules` and `xd` on `XSH_MODULE_PATH`) and call
`integrations/xd/src/xd_delegate_cmd.xsh` the same way. The release resolves from `XFX_EXEC`
(default `xfx` on `PATH`; a sync-managed `~/.local/bin/xfx` launcher's `exec '<install>/xfx'`
target is read) and must contain `bin/xsh`, `src/entry_subagent.xsh`, `modules`, `xd` and
`integrations/xd/src`. Readers use `tools/session/xd_records.xsh` with `FX_HOME` child records,
`XFX_STATE_HOME`, `XD_STATE_HOME`, `XFX_XD_STORE` (else `$XD_STATE_HOME/fleet.sqlite`) and
`XD_SRC` (else `xd.xsh` on `PATH`). Boss workers run with XFX `full-access` permission mode
because a background child has no interactive prompt and its write bound is the XFX worktree
admission. `TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh bridge-boss-contract` runs the six
contract cases against real XFX child records and an XD store built from the pinned release
archive (`dotfiles/xfx_pin.xsh`); no XFX checkout is required.

## Checks

```sh
TMPDIR="$PWD/.work/tmp" sh tools/session/tests/test.sh
sh sync check --changed
```

The tool is XSH on the runtime pinned in `bootstrap/xsh-runtime.lock`; the tests run the shipped
`session-inspect` launcher against scratch homes, with SQLite fixtures built by the runtime's `sqlite` module.
The XFX and XD tests serve the shared golden fixtures from `fixtures/observe-v1` and
`fixtures/xd` through scratch `xfx` and `xd.xsh` executables, so the consumer
boundary is exercised without a live harness binary.

## Legacy FX adoption

`xfx-adopt` ([tools/xfx-adopt](../xfx-adopt/README.md)) performs the explicit
copy-on-first-use adoption of `$FX_HOME/sessions/v2` sessions into the
canonical `$XFX_STATE_HOME/sessions/v2`, leaving `$FX_HOME` in place and
read-only; `session-inspect` stays read-only and keeps reading the legacy
store. See [XFX and XD state](../../docs/xfx-xd-state.md) for the boundary.
