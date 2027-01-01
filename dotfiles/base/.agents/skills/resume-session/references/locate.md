# Locate the exact session

Read this before reading any transcript for `resume-session` or `session-handoff`.

Normalize the agent name, but never guess the session ID:

<!-- policy:begin resume-locations -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
| Agent | Names accepted | Transcript files and ID |
| --- | --- | --- |
| Codex | `codex` | `$CODEX_HOME/sessions` and `$CODEX_HOME/archived_sessions` (default `~/.codex/`). The session is `rollout-*.jsonl`; its ID is the first record's `payload.id` or `payload.session_id`, written bare. |
| Claude Code | `claude`, `claude-code` | `$CLAUDE_CONFIG_DIR/projects` (default `~/.claude/projects`). The ID is `sessionId` in the transcript records; a subagent sidechain under `subagents` uses its file stem. |
| Muse Code | `muse`, `muse-code` | `$XDG_DATA_HOME/muse/sessions` (default `~/.local/share/muse/sessions`). Each session is a directory holding `session.jsonl`; the ID is the directory name. |
| OpenCode | `opencode` | `$XDG_DATA_HOME/opencode` (default `~/.local/share/opencode`) holds the SQLite database `opencode.db`. The session is a `session_v2` row, its ID is that row's `id`, and its messages are `session_message` rows ordered by `seq`. |
| Pi | `pi` | `$PI_CODING_AGENT_SESSION_DIR` (default under `$PI_CODING_AGENT_DIR/sessions`, then `~/.pi/agent/sessions`). Files are `<timestamp>_<id>.jsonl`; the ID is the first session record's `id`, or the filename suffix. |
| Antigravity CLI | `agy`, `antigravity` | `$ANTIGRAVITY_HOME/brain` (default `~/.gemini/antigravity-cli/brain`). A conversation's transcript is `transcript.jsonl` or `transcript_full.jsonl`; the ID is the conversation directory three levels above the file. |
| Devin | `devin`, `devin-cli` | `$XDG_DATA_HOME/devin/cli/transcripts/<ID>.json` (default `~/.local/share/devin/cli/transcripts`), or under `DEVIN_SESSIONS_DIR` when set. The ID is the root `session_id` and the file stem. |
| DeepSeek Harness | `dsh`, `deepseek` | `$DSH_HOME/sessions` (default `~/.dsh/sessions`). The exact ID names the session; stored JSONL is commonly compressed, so decode it before reading. |
| fx | `fx` | `$FX_HOME/sessions/v2` (default `~/.fx/sessions/v2`). Each session is a directory `<ID>` holding `log.jsonl` and content-addressed `blobs/`; the ID is the directory name and the first `session_created` record's `id`. Committed turns (`turn_committed`) are the conversation; uncommitted trailing events and interrupted turns are ignored. A child session records its parent ID in `session_created`. |
<!-- policy:end resume-locations -->

Accept an ID only when it matches the requested harness and the exact file. A supplied `harness:ID` prefix must agree with the requested agent; use the source format's exact session ID. A missing or mismatched ID is a failure, not permission to substitute a similarly named session.

## Latest in the current directory

`resume-session <agent> latest` is the only workflow that accepts `latest`; `session-handoff` takes an explicit ID. When `session-inspect inspect --help` lists the harness, run `session-inspect inspect <agent> latest --json` (or `handoff <agent> latest` directly). The tool is the authority for resolution: it matches the session's own recorded workspace against the directory's physical path (`pwd -P`), accepts only root sessions, ranks by last recorded event timestamp with transcript modification time only when the matching set records no timestamps, and fails on no match, mixed or missing timestamps, or a tie. `--dir DIR` targets another directory; Antigravity transcripts record no workspace and always require an exact ID. Each resolved ID still goes through exact-ID verification.

For harnesses without a `session-inspect` reader (Muse, DeepSeek), apply those same rules manually from their local metadata before exact-ID handoff. Never infer workspace from a project folder name, a global recency list, or the session's last shell directory; on no match, missing workspace, or tied or unorderable activity, report the candidates or limitation and ask for an exact ID.

<!-- policy:begin resume-details -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
Read only the exact local session's files:

- **DeepSeek TUI:** look for the exact ID under `~/.dsh/sessions/` (or `DSH_HOME` when set; commonly compressed JSONL). Decode with an already installed reader, if available, and inspect the event structure before deriving any conclusion. Do not treat binary or compressed bytes as text.
- **fx:** read the exact `$FX_HOME/sessions/v2/<ID>/log.jsonl` (default `~/.fx/sessions/v2`), or use `session-inspect inspect fx <ID> --json`. The first `session_created` record gives the ID, workspace, role and parent. Treat items in turns with a `turn_committed` record as conversation evidence and ignore uncommitted trailing events and interrupted turns; tool results carry a preview while full output is in `blobs/<hash>` named by `artifact_ref`. Do not attribute a subagent's turns to its parent without explicit lineage. If the session or its committed history is missing, report the gap.
- **Devin:** read the exact `.../transcripts/<ID>.json` read-only and match its root `session_id` to the requested ID. It is an ATIF JSON document: `steps` is the ordered conversation as `{step_id, timestamp, source, message, ...}`, where `source` is `user`, `agent` or `system`; assistant steps carry `reasoning_content`, `tool_calls` (`function_name`, `arguments`, `tool_call_id`) and `observation.results` (`source_call_id`, `content`), and the root `final_metrics` aggregates usage. `~/.local/share/devin/cli/sessions.db` (or `DEVIN_SESSIONS_DIR/sessions.db`) supplies workspace/title/model/timestamp metadata when the transcript alone is ambiguous; `summaries/history_*.md` are prior-thread compaction summaries, useful as navigation but not primary evidence. Verify claims against the actual steps and current workspace, and do not attribute a delegated subagent's turns to the parent without explicit lineage.
<!-- policy:end resume-details -->

## XFX and XD (adoption)

XFX is the usr-controlled successor harness and XD is its durable execution substrate; the [XFX + XD adoption campaign](../../../../../../docs/roadmap.md#campaign-xfx--xd-adoption-and-harness-retirement) tracks their adoption. Both are read through structured records, never raw transcript scraping:

- **XFX:** canonical state is `$XFX_STATE_HOME/sessions/v2/<32-hex ID>/` (default `~/.local/state/xfx`); the FX-compatible legacy store `$FX_HOME/sessions/v2` stays readable as `provenance: legacy`. Use `session-inspect inspect xfx <ID> --json` (which runs `xfx observe --json` and consumes `session.observe/v1`), `inspect xfx latest --dir DIR`, `scan xfx`, `cost xfx` and `handoff xfx <ID>`; the normalized `inspect xfx --json` record carries `session` (`id`, `workspace`, `transcript`, `extent`, `worktree`, `store_root`, `provenance`, `producer`, `created_at`, `updated_at`), top-level `lineage` (`parent_id`, `relation`, `resumed_from`) and top-level `usage`, `tool_calls`, `skills`, `lifecycle` and `xd` arrays; in the raw `session.observe/v1` document `lineage` is inside `session` and `xd` is top-level. Exact-ID verification compares the requested ID with the returned `session.id`; `latest` matches the recorded `workspace.cwd` among root sessions (excluding subagent and compaction children) in the canonical and legacy stores, ranking by last recorded timestamp (the XFX emitter's `updated_at` is epoch milliseconds; epoch seconds are accepted for pre-`8356123` compatibility). A missing `xfx` executable or store is a failure, not an empty store.
- **XD (tasks):** XD durable tasks are inspected by task ID with `session-inspect inspect xd <TASK-ID> --json`, which invokes `xd.xsh observe <store> --jsonl` against the canonical XD state home (`$XD_STATE_HOME`, else `$XDG_STATE_HOME/xd`, else `~/.local/state/xd`; stores `interactive.sqlite` and `fleet.sqlite`; `xd.xsh` is the only reader, usr never opens the SQLite files). The `xd` task shape has `task_id`, `kind`, `version`, `phase`, `verdict`, `waiting`, `recovery` and `effects`. XD records no workspace, so `latest` fails for `xd` and an exact task ID is required.
- **Retention:** `cleanup-sessions` removes expired canonical XFX session directories only and retains sessions with an active writer lock, an in-flight effect record, a live or unresolved XD reference, or an XD store it cannot verify. See [XFX and XD state](../../../../../../docs/xfx-xd-state.md).

