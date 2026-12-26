# Session inspector

`session-inspect` turns one local coding-agent session into a normalized record
and renders the existing Markdown handoff draft from it. It is read-only: it
never launches the source CLI, resumes a session, imports credentials, or writes
into the source harness's state.

It currently reads Claude Code, Codex, Pi, OpenCode, Devin, Antigravity, and FX. The
other harnesses documented in `resume-session` (including OMP, best effort) still use their native transcript
paths manually until a tested reader exists.

XFX and XD adoption is tracked by the [XFX + XD adoption campaign](../../docs/roadmap.md#campaign-xfx--xd-adoption-and-harness-retirement). XFX is to emit a typed, versioned producer observation interface (`session.observe/v1`) from its canonical `~/.local/state/xfx/sessions` store; the planned XFX reader reads those structured records rather than scraping another transcript format, and XD durable tasks are observed read-only through the same interface. The existing FX reader stays available for pre-migration FX history under `$FX_HOME/sessions/v2` (`~/.fx` default), which migration must never overwrite or delete, and for historical audit evidence after uninstall; the Pi and Codex readers stay available for the same historical evidence.

## Commands

```sh
session-inspect inspect claude <ID>
session-inspect inspect codex <ID> --json
session-inspect inspect pi latest --dir /repo --json
session-inspect handoff pi <ID> --output ~/handoff.md
session-inspect scan claude --since 2026-12-20T16:54:58Z --match '"is_error":true' '.timestamp'
session-inspect cost claude --since 2026-12-21T00:00:00Z
```

`scan` runs a `jaq` filter over every Claude Code or Codex transcript record in a
time window. It reads one file and one record at a time, so its memory follows
the longest record rather than the store, and on a host with a [memory
budget](../../docs/host-admission.md) it runs in its own 4G leaf. The filter cannot
use `input` or `inputs`; aggregate the printed rows outside it. Lines that are
not JSON are skipped, the transcript count goes to stderr, and a missing store
exits 1.

`cost` shows where the tokens of Claude Code sessions went: one row per session
and subagent, grouped by model, in the same window and budget as `scan`. It counts a
model call once, although a transcript repeats it for each content block and a
forked session copies it. Shares use assumed list-price ratios (uncached input 1,
5-minute cache write 1.25, 1-hour cache write 2, cache read 0.1, output 5), so they
compare work and are not a bill. The header line gives the two costs a session
structure can cut: calls that wrote more than 40,000 cache tokens after the first,
and calls that did nothing but `Poll`. `--json` prints the exact counts. For quota
and balances use [`usage`](../usage/README.md).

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
for that harness.

`inspect --json` is raw local evidence: transcript text is not redacted. Do
not paste it into a shared channel; use `handoff` for the redacted draft.

`handoff` writes a new file with mode 0600 when `--output` is given, refusing to
overwrite an existing path, or prints the draft to stdout. It redacts common
credential shapes, but it is still a local session export: review it before
sharing. The draft follows the `session-handoff` sections; source claims are
labeled as claims, and no workspace check is implied.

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
`role`, `kind` (`message`, `tool_call`, `tool_result`, `summary`, `system`),
`text`, `timestamp`, `tool`, `call_id`, `status`, `origin`, and `truncated`.
`origin` is `script` for a call that a Claude Code Mode `REPL` script made rather
than the model; the handoff draft labels those calls. Text is capped
at 20,000 characters and tool input at 4,000; a cap sets `truncated`.

`extent` states what was read: JSONL byte, line, record, and malformed-line
counts, or SQLite message counts. `trailing_incomplete` marks a malformed final
record. `unknowns` names fields the reader could not establish, such as a
missing workspace, parent, timestamps, or usage; those are never filled with
guesses.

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

FX logs include only turns with a `turn_committed` record; uncommitted trailing
events and interrupted turns are skipped. A tool result uses its stored blob from
`blobs/` when `artifact_ref` names one, falling back to the inline `preview`.

SQLite databases are opened read-only through the runtime's `sqlite` module. JSONL files are read as bytes and parsed
one record at a time, so a malformed line is counted and skipped instead of
hiding the rest of the session.

## Checks

```sh
TMPDIR="$PWD/.work/tmp" sh tools/session/tests/test.sh
sh sync check --changed
```

The tool is XSH on the runtime pinned in `bootstrap/xsh-runtime.lock`; the tests run the shipped
`session-inspect` launcher against scratch homes, with SQLite fixtures built by the runtime's `sqlite` module.
