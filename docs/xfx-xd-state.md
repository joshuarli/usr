# XFX and XD state, observation and retention

This document describes the canonical on-disk boundary for XFX and XD, how usr
reads them without scraping raw stores or writing into them, and the rules for
migration, backup/restore and retention. The producer contract is
[`session.observe/v1`](https://github.com/laputa-systems/xfx/blob/64387399298d65823769bf1555e1fda228242666/docs/session-observation.md)
at XFX revision `64387399298d65823769bf1555e1fda228242666`, emitted at XFX `main`
`e81fe44705354581b728f1200842a11e1a6f1c9b`; XFX `main` `8639817` later adds
per-request usage rows (request id, purpose, uncached `input_tokens`,
`prompt_tokens`, token/cache/unknown fields, configured and observed
model/effort, and aborted/interrupted rows) additively within v1. Frozen consumer fixtures live in
[`tools/session/fixtures/observe-v1`](../tools/session/fixtures/observe-v1/README.md) and
follow xd `e9fcb1e` (`xd.xsh observe STORE --jsonl`).

## Canonical state layout

| Store | Environment override | Default path | Contents |
| --- | --- | --- | --- |
| XFX state | `XFX_STATE_HOME` | `~/.local/state/xfx` | `sessions/v2/<32-hex>/` (checkpoint, transcript entries, blobs, request/outcome/effect records), derived `index.sqlite`, and `writer-<session>.lock` when the canonical writer takes the lock |
| XD state | `XD_STATE_HOME`, else `XDG_STATE_HOME/xd` | `~/.local/state/xd` | `interactive.sqlite`, `fleet.sqlite`, and xd's `<store>.gate` / `<store>.wake` sidecars |
| Legacy FX home | `FX_HOME` | `~/.fx` | profile settings, FX-compatible `sessions/v2/<id>/log.jsonl` history, and the current emitter's `writer-<id>.lock` until the canonical writer adopts `XFX_STATE_HOME` |

`XFX_STATE_HOME` follows the XFX contract: when unset or empty it defaults to
`$HOME/.local/state/xfx`. XD follows the XD state resolver: `XD_STATE_HOME`
wins, then `$XDG_STATE_HOME/xd`, then `$HOME/.local/state/xd`. The legacy FX
home is never used as the XFX state home; `FX_HOME` retains profile settings and
FX-compatible history.

A canonical XFX session directory is `sessions/v2/<id>/`, where `<id>` is the
stable 32-hex session identity. The identity is identical across copy-on-first-
use migration and resume. `index.sqlite` is derived and rebuildable from the
files; losing it loses no authority or evidence. Session files and directories
are private (mode 0700/0600) and contain no credentials.

XD stores are SQLite databases owned by XD. usr never opens them directly. It
uses `xd.xsh` JSON lines (`observe`, `list`, `unresolved`) and the XFX `xd`
observation array documented in `session.observe/v1`; usr only invokes those
read commands, which start no owner or daemon but may take xd's
`<store>.gate` lock sidecar and open the store in WAL mode.

## Reading interface

`session-inspect` consumes the versioned producer boundary and never parses XFX
checkpoint, transcript, blob or log files, and never opens XD SQLite files:

- `session-inspect inspect xfx <ID> --json` runs `xfx observe --json --session
  <ID>` with the resolved state roots and consumes `session.observe/v1`. It
  verifies the returned `session.id`, refuses `session.observe/v2` or missing
  required v1 fields, and prints the normalized record plus `usage` (per-request
  tokens, cache read/write, cache epoch, purpose, status and explicit
  `unknown` lists), `tool_calls` (arguments/results digests and permission
  decision/resolution/outcome/guard/timeout), `skills`/Code Mode cells,
  `lifecycle`, and the embedded `xd` array.
- `inspect xfx latest --dir DIR` resolves from recorded `session.workspace.cwd`
  fields among root sessions in the canonical and legacy stores, excluding
  subagents and compaction children. Sessions rank by their last recorded
  timestamp; the fallback when a candidate set records no timestamps is the
  session directory mtime.
- `scan xfx --since TIME [--until TIME] FILTER` validates every
  `session.observe/v1` document in the canonical and legacy stores, keeps the
  selected sessions as structured records and feeds them to the filter in one
  batch; memory follows the whole store plus the selected copies, unlike the
  line-at-a-time Claude, Codex and Pi scan. The window compares the latest recorded
  timestamp in each document. `--match` is refused because a document is not a
  raw line stream. Filters can traverse `.entries`, `.usage`, `.tool_calls`,
  `.skills`, `.lifecycle` and `.xd`.
- `cost xfx --since TIME [--until TIME] [--json]` counts each model request
  once by `request_id` (a duplicate in a forked or resumed view is skipped), and
  reports `primary`, `auxiliary`, `compaction`, `aborted` and `interrupted`
  requests separately. Null token values stay unknown, never zero: totals carry
  the sum of known values plus unknown counts, or `null` when all values are
  unknown. A request with a null timestamp uses the session `updated_at` for
  the window and increments `session_timestamp_fallback_calls`; when neither is
  recorded it increments `unknown_timestamp_calls` and stays outside the
  window. The current XFX emitter reports per-turn totals in `usage` (with
  `request_id`, reasoning and cache fields null and listed in `unknown`); each
  emitted row is still counted once. This is the JSON observation record path,
  not a raw XFX stream parser. Unresolved xd effects in `doubt` or `unknown` state are listed in `unresolved_effects` regardless of the window until resolved.
- `handoff xfx <ID>` renders the existing redacted Markdown draft from the
  structured record, labeling script-origin and uncommitted entries.
- `inspect xd <TASK-ID>` invokes `xd.xsh observe <store> --jsonl` in the
  canonical XD store and returns one task element in the
  `session.observe/v1` xd task shape with explicit unknowns for fields the
  observation does not report (workspace, payload/input/checkpoint/result
  content). It neither opens the database nor starts an owner.
- `inspect fx`, `inspect pi`, `inspect codex` and their handoff, scan/cost
  historical paths remain available for pre-migration history and after
  uninstall; Pi JSONL is read by inspect, latest, handoff, scan and cost, and they never require FX, Pi or Codex to run.

The producer command must be on `PATH` as `xfx`; the XD JSON-line interface is
`xd.xsh`. A missing executable, a missing store and an unreadable store exit
non-zero with a diagnostic for `scan` and `cost`; `inspect` refuses a missing
session; consumers never guess a session or substitute another store.
Timestamps in `session.observe/v1` are epoch milliseconds or null at XFX main
`8356123` (the contract's unit for session `created_at`/`updated_at`, entries,
usage, skills, lifecycle and xd `waiting.deadline`). usr also accepts ISO 8601
strings and epoch seconds as pre-`8356123` compatibility, when the compact
emitter wrote the session directory mtime in seconds; the same applies to
`latest` and window comparisons.

## Durable session reporting

`subagent-bridge inspect`, `watch` and `campaign list/wait/ack` also answer for
XFX/XD durable sessions without a `.work/worker-bridge` record: a 32-hex XFX
child id is read from `$FX_HOME/sessions/v2/<id>/child.json`, its journal
through `xfx observe --json` (validated as `session.observe/v1` by
`tools/session/observe.xsh`) and the linked `xd.lease`/`xd.worker` records
through `xd.xsh observe`/`show`, using the shared readers in
`tools/session/xd_records.xsh` and the same environment variables as the
records MCP adapter (`FX_HOME`, `XFX_STATE_HOME`, `XD_STATE_HOME`,
`XFX_XD_STORE`, `XD_SRC`, `XFX_EXEC`). The commands stay read-only: they never
write the child record or XD store and never release an XD lease; without the
child store they fall back to bridge records only. State words, pending
questions and snapshot fields are documented in the
[subagent-bridge README](../tools/subagent-bridge/README.md#durable-xfx-and-xd-sessions).

## XFX worker lane retirement and the durable XD lane (opt-in)

The bridge's native XFX worker lane (`xfx_worker.xsh`, retired in USR-334(c)) is
deleted; XFX's native `subagent` tool replaces it. The bridge admits no XFX route, no `xfx-fallback` plan and no `xfx acp`
worker; XFX sessions delegate through the native `subagent` tool and the generated
`dotfiles/base/.fx/profiles/*/settings.json` native profiles described in
[the policy README](../tools/policy/README.md) and
[agent setup](agent-setup.md). The pinned `xfx` launcher install
(`tools/sync/xfx.pin.json`, `sh sync tools xfx`) and the generated XFX profiles
remain for native XFX and the XD lane.

Shared pieces kept until the legacy engines and the bridge command retire:

- `fx_acp_supervisor.xsh` and `fx_supervision.xsh` drive the legacy `fx acp` worker
  (`fx_worker.xsh`, `fx_run.xsh`); the supervisor no longer has an `xfx` executor
  arm or XFX broker-key cleanup.
- `xfx_provider_proxy.xsh` is the trusted-side loopback proxy for the durable XD
  lane's opencode-go route.
- `session_record.xsh` still decodes the `xfx` executor, `xfx-fallback` plans and
  stored XD turns; `fx_run.xsh` and `session_snapshot.xsh` still read FX-shaped
  receipts and report stored XFX process records read-only. `resume` and `steer`
  refuse a stored XFX worker session with the retired-lane error, `cancel` and
  `interrupt` stop its recorded supervisor through the shared FX supervisor
  termination, and `worker_rollback` still moves a settled stored XFX session to
  its incumbent FX route while `fx`, `opencode-go` and `fx-worker` allow it.

The `xfx-worker` switch now gates only the durable XD lane (`xd-run`/`xd-drive`,
`xd_lane.xsh`, `xd_owner.xsh`, `xd_delegation*.xsh`) with `xfx` and `opencode-go`:
it admits a clean worktree lane on the XFX xd driver, records an `xfx-fallback`
plan whose `xfx` target is the pinned opencode-go tier pin, drives one short owner
process per call through `xd_driver.drive`, and records the Report in the session
record and `<id>.xd.json`. The dedicated-key `gateway`, `openrouter`,
`subscription` and `stencil` pins and profiles remain typed policy data for
native XFX profiles and `usage routing`; the bridge no longer projects them as
worker routes. Production defaults stay off.

## Durable driver contract (XD-01/XD-02)

XD is inspect/steer only (`xd.xsh` list, show, unresolved, submit, signal,
cancel, resolve, prune, check, backup, observe, path and adopt); it has no
daemon, server or `run`. The durable driver is the XFX library module
`integrations/xd/src/xd_driver.xsh` (xfx PR #2/#3; xfx `main` `1ed6d7d`,
unchanged since `203e8ba` (checked 2026-12-28); contract at xfx `docs/d4-xd-driver.md`). It exports
`KIND = "xfx.turn"`, `VERSION = 1`, `kinds()`,
`turn_input(session, prompt, home, config)` returning `{v, session, home}`
(prompt, text and tool output stay in XFX's compact store; xd values are
compact receipts), `options()` returning `{crash_at, crash_operation,
stop_on_idle, store_path, permission_timeout_ms}`,
`permission_key(session, request_id)` returning `permit-<sha48>`, and
`drive(owner, name, options)` returning
`Report {status, point, outcome, verdict, due}` with status `done`, `crashed`
or `idle`. The usr owner program adds the owner `generation` and `submitted`
to the Report line. xd `main` `5a118420` (docs only since `29f527e`) records this coordinator contract in `docs/xfx-boundary.md` "Calling the durable driver from a coordinator" (lines 137-182).

The usr bridge shells out (never links) to a short XSH owner
program, one process per drive call holding the store's single-owner lock, as
`OWNER_SCRIPT` in xd `fixtures/pilot.xsh` (`dev/pilot.xsh` writes it as
`owner.xsh`): `xdrt.open(store, xd_driver.kinds())`, submit root
`model.Child(name: <task>, kind: xd_driver.KIND, version: xd_driver.VERSION,
input)` with `xdrt.submit(owner.db, root, time.now())` once, `cd workspace {
xd_driver.drive(owner, <task>, options) }`, `xdrt.close(owner)`, then print
the Report as one JSON line. `stop_on_idle: true` drives until idle/Done and
`store_path: store` points the gate at the store's sidecars. Runtime pins:
usr's `bootstrap/xsh-*.lock` pins shared XSH
`release-12ec751eb459b63b7dc98f3336f4f07507a530ba` (XD dense all-null fix; xfx
main `1ed6d7d` and its `be6d598` archive source pin the same release; xd `main` `5a118420` still pins `52c07fac`);
`XSH_MODULE_PATH` is the XMCP module tree (`XFX_MODULES`, the
checkout's `modules`, the installed pinned XFX payload or the xfx dev cache),
the XFX checkout's `src` and `integrations/xd/src`, and the XD checkout. The
applied XFX turn through the driver needs neither the XFX release artifact nor
`xfx acp`.

usr's entrypoint is the bridge CLI `subagent-bridge xd-run CWD TITLE TIER
SCOPE_JSON_FILE BRIEF_FILE [--store PATH] [--xfx-src DIR] [--xd-src DIR]` and
`subagent-bridge xd-drive CWD SESSION_ID ...`, both opt-in behind `xfx-worker`
(off by default; `xfx` and `opencode-go` must also be enabled) and refused by
the native-parent and `USR_DELEGATION` restrictions. Admission reuses the
clean-worktree lane check, `worktree_lease.claim`/`ensure`, the session record
with `execution.kind: "xd"` (an XFX target and `xd` turn fields), the CLI
owner field (`USR_BRIDGE_OWNER_ID`/`GENERATION` when set) and a per-session
receipt `<id>.xd.json` under `.work/worker-bridge/`. The store path is
explicit: `--store`, else `XD_STATE_HOME/fleet.sqlite`,
`$XDG_STATE_HOME/xd/fleet.sqlite` or `$HOME/.local/state/xd/fleet.sqlite`;
the XFX home is `XFX_STATE_HOME` or `$HOME/.local/state/xfx`. One short XSH
owner process (`tools/subagent-bridge/src/xd_owner.xsh`) per drive call
opens the store, submits the root task `usr-<32-hex xd session>` once and
drives it with `xd_driver.drive` inside the worktree; the entrypoint starts
the existing trusted-side `xfx_provider_proxy.xsh` on the pinned
opencode-go route in an `agent-admit` leaf and runs the owner in another, so
no provider token enters the owner. The Report's status, verdict, generation
and outcome are recorded in the session record and receipt; `status`/`inspect`
observe it (`succeeded`, `failed`, `cancelled`, `waiting`, `interrupted`,
`unknown_or_interrupted`, `running`), the lease releases for settled states,
and `xd-drive` reconciles a crashed or idle task under a new owner
generation (a concurrent `xd-drive` of a session whose recorded owner is still alive is refused, and `cancel`/`interrupt` refuse an XD lane because the XD store owns cancellation: cancel with `xd.xsh cancel STORE ...` and reconcile with `xd-drive`). Outside observation stays `xd.xsh observe STORE --jsonl` with no
ownership. With `USR_XD_DELEGATE=1` the same lane consumes XD's durable delegation records instead: the worktree lease is the `xd.lease` record `w_<sha256(cwd)>` claimed with holder, epoch, target, base, writable paths, branch and the scope verdict in one commit (a refused scope leaves it free and creates no lane), the owner is an `xd.worker` child launched detached with a `Once` launch reconciled by identity, polled by deadline, its exit status read from `<log>.exit` and stopped by identity on cancellation; the lease is released when the worker ends at its holder and epoch, `cancel`/`interrupt` mark the worker and turn task cancelled in the store and run the compensated stop, and `xd-drive` reconciles a crashed owner from the store. The fixture `tools/xfx-adoption-xd/` (`check:xfx-adoption-xd`)
proves default-off refusal, the admitted drive, lease release, concurrent
claim refusal, `xd-drive`, outside observation and isolation offline with a
scripted loopback upstream, plus the `USR_XD_DELEGATE=1` lease and worker
records, cancellation and crash recovery. The XFX D4 fixture
`integrations/xd/tests/driver.xsh` prints 28 `D4 ... ok` lines at xfx main
`912f626` (archives from `c165696`, built on XSH `12ec751eb`) under the shared
XSH release `12ec751eb` (observed 2026-12-27 under the extracted
release-912f626 archive; also 28/28 under `52c07fac` at `871e348`); the
`step.config_of` arity drift at `287e93e` was fixed at `73ff183`.

## Claude Code delegation guard

The Claude Code `PreToolUse` guard for the `Agent` tool is the standalone usr
adapter `tools/claude-agent-guard/main.xsh` (`~/.local/bin/claude-agent-guard`),
wired from `dotfiles/base/.claude/settings.json`. It asks the bridge's read-only
`worker_model_check` through `tools/claude-agent-guard/route_check.xsh`, which
still imports the bridge sources and reads `.work/worker-bridge/exhaustion.json`;
moving that route check off the bridge is the remaining BR-12 coupling.

## Copy-on-first-use migration boundary

XFX's roadmap at `1ed6d7d` listed the canonical XDG state layout with
copy-on-first-use migration as remaining usr adoption work, and xfx
`docs/session-observation.md` states the copy-on-first-use rule. usr implements
it as the explicit, opt-in utility `xfx-adopt` (`tools/xfx-adopt/adopt.xsh`,
run as `sh tools/xfx-adopt/run.sh [--json]`); `sync`, `session-inspect` and
`cleanup-sessions` never run it. It copies legacy FX-compatible sessions from
`$FX_HOME/sessions/v2/<id>/` (default `~/.fx`) into
`$XFX_STATE_HOME/sessions/v2/<id>/` (default `~/.local/state/xfx`), honouring
both overrides (absolute paths without `.` or `..` segments, non-overlapping
homes); a missing legacy store is a no-op that creates no state home. XD's own
state home adoption is xd-owned (`xd.state.adopt` in `xd/state.xsh`, `xd.xsh
adopt NAME LEGACY`, xd `docs/design.md` §State home) and usr never performs or
touches it.

The rules below are the migration boundary:

1. The session is copied from the legacy location under a temporary hidden
   sibling, each copied file's SHA-256 digest is verified against its source,
   files and directories are fsynced, and the copy is published atomically
   with `rename_noreplace` under `$XFX_STATE_HOME/sessions/v2/<id>/`. File
   modes are 0600 and directory modes 0700. `log.jsonl` and all sibling regular
   files and `blobs/` are copied except the top-level `lock`.
2. The original `$FX_HOME` files stay in place: migration never overwrites,
   truncates, moves or deletes `~/.fx`. It does not touch `~/.pi`, `~/.codex`
   or the XD stores (`$XD_STATE_HOME`, `$XDG_STATE_HOME/xd`) either. Symlinked
   roots, session directories and entries, active writer locks (`lock` and
   `writer-<id>.lock`), and malformed, truncated or foreign logs (missing final
   newline, invalid JSON, or a `session_created` ID mismatch) are refused with
   no canonical entry.
3. Session IDs are preserved exactly (safe IDs `[A-Za-z0-9_-]{1,128}`). If a
   canonical compact store already exists for an ID (`checkpoint.json`,
   `outcome.json` or `transcript/`), it wins and the legacy log is not copied
   over it. An existing canonical `log.jsonl` with the same digest is
   `already`; a differing log is `refused` without overwrite, and any other
   existing canonical entry is never overwritten.
4. An interrupted activation leaves only a hidden temporary unpublished
   directory (`.ID.RANDOM.tmp` under `sessions/v2`); the legacy original and
   any previously published canonical session remain intact. A failed copy
   removes its temporary directory; re-running migration publishes the verified
   copy or reports the existing canonical session.
5. Canonical tooling (`session-inspect` XFX/XD readers and `cleanup-sessions`
   XFX coverage) never uses the legacy paths as an XFX deletion target. The
   legacy readers stay separate and read-only.

The consumer fixtures in `tools/session/tests/test.xsh` create legacy
`~/.fx`, `~/.pi` and `~/.codex` files, run the XFX inspect, latest, handoff,
scan and cost paths, and assert that none of the legacy files change or
disappear. The migration fixture in `tools/xfx-adopt/tests/test.xsh`
(`check:xfx-adopt`) proves fresh copies and digests with `$FX_HOME`, Pi, Codex
and XD untouched, no-op reruns, canonical compact and identical-log
precedence, refusal of differing logs, corrupt or truncated logs, symlinks,
active locks, read-only targets and invalid paths, recovery from an interrupted
staging directory and failed copy, historical FX/Pi/Codex readers and
`cleanup-sessions` preservation after adoption, and (with `XFX_REAL_ARTIFACT`)
the pinned `xfx observe --json` reporting the migrated session from the
canonical state home with `provenance: "legacy"`.

## Backup and restore

Stop XFX writers and XD owners before taking a backup, or accept that an automatic backup is a crash-consistent snapshot:

- XFX: copy `$XFX_STATE_HOME/sessions/v2` (and optionally the rebuildable
  `index.sqlite`) to a private backup location, preserving modes and the
  32-hex directory names. A backup taken while a writer is active can contain
  a `request.json` or `effect-<turn>-<key>.json`; treat it as suspect.
- XD: `xd.xsh backup interactive <file>` (or `fleet`) uses `VACUUM INTO` a mode 0600
  `<file>.partial`, sets `restored=1` in the copy, syncs and renames it to `<file>`,
  refusing an existing `<file>` or `<file>.partial`; the source stays unmodified.
  The canonical stores are `xd.xsh path interactive`/`fleet`; `xd.xsh check` verifies.

Restore never overwrites an existing canonical store:

- Restore XFX sessions into an empty `$XFX_STATE_HOME/sessions/v2` or a new
  scratch state home, then verify session IDs and digests before moving the
  restored state into place.
- XD has no restore-into command: a restored store is opened as the canonical
  store only when the original is no longer running. Its first open bumps the
  generation to `max(generation+1, wall-clock ms)`, sets `restored=2` and puts
  pending, in-flight and new effects in `doubt`; effects already `unknown` stay
  `unknown` and wait for `xd.xsh resolve`. Signals after the backup are not in the
  copy; never run the original and restored copies at the same time.
- On restore, any XFX session carrying an `effect-<turn>-<key>.json` record, or
  referenced by an unresolved XD effect or live task, is unresolved evidence in
  doubt. `cleanup-sessions` refuses to delete it, and the readers expose its
  lifecycle, committed/uncommitted entries and effect records rather than
  claiming a restore was clean.

`tools/session/tests/test.xsh` (`xd-backup-restore-preserves-state-and-classifies-doubt`)
runs the procedure in scratch homes against a fixture that models the landed XD
CLI contract (xd `main` `22c99917`; no XD binary runs): it copies XFX sessions, runs `xd.xsh backup`, refuses existing backup
targets and canonical-store overwrites, opens the backup as the restored store,
and proves generation bump, doubt classification, unknown retention, post-backup
signal exclusion, restore digests, check/path, and `cleanup-sessions` retention of
effect-carrying, XD-referenced and live-task sessions with no silent data loss.
The readers expose lifecycle events, committed flags and the XD `xd` array with
effect states; they do not read XFX `effect-*.json` files directly.

## Retention and refusal rules

`cleanup-sessions` keeps historical FX and Pi coverage and adds XFX
coverage limited to the canonical `$XFX_STATE_HOME/sessions/v2/<id>/`
directories. It never follows a symlinked state root, `sessions` directory,
store root or session entry; a symlinked entry is neither measured nor removed.
It never touches `~/.fx`, `~/.pi` or `~/.codex` through the XFX path. `~/.codex`
is not a cleanup harness at all: its history, archived sessions, config and
credentials are preserved read-only.

An expired canonical XFX session is retained (counted per harness in JSON and
text) when any of these hold:

- a `writer-<id>.lock` is actively held by a running XFX or XD writer (checked in
  the canonical state home, the session directory and the legacy FX home, for
  the same preserved session ID);
- the session directory contains an `effect-<turn>-<key>.json` in-flight effect
  record;
- `xd.xsh unresolved` reports an effect whose payload references the session,
  or `xd.xsh list` reports a live task whose input references it;
- an existing canonical XD store cannot be verified: `xd.xsh` is missing or
  its command fails or returns malformed or unmappable rows, a store path is
  not a regular file (a symlink or directory), or the XD state home itself is
  not a real directory; the consumer then cannot prove the session is
  unreferenced and retains it, with the retained note naming the failure.

Only canonical 32-hex session directories under `sessions/v2` are candidates;
temporary staging and other directories (`.tmp`, `notes`, symlinks) are never
removed.

XD stores themselves are not deleted by age: finished tasks are pruned with
`xd.xsh prune`, and unresolved effects stay until `resolve`. Historical FX and
Pi stores keep their existing `cleanup-sessions` age rules; `~/.codex` history
and credentials are preserved read-only; they are separate from the canonical
XFX store and from its refusal checks.

## Historical readers

After FX, Pi or Codex is uninstalled, `session-inspect` still reads historical
FX (`$FX_HOME/sessions/v2`), Pi (`~/.pi/agent/sessions`) and Codex
(`$CODEX_HOME/sessions`, `archived_sessions`) records through their existing
readers, and `handoff` still renders their drafts. The XFX observation reader
can also read a session whose provenance is `legacy`; `provenance` and
`store_root` identify that the records came from the FX-compatible store. No
migration or cleanup step removes those stores.

## Uncertain effect accounting and operator resolve

`cost xfx` lists every embedded xd effect whose state is `doubt` or `unknown` in
`unresolved_effects` (JSON) and a trailing text block, from every session in the
store regardless of the time window, until an operator resolves or reconciles
it; settled `applied`, `rejected`, `not_applied` and `resolved` effects, and
ordinary `pending` effects, are excluded. `unknown` stays explicit in the
reported state and note. `inspect xd` and `inspect xfx --json` expose the same
effect rows read-only; usr never writes an XD store and executes only `xd.xsh`
read commands (`observe`, `list`, `unresolved`).

Recovery is XD-owned: `xd.xsh resolve <store> <task> <number> applied <json>`
records `applied` with the result, `rejected <note>` records `rejected` with
the note, and `not-applied <note>` returns the effect to `pending` retry with
`attempts` incremented and the note recorded. Only `unknown` effects resolve;
`doubt` is refused, and `not-applied` retries are bounded at 100 attempts per
effect (an `applied` or `rejected` outcome still settles the effect). The
effect row is the audit record (`state`, `resolution`, `note`, `attempts`,
`result`, `payload`). `tools/session/tests/test.xsh`
(`xd-unresolved-effects-stay-in-cost-and-resolve-audited`) proves the usr cost
and read-only audit views, doubt refusal, applied and not-applied outcomes,
audit fields and the attempt bound against a fixture that models the landed XD
CLI contract (xd `main` `22c99917`); the usr readers and tests never open an
XD SQLite store.

## Bridge-free witness MCP adapter

The read-only witness adapter `sh tools/session/records-mcp.sh`
([session README](../tools/session/README.md#worker-records-mcp-adapter))
answers the MCP tools `worker_list`, `worker_status` and `worker_receipts`
from XFX and XD durable records, with no bridge execution engine and no
`.work/worker-bridge` state; it reads no `harnesses.json` switch. It takes
`FX_HOME` for child records (`sessions/v2/<id>/child.json`), passes
`XFX_STATE_HOME` and `FX_HOME` to `XFX_EXEC` (`xfx` on `PATH` when unset) for
`xfx observe --json --session <id>`, and reads the XD delegation store
`XFX_XD_STORE` (else `$XD_STATE_HOME/fleet.sqlite`) through
`XD_SRC/xd.xsh observe` and `show` (`xd.xsh` on `PATH` when `XD_SRC` is
unset). No source is guessed: a missing child store, XD store or command is
an MCP error (`isError: true`).

The end-to-end bridge-free witness `sh tools/xfx-adoption-witness/test.sh`
(`check:xfx-adoption-witness`,
[tools/xfx-adoption-witness](../tools/xfx-adoption-witness/README.md)) drives
the pinned XFX release archive (`tools/sync/xfx.pin.json`, which ships its
own `integrations/xd` adapter and `xd/` module, `XD_SRC=<install>/xd`) with a
loopback provider: two scoped children are
admitted as `xd.lease`/`xd.worker` records, the parent is killed with SIGKILL
while both are live, a second parent session recovers ownership through
`subagent answer`, steers child one to completion and cancels child two
through the adapter's compensating stop, and the resulting records are read
back through `records-mcp.sh` (`worker_list`, `worker_status`,
`worker_receipts`) and compared with `xfx observe --json` and the XD store.

## Boss CLI adapter (USR-334)

`tools/session/boss_adapter.xsh` (execute layer `tools/session/boss_command.xsh`,
XFX-side helper `tools/session/boss_xfx.xsh`) serves Boss's `subagent-bridge`
CLI contract (`boss/boss/bridge.xsh`) over XFX child records
(`$FX_HOME/sessions/v2/<id>/child.json`) and XD delegation records
(`tools/session/xd_records.xsh`) with no bridge engine and no
`.work/worker-bridge` state. When `harnesses.json` has `subagent-bridge: false`,
`dotfiles/base/.local/bin/subagent-bridge` dispatches `campaign list --json`,
`campaign ack`, `status`/`cancel`/`reply`/`steer`/`resume` on 32-hex XFX child
ids and a `start` carrying `USR_BRIDGE_PARENT_ID` to the adapter; with the
switch on, and for legacy `usrw_…` recovery, `campaign wait` or plain
`campaign list`, the legacy bridge CLI stays in front. The adapter reads no
`harnesses.json` switch.

Reads are durable records only: `campaign list --json` lists each root's XFX
children (workspace matched by Git common dir) with `id`, `admitting_parent`
(the child record's `parent`, written from `USR_BRIDGE_PARENT_ID` at `start`),
`worktree`, `base_revision`, `execution_state`, `attention` and the report
fields; `status` reads the child record, its linked `xd.lease`/`xd.worker`
records and the worktree's Git facts (`changed_paths`, `out_of_scope_paths`,
`commits_since_base`) and answers Boss's `Report` keys. A child that ended with
its `xd.lease` still held is a held lane (`blocked_admission`,
`blocked_fallback`, `blocked_partial_work`) that Boss releases with `cancel`.
`status` reconciles a child that links an XD worker through
`xd_delegate_cmd.xsh -- status` first (one poll observation and the lease
release when the worker ended at its holder and epoch), as XFX's own
`subagent status` does; `campaign list --json` stays read-only like
`subagent list`.

Mutations call the pinned release's own surfaces: `start`, `reply`, `steer`,
`resume` and `cancel` run `tools/session/boss_xfx.xsh` under the release's
`bin/xsh` (`XSH_MODULE_PATH=<install>/src:<install>/modules:<install>/xd`) and
use `composition.child.perform` / `session.child` (`answer_question`,
`request_steer`, `cancel`; `start` with `admission` from `SCOPE_JSON_FILE` and
the tier profile at `$FX_HOME/profiles/<tier>/settings.json`), and `cancel` on
a held lane releases its XD lease through
`integrations/xd/src/xd_delegate_cmd.xsh -- release`. The release resolves from
`XFX_EXEC` (else `xfx` on `PATH`; a sync-managed launcher's `exec
'<install>/xfx'` target is read). `campaign ack` records ids in
`$XDG_STATE_HOME/worker-campaign/acked`. The six-case
`check:bridge-boss-contract` drives the adapter with the pinned XFX release
archive (`dotfiles/xfx_pin.xsh`, shared with the witness), fixture XFX child
records and an XD store built through the archive's XD module
(`tools/xfx-adoption-witness-mcp/make_store.xsh`); no XFX checkout is required.
Boss's `[workers] command` stays `subagent-bridge`.

## Bridge retirement: what subagent-bridge still owns (BR-09 residual surface)

The bridge-free witness proves scoped execution, durable leases and supervision,
receipts and read-only MCP inspection on packaged XFX + XD records without the
bridge. The shipped candidate flips the `subagent-bridge` switch in
`harnesses.json` to false, so no bridge route, MCP registration or worker lane
is enabled while `tools/subagent-bridge` and its opt-in tests remain in the
tree. Its remaining surface, by area (USR-334, the retirement sequence):

- **Harness dispatch.** With the switch enabled,
  `dotfiles/base/.agents/skills/orchestrate/SKILL.md` and the instructions route
  every scout, mechanic, worker and expert coding subagent through the bridge MCP tools (`worker_model_check`, `worker_start`,
  `worker_status`, `worker_resume`, `worker_rollback`, `worker_steer`,
  `worker_reply`, `worker_handoff`, `worker_cancel`) and the
  `inspect`/`watch`/`campaign` commands. XFX's native `subagent`
  start/status/wait/steer/answer/cancel/resume with admission and
  `subagent.routes`, plus the XD store, carry the same flow; the rewrite moves
  the skill, instructions and harness MCP registrations there.
- **MCP client registration and the owner JSON-RPC endpoint.** `mcp.xsh`,
  `owner_endpoint.xsh`, `owner*.xsh` and `mcp_repair.xsh` serve harness MCP
  clients and the per-repository unix-socket owner protocol (`hello`, `jobs`,
  `status`, `steer`, `interrupt`, `resume`, generations, command receipts).
  The read-only `tools/session/records_mcp.xsh` covers inspection; a write-side
  (steer/interrupt/resume) control plane over XFX/XD exists only if an external
  consumer such as boss or opencode still needs one.
- **Native XFX worker lane (retired in USR-334(c)).** `xfx_worker.xsh` and its
  XFX-only fixtures (`xfx-worker-test.xsh`, `xfx-acp-fixture.xsh`,
  `xfx-stencil-fixture.xsh`, `xfx-subscription-fixture.xsh`) and the
  `bridge-xfx-worker` check are deleted; `worker_routes.xsh` no longer plans or
  serves an XFX route and `worker_launch.xsh` refuses worker turns on an XFX
  target. Shared pieces kept with the XD lane and legacy engines:
  `xfx_provider_proxy.xsh`, `xd_lane.xsh`, `xd_owner.xsh`, `xd_delegation*.xsh`,
  `fx_acp_supervisor.xsh`, `fx_supervision.xsh`, `fx_run.xsh` and the
  session/worker record engine (`session_record.xsh`, `worker_record.xsh`,
  `worker_control.xsh`, `worker_status.xsh`, `worker_launch.xsh`,
  `worker_start.xsh`, `worker_routes.xsh`, `exhaustion.xsh`, `session_lock.xsh`,
  `session_run.xsh`, `session_settle.xsh`, `process_supervisor.xsh`,
  `process_table.xsh`, `process_tree.xsh`, `worktree_lease.xsh`,
  `host_admission.xsh`), which still serve legacy FX/Codex/Pi workers and the
  opt-in XD lane.
- **Worker contract helpers.** `worker_prompt.xsh`, `scope_check.xsh`,
  `lane_git.xsh`, `shell_guard.xsh`, `worker_usage.xsh`, `worker_report.xsh`
  hold prompt/handoff recipes, scope registration for harness-native subagents
  and usage normalization. Host admission (`host_admission.xsh`, BR-14) stays in
  usr.
- **Legacy engines.** `pi_host.xsh`, `sdk-worker.mjs`, `pi_worker.xsh`,
  `pi_run.xsh`, `pi_result.xsh`, `pi_profile.xsh`, `pi_access.xsh`,
  `pi_child_guard.xsh`, `child-guard.mjs`, `node_program.xsh`;
  `codex_worker.xsh`, `codex_run.xsh`, `codex_scout.xsh`; `fx_worker.xsh`,
  `fx_run.xsh`, `fx_supervision.xsh`, `process_supervisor.xsh`. They go with
  the G6/G7 legacy-runtime retirement.

Already carried outside the bridge: leases and supervision (XD `xd.lease` and
`xd.worker`, BR-02..BR-04), the witness execution and ownership handoff (BR-01,
BR-05, BR-06), provider route fallback (BR-07), the direct OpenAI API-credit
route (BR-08), receipts and the read-only MCP adapter (BR-11, BR-09 read side),
the Boss CLI adapter over XFX/XD (`tools/session/boss_adapter.xsh`,
`tools/session/boss_command.xsh`, `tools/session/boss_xfx.xsh`; BR-09 contract
side, serving Boss's `subagent-bridge` verbs while the bridge switch is off),
watch and campaign over the records (BR-10), the Claude hook guard adapter
(BR-12), historical session readers (BR-13) and host admission (BR-14).

Sequence (USR-334): (1) flip the shipped candidate to `subagent-bridge: false`;
(2) rewrite orchestrate, instructions and harness MCP registrations to
XFX-native `subagent` + XD, and add the write-side control plane only if an
external consumer needs it; (3) delete the native XFX worker lane (this branch:
`xfx_worker.xsh`, its fixtures, check and route admission) while keeping the
XD lane and legacy engines; (4) delete the legacy Pi/Codex/FX engines with
G6/G7; (5) retire the `subagent-bridge` command, binary and MCP registrations
last, closing BR-09, BR-10 and BR-12 on evidence.
