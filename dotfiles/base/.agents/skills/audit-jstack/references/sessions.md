# Session evidence

Read this for stage 2, and for the session sources stage 3 uses. A skill that reads well proves nothing; sessions show whether it fires and whether the work was better or cheaper for it. A skill earns its place by supplying necessary knowledge, preserving a required contract, improving the result, or lowering its cost. Run no new experiments, and edit no skill until each decision has counts and outcomes.

## Data (all read-only)

The audit reads these stores and never deletes from them; `cleanup-sessions AGE` prunes the same stores, so any sessions it removed are absent from the window.

- `usage.py` reads Claude `~/.claude/projects/*/*.jsonl`, Codex `~/.codex/sessions/**/*.jsonl`, OpenCode `~/.local/share/opencode/opencode.db`, Devin `~/.local/share/devin/cli/sessions.db`, Pi `~/.pi/agent/sessions/*/*.jsonl`, and Antigravity `~/.gemini/antigravity-cli/brain/<id>/.system_generated/logs/transcript_full.jsonl` (a conversation is a child when another conversation's `subagents/*.json` names it or its first step is not `USER_INPUT`).
- Not read: Muse keeps transcripts as `sessions/YYYY/MM/DD/<id>/.session.jsonl`, but no sample survives `cleanup-sessions` to decode against; `session-index.db` and `.msp-view-*` hold only indexes and projections. Command Code `-p` runs (all of its bridge lanes) save only the user prompt. FX keeps no session store under `~/.fx`.
- List candidates in a window with `fd -I -H --changed-within <window>`. Bridge state and qualification logs live under `.work/`, which is gitignored, so `-I` is required for those trees.
- Bridge state: `<repo>/.work/worker-bridge/usrw_*.json` (`tier`, `attempts`, `execution.selection`, `cancel_requested`) with sibling `*.codex.ndjson` / `*.codex.stderr`. Live qualification writes `.work/tmp/bridge-live-run*.log`.
- Filed friction: `rg -n 'USR-[0-9]+ ' TODO.md` and `git log --grep` in the owning repo.

## Fleet hosts

Each host keeps its own session stores, and a host whose agents run in other repositories or harnesses can change a verdict. Run the same commands on every host in the `hosts` map of `~/usr/tailscale/policy.json`, for example `ssh -o BatchMode=yes <host> 'cd ~/usr && python3 -I tools/skills/usage.py loads --days 14 --json'`, and merge the rows. Hosts can run an older `usr`, so record each host's revision; a counting fix on this host does not reach a host that has not pulled it. Sample sessions on the host that holds them; keep the same privacy rules, and never write or prune on a remote host during the audit.

Use recorded parent identifiers where the harness supplies them. Codex native children can share the parent's cwd. Worktree paths identify older workers when lineage is absent. The window uses each event's timestamp where available. Events without timestamps use their session's recency. Earlier user turns can establish run-until-done authority without contributing loads, commands, or nudges to the window.

## Skill usage

Count with `python3 -I ~/usr/tools/skills/usage.py loads --days 14` (`--json` for rows) before writing any ad hoc scan. The report excludes child sessions. Claude counts native `Skill` calls; Codex, Devin, Pi and Antigravity count tool reads of `skills/<name>/SKILL.md`; OpenCode counts those reads and native `skill` calls. Skill listings in prompts do not count. Explicit invocations also count. Explicit-only skills are never listed, so their numbers measure use, not firing. A low rate is expected for a narrow skill; rate alone decides nothing.

`usage.py stalls` counts completed Codex turns with a continuation request and no assistant reply or tool call separately from approval nudges. The count measures the recorded turn outcome. Finding the cause requires inspecting the turn lifecycle.

1. **Frame.** Name the skills in question (default: the auto-triggered ones) and the window.
2. **Count.** Read the tool's counts against the session totals; an auto skill is listed in every parent session. Under about 20 sessions is too little for a verdict.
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

Judge `pi-subagent-bridge` and harness MCP registrations from what sessions did, not from how the tools read.

1. Per harness, pull calls and results mentioning `pi-subagent-bridge`, `worker_*`, the MCP bridge, or qualification. Count admissions, successes, `attempts > 1`, `fallback_reason`, `acceptance_blocked`, refused cancels or resumes, quota (429) answers, and stale MCP module errors; note repeats of one error across runs. Check filed friction for tickets it already produced.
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
