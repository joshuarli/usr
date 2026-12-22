# Session evidence

Use existing traces only. Start with up to five sessions per question. Expand for a repeated or costly signal. Record outcomes before recommending a change.

## Code Mode and CLI evidence

1. Split by host, harness, model, profile and parent or child. Check rollout revisions against actual calls. Distinguish available, used, unavailable and unknown. A toggle cannot establish what a resumed session saw.
2. Trace one useful result. Pair calls and returns by ID. Separate model turns, Code Mode cells, nested operations and waits. Count independent reads batched, dependent steps chained, results filtered locally, retries, truncation, repeated reads and human interventions. A single direct call can be optimal.
3. Charge the whole path including injected schemas, skills, generated code, results and children. Use recorded token deltas, separating cached input and output. Otherwise label byte or character proxies and missing costs. Report verified completions, failures and unknowns separately. Never infer savings from adoption or compare unlike tasks as a speedup.
4. Contrast a compact success with a costly trace. Could one cell discover inputs, fan out independent reads, join or filter records and return only a verdict plus actionable exceptions? Look for old model workarounds such as duplicate wrappers, verbose defaults and mandatory round trips. Preserve checks, authorization and useful error detail.
5. Locate the first obstacle. Can code discover a noninteractive command, pass stable IDs between bounded structured results, distinguish failure from empty success and verify final state? Check whether the harness preserves stdout, diagnostics and exit status separately. Trace a retry through help and the next action. Propose the smallest deletion, CLI or harness change and describe how to replay recorded inputs offline to verify the outcome and context cost.
6. Read what agents wrote as well as what tools returned: friction an agent repairs in its next call leaves no failed exit. Extract assistant text and reasoning for every harness and search it for self-corrections (`requot`, `mangled`, `consumed`, `escap`, `retry`). Search tool results for shell diagnostics (`zsh:[0-9]+:`, `bash: line [0-9]+:`, `sh: [0-9]+:`, `bad substitution`, `no matches found`, `command not found`).

## Data (all read-only)

The audit reads these stores and never deletes from them; sessions removed by `cleanup-sessions AGE` are absent from the window. OMP is read-only audit coverage, not a `cleanup-sessions` backend.

- Read Claude `~/.claude/projects/*/*.jsonl`, Codex `~/.codex/sessions/**/*.jsonl`, OpenCode `~/.local/share/opencode/opencode.db`, Devin `~/.local/share/devin/cli/sessions.db`, Pi `~/.pi/agent/sessions/*/*.jsonl`, Antigravity `~/.gemini/antigravity-cli/brain/<id>/.system_generated/logs/transcript_full.jsonl` (a conversation is a child when another conversation's `subagents/*.json` names it or its first step is not `USER_INPUT`), and FX `$FX_HOME/sessions/v2/<id>/log.jsonl` (default `~/.fx/sessions/v2`) with sibling `index.jsonl` and content-addressed `blobs/` (committed `turn_committed` turns only; interrupted and uncommitted trailing turns are excluded, and full tool output lives in `blobs/<hash>` named by `artifact_ref`, not in the truncated inline preview).
- OMP (`omp`, independently enrolled): inventory default, profile, XDG, registered custom and archive session stores separately from Pi on every host. Use [the OMP locator and journal rules](../../resume-session/references/locate.md#oh-my-pi-omp-independently-enrolled-best-effort) for exact identity, workspace and lineage. Inventory nested child/advisor journals under each session's stem directory as separate traces; report parent/child/unknown counts and coverage of known custom or archived stores. Do not silently count unreadable `.jsonl.gz` or non-file stores as zero. Do not query prompt history or recaps as if they were transcripts. Apply the audit window to entry timestamps (mtime only for candidate discovery or absent event times as above); an older parent file can have a recently active child journal, so filter child files independently of parent mtime. Inventory metadata first, then sample up to five traces per question rather than loading whole journals into model context; distinguish persisted branches, inherited fork prefixes and compaction from new work. For actual spent work, scan all logical entries, including abandoned branches and late off-branch usage; reconstruct selected branches for outcome evidence only. Deduplicate inherited events only with proven lineage (including `inheritedThroughEntryId` when recorded); do not collapse distinct retries. A branch or unpaired tool call is not a completion.
- OMP trace extraction: inspect `message.content` text/thinking/`toolCall` blocks, `toolResult` messages matched by `toolCallId`, `model_change`, `thinking_level_change`, and relevant `custom` lifecycle records. Count Eval cells separately from nested operations only where recorded, including approval waits and pending calls; missing nested traces are unknown, not zero. Use recorded assistant `usage` (`input`, `output`, `cacheRead`, `cacheWrite`) and `model_usage` entries (out-of-conversation calls with `purpose`, optional `role` and `usage`); count each distinct request once, not summaries or aggregate totals again. Distinguish primary and auxiliary inference where evidenced. Record actual model/effort when available, not config assumptions. Missing spills, truncated results, live tails, ambiguous branches or unsupported journal versions are coverage gaps; keep source-host filtering and report only aggregate counts and dated paraphrases.
- Query the SQLite stores read-only (`sqlite3 -readonly`). OpenCode: `session_v2` sessions; `session_part` rows have `type` text, reasoning or tool, and a JSON `data` whose tool parts carry `state.status`, `state.output` and `state.error`. Devin: `message_nodes.chat_message` is JSON with `role`, `content`, `thinking.thinking` and `tool_calls`; `created_at` is in seconds.
- Count every store above on every host for the window, zero included. A store that exists but was not read is a gap the report names, not a zero.
- Not read: Muse keeps transcripts as `sessions/YYYY/MM/DD/<id>/.session.jsonl`, but no sample survives `cleanup-sessions` to decode against; `session-index.db` and `.msp-view-*` hold only indexes and projections.
- **Search Claude and Codex transcripts only with `session-inspect scan`**, on this host and over `ssh`, one scan at a time per host: `session-inspect scan claude --since <start> --until <end> --match '<literal>' '<jaq filter>' | sort | uniq -c`. It passes one record at a time through the filter and runs inside the host's memory budget. Pair a call with its result by printing both IDs and joining outside. Never slurp transcripts or keep state across records in `jaq`: on 2026-12-22 parallel searches of that kind took up to 38 GiB each on threadripper, and its low-memory guard killed bridge workers and a production service's supervisor.
- List candidates in a window with `fd -I -H --changed-within <window>`. Bridge state and qualification logs live under `.work/`, which is gitignored, so `-I` is required for those trees.
- Bridge state: `<repo>/.work/worker-bridge/usrw_*.json` (`tier`, `attempts`, `execution.selection`, `cancel_requested`) with sibling `*.codex.ndjson` / `*.codex.stderr`. Live qualification writes `.work/tmp/bridge-live-run*.log`.
- Filed friction: `rg -n 'USR-[0-9]+ ' TODO.md` and `git log --grep` in the owning repo.

## Fleet hosts

Record `git -C ~/usr rev-parse --short HEAD` and inventory stores on each host over read-only SSH with the contract PATH. Run the same window filters locally on each host. Merge aggregate counts only. Never write or prune remotely. Use `session-inspect scan` for every search. For individual traces use `session-inspect inspect HARNESS ID --json` where available (FX included). Filter its private JSON on the source host before returning evidence.

Use recorded parent identifiers where the harness supplies them. Codex native children can share the parent's cwd. Worktree paths identify older workers when lineage is absent. The window uses each event's timestamp where available. Events without timestamps use their session's recency. Earlier user turns can establish run-until-done authority without contributing loads, commands, or nudges to the window.

## Skill usage

Count distinct parent sessions per harness with a recorded load or explicit invocation. Use `jaq` on JSONL and read-only SQLite queries on databases. Count native skill calls and tool reads of `skills/<name>/SKILL.md`. Exclude injected listings and quoted examples. Explicit-only skills measure use. Report listing eligibility as unknown when absent from the trace.

Separate completed Codex continuation turns without a reply or tool call from approval nudges. Inspect the turn lifecycle before attributing a cause.

1. **Frame.** Name the skills in question (default: the auto-triggered ones) and the window.
2. **Count.** Compare loads with eligible parent sessions. Under about 20 sessions is too little for a verdict.
3. **Read the loads.** Sample up to 5 per skill. Note date, harness, project, and how it loaded, and classify each as right (the task matched the description), wrong, or forced (a slash command or a brief that named it).
4. **Read the skips.** Search the session directories with `rg -l` for phrases from the skill's description, and find sessions where the situation occurred, the skill was listed, and it did not load. Sample up to 5. Classify each as a costly miss (the work lacked knowledge or a contract the skill holds, produced a worse result, or spent avoidable effort) or a harmless skip (the work reached a sound result without it). Only costly misses are under-triggering.
5. **Check outcomes.** For a sample of loads, read what the session did next. A skill that loads and is ignored needs a rewrite, not a better description. A skill that loads and is followed without improving the result or its cost is a fold or demote candidate.
6. **Decide each skill,** with its counts and one example:
   - **Keep:** loaded sessions show it contributed, or skipped sessions show it was needed.
   - **Retune:** name the situations with costly misses, or add a skip for the wrong loads.
   - **Demote** to explicit-only: it loads wrong more often than right, or its loads add cost without contributing. Low frequency alone is not a reason.
   - **Fold:** it always loads with another, or its content has an owner elsewhere.
   - **Delete:** no session needed it and none would have.

## Delegation and qualification tooling

Judge `subagent-bridge` and harness MCP registrations from what sessions did, not from how the tools read.

1. Per harness, pull calls and results mentioning `subagent-bridge`, `worker_*`, the MCP bridge, or qualification. Count admissions, successes, `attempts > 1`, `fallback_reason`, `acceptance_blocked`, refused cancels or resumes, quota (429) answers, and stale MCP module errors; note repeats of one error across runs. Check filed friction for tickets it already produced.
2. Back each candidate friction with the log or job file that shows it. Confirm jobs share the host before reading retry storms as flakiness.
3. Tag each item defect, guard firing correctly, or operator papercut, and separate tool defects from host noise (a noisy machine, a wedged `agent-browser` daemon).

## Custom tools

Judge the CLI tools the contract tells agents to use from the tool calls that ran them, not from contract text or a file's own docs. A skill listing names every skill in every session; likewise every session loads the contract line naming `fastermod`, `standards`, `todo` and their kin. Count command strings, and exclude sessions whose only mention is an injected instruction or a tool output.

1. **Count.** Per tool, count invocations and their mode flags in the window. Compare against the contract's guidance: a tool the contract names but agents never invoke is an adoption question, not a success.
2. **Sample outcomes.** Read up to 5 invocations per tool. Note date, harness, project, mode, whether output was suppressed, and the next action. Classify each as right, wrong (guessed flag, silent fallback, bypassed for `sed`/`perl`), or forced. A guessed flag that exits non-zero and is followed by a manual edit is a defect, not a papercut.
3. **Check friction.** Search the owning repo's `TODO.md` and history for a ticket the incident already produced. Tag each item defect, guard firing correctly, or operator papercut, and separate tool defects from host noise.
4. **Decide each tool,** with counts and one example: keep the guidance, retune the contract or injection text, add a mechanism (alias, error message, check), or file friction in the owning repo. One incident is friction; a class needs two independent occurrences before it is recurring.

**Automation opportunities.** Look beyond failures: identify repeated successful manual procedures, disposable scripts, and command sequences that consume material agent effort. Require evidence of recurrence and a stable operation before proposing automation. Prefer eliminating the operation, improving an existing interface, or composing or extending existing tooling. Introduce a new tool only when it demonstrably reduces total system complexity and execution cost, including its own maintenance, discovery, and testing burden. Leave cheap, straightforward compositions alone.

## Report rows

A table of skill, listed, loaded, and rate per harness; costly misses and harmless skips; each decision with its evidence. For tooling, a per-harness table of admissions, successes, retries, fallbacks and blocks, then friction ranked by severity with the evidence line or job id and its tag. For custom tools, invocations and modes per tool, outcomes and fallbacks, filed tickets, and each decision with its evidence. Name what could not be verified.
