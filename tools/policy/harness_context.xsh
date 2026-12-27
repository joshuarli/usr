##! How to reopen each harness's sessions and where it keeps their transcripts.

use policy_data as data

type Entry = {id: data.Switch, text: Str}

const COMMANDS: List[Entry] = [
  Entry(id: .Codex, text: "| Codex | `codex resume <ID>` |"),
  Entry(id: .Claude, text: "| Claude Code | `claude --resume <ID>` |"),
  Entry(id: .Muse, text: "| Muse Code | `muse resume <ID>` |"),
  Entry(id: .OpenCode, text: "| OpenCode | `opencode --session <ID>` |"),
  Entry(id: .Pi, text: "| Pi | `pi --session <ID>` |"),
  Entry(id: .Antigravity, text: "| Antigravity CLI | `agy --conversation <ID>` |"),
  Entry(id: .DeepSeek, text: "| DeepSeek Harness | `dsh tui --resume <ID>` |"),
  Entry(id: .Fx, text: "| fx | `fx resume <ID>` |"),
  Entry(id: .Devin, text: "| Devin | `devin --resume <ID>` |"),
  Entry(id: .Xfx, text: "| XFX | `xfx ask --resume <ID> -- <PROMPT>` |"),
]

const LOCATIONS: List[Entry] = [
  Entry(id: .Codex, text: "| Codex | `codex` | `$CODEX_HOME/sessions` and `$CODEX_HOME/archived_sessions` (default `~/.codex/`). The session is `rollout-*.jsonl`; its ID is the first record's `payload.id` or `payload.session_id`, written bare. |"),
  Entry(id: .Claude, text: "| Claude Code | `claude`, `claude-code` | `$CLAUDE_CONFIG_DIR/projects` (default `~/.claude/projects`). The ID is `sessionId` in the transcript records; a subagent sidechain under `subagents` uses its file stem. |"),
  Entry(id: .Muse, text: "| Muse Code | `muse`, `muse-code` | `$XDG_DATA_HOME/muse/sessions` (default `~/.local/share/muse/sessions`). Each session is a directory holding `session.jsonl`; the ID is the directory name. |"),
  Entry(id: .OpenCode, text: "| OpenCode | `opencode` | `$XDG_DATA_HOME/opencode` (default `~/.local/share/opencode`) holds the SQLite database `opencode.db`. The session is a `session_v2` row, its ID is that row's `id`, and its messages are `session_message` rows ordered by `seq`. |"),
  Entry(id: .Pi, text: "| Pi | `pi` | `$PI_CODING_AGENT_SESSION_DIR` (default under `$PI_CODING_AGENT_DIR/sessions`, then `~/.pi/agent/sessions`). Files are `<timestamp>_<id>.jsonl`; the ID is the first session record's `id`, or the filename suffix. |"),
  Entry(id: .Antigravity, text: "| Antigravity CLI | `agy`, `antigravity` | `$ANTIGRAVITY_HOME/brain` (default `~/.gemini/antigravity-cli/brain`). A conversation's transcript is `transcript.jsonl` or `transcript_full.jsonl`; the ID is the conversation directory three levels above the file. |"),
  Entry(id: .Devin, text: "| Devin | `devin`, `devin-cli` | `$XDG_DATA_HOME/devin/cli/transcripts/<ID>.json` (default `~/.local/share/devin/cli/transcripts`), or under `DEVIN_SESSIONS_DIR` when set. The ID is the root `session_id` and the file stem. |"),
  Entry(id: .DeepSeek, text: "| DeepSeek Harness | `dsh`, `deepseek` | `$DSH_HOME/sessions` (default `~/.dsh/sessions`). The exact ID names the session; stored JSONL is commonly compressed, so decode it before reading. |"),
  Entry(id: .Fx, text: "| fx | `fx` | `$FX_HOME/sessions/v2` (default `~/.fx/sessions/v2`). Each session is a directory `<ID>` holding `log.jsonl` and content-addressed `blobs/`; the ID is the directory name and the first `session_created` record's `id`. Committed turns (`turn_committed`) are the conversation; uncommitted trailing events and interrupted turns are ignored. A child session records its parent ID in `session_created`. |"),
]

const DETAILS: List[Entry] = [
  Entry(id: .DeepSeek, text: "- **DeepSeek TUI:** look for the exact ID under `~/.dsh/sessions/` (or `DSH_HOME` when set; commonly compressed JSONL). Decode with an already installed reader, if available, and inspect the event structure before deriving any conclusion. Do not treat binary or compressed bytes as text."),
  Entry(id: .Fx, text: "- **fx:** read the exact `$FX_HOME/sessions/v2/<ID>/log.jsonl` (default `~/.fx/sessions/v2`), or use `session-inspect inspect fx <ID> --json`. The first `session_created` record gives the ID, workspace, role and parent. Treat items in turns with a `turn_committed` record as conversation evidence and ignore uncommitted trailing events and interrupted turns; tool results carry a preview while full output is in `blobs/<hash>` named by `artifact_ref`. Do not attribute a subagent's turns to its parent without explicit lineage. If the session or its committed history is missing, report the gap."),
  Entry(id: .Devin, text: "- **Devin:** read the exact `.../transcripts/<ID>.json` read-only and match its root `session_id` to the requested ID. It is an ATIF JSON document: `steps` is the ordered conversation as `{step_id, timestamp, source, message, ...}`, where `source` is `user`, `agent` or `system`; assistant steps carry `reasoning_content`, `tool_calls` (`function_name`, `arguments`, `tool_call_id`) and `observation.results` (`source_call_id`, `content`), and the root `final_metrics` aggregates usage. `~/.local/share/devin/cli/sessions.db` (or `DEVIN_SESSIONS_DIR/sessions.db`) supplies workspace/title/model/timestamp metadata when the transcript alone is ambiguous; `summaries/history_*.md` are prior-thread compaction summaries, useful as navigation but not primary evidence. Verify claims against the actual steps and current workspace, and do not attribute a delegated subagent's turns to the parent without explicit lineage."),
]

## The table of commands that reopen a session in each enabled harness.
export pure resume_commands(switches: List[data.SwitchState]) -> Str {
  let rows = [entry.text for entry in COMMANDS if data.on(switches, entry.id)]
  return "No harness is enabled for native reopening." when rows == []
  ["| Agent | Host-shell command |", "| --- | --- |", @rows].join("\n")
}

## The table of transcript locations. History outlives a harness's switch, so no switch removes a row.
export pure resume_locations() -> Str {
  ["| Agent | Names accepted | Transcript files and ID |", "| --- | --- | --- |", @[entry.text for entry in LOCATIONS]].join("\n")
}

## How to read the transcripts that need more than their location.
export pure resume_details() -> Str {
  "Read only the exact local session's files:\n\n" + [entry.text for entry in DETAILS].join("\n")
}
