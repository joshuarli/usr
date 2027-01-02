---
name: audit-jstack
description: "Use for /audit-jstack to reduce tokens and friction per verified task. Audit Code Mode orchestration, agent-first CLIs, harness overhead, skills, instructions and recurring failures from session evidence since the last completed audit. Accepts a repo."
disable-model-invocation: true
metadata:
  opencode/slash: "true"
  opencode/autoinvoke: "false"
---

# Audit Jstack

Maximize verified work per token. Let agents write code to orchestrate their tools. Keep data, loops and intermediate decisions in Code Mode where possible. Bring the model back in for judgment, exceptions and compact evidence of the result. Count the cost of writing the orchestration too.

Start every audit by tracing a real task from intent to verified outcome. Where did the harness force the agent to read, repeat, wait or ask? Which scaffolding still earns its context on today's models? Prefer deleting a step or fixing the [agent-first CLI](../agent-first-cli/SKILL.md) that forced it. Preserve permissions, correctness and recovery. Add instructions last.

## Invocation

- `/audit-jstack`: the whole loop over the agent system in `~/usr`. Stages 2 and 3 cover the sessions across hosts, harnesses and repos since the last completed audit. Start them with [Code Mode and CLI evidence](references/sessions.md#code-mode-and-cli-evidence).
- `/audit-jstack <repo>`: stages 3, 4 and 6 for that repository, from its history, reviews and sessions since the last completed audit, plus its `AGENTS.md` chain and repo-local skills.

- `/audit-jstack orchestration`: stage 2 for how agents were run, with [Orchestration evidence](references/orchestration.md). Use it before and after changing a delegation runtime, and to compare two.

**Window.** The window starts at the UTC time in `~/.local/state/audit-jstack/last-audit` on the auditing host, or 7 days ago when that file is absent, and ends when stage 2 starts reading sessions. Take the end once, before the first read, and use it on every host. After delivering the report, write that end to the file (`date -u +%Y-%m-%dT%H:%M:%SZ` format, one line), so a session that changed while the audit ran falls in the next window.

Sessions live on every fleet host, not only this one. Stages 2 and 3 cover each host in the `hosts` map of `~/usr/tailscale/policy.json`, reached read-only over `ssh`; [sessions](references/sessions.md#fleet-hosts) says how. Name any host that was unreachable or had no sessions in the window.

Before stage 1, ask the owner whether to remove the sessions the last audit already covered, and on which hosts; run it only on their yes, and only on the hosts they named. On the auditing host plain `cleanup-sessions` reads the same file; on another host run `cleanup-sessions --before <window start>` (`--dry-run` previews). With no file there is nothing audited to remove: skip the question.

Audit and report first. Apply only what the owner approves, unless the invocation explicitly authorizes an unattended repair run (for example `/audit-jstack apply`). Even then, park owner decisions: a behavior choice between conflicting rules, removing a slash command the owner types, and model or effort settings.

## Cost

Start cheap and deepen only where evidence warrants. The first pass is an inventory and a bounded sample: byte and description sizes, the checker's warnings, and up to 5 sessions per question. Follow a lead further only when the sample shows a recurring or costly problem. Do not scan full history, run broad suites, or run paired experiments by default; announce any of them first, and causal comparisons need separate authorization.

## Stages

1. **Instruction audit.** Contradictions, rules without one owner, restated enforcement, procedures that belong in tooling, bloat, misplacement, unclear wording, and imprecise descriptions. Read [instructions](references/instructions.md).
2. **Empirical evaluation.** Trace Code Mode opportunities, token costs and friction using [sessions](references/sessions.md). Judge skills, delegation, qualification and custom tools by what they contributed to the outcome, and coordination by [orchestration evidence](references/orchestration.md).
3. **Recurring failures.** Group the mistakes agents repeat, from user corrections in sessions, fix and revert commits, review comments, and workaround comments. A class counts once it has happened twice. Read [failures](references/failures.md).
4. **Enforcement.** Fix each class at the highest level that works: architecture, then types, then a lint or check, then a behavior test, then documentation. Read [failures](references/failures.md).
5. **Consolidation.** Merge skills that always load together or share an owner, demote or delete skills sessions never needed, retire rules a new guard made redundant, and delete the old way an agent would copy.
6. **Verification.** Prove each fix: a new check fails on a real past mistake, the text-pinning and structural checks pass, every removed decision is accounted for, and a later run of stage 2 or 3 shows whether the situation moved, or says it is too soon to tell.

## Findings

Verify each finding against current files and logs. Rank by outcome risk, recurring token and round-trip cost, then load cost. Give counts with a dated paraphrase or a file and line, the strongest feasible fix, and the check that would prove it. Lead with the highest-cost avoidable work and a successful composition worth keeping when observed.

Keep transcripts private: counts, dates and one-line paraphrases, never prompts or code pasted from a session into a skill, doc, or ticket.

**The test:** every finding cites evidence that survived verification and ends at the strongest level that works; no two files give conflicting orders; each shared rule has one owner; every applied guard was shown to fail on a real past mistake; no skill decision treats a higher invocation rate as success; and no tool finding treats more invocations as success without an outcome.

**Report:** the target, window, and session counts per host and harness store with each host's `usr` revision; findings ranked with evidence and chosen level; owner decisions listed separately; skills with too little data; after applying, the commits, guards and tools added with the instructions they replaced, bytes before and after for the contract, descriptions and total, removed tokens, checks run, and what to re-measure and when.
