# Skills guide

Which meta skill to reach for, and why. Meta skills steer how the agent works: how it plans, delegates, reviews, and runs unattended. Language, stack, and engineering-method skills are left out. They live in `dotfiles/base/.agents/skills/`, and each one's `description` says when it applies.

**Auto** skills may be selected from an ordinary request. **Explicit** skills run only when you name them or their outcome (`/<name>`); the harness injects the body, and the model must not self-load one. A rejection there is the manual-only gate working. A requested workflow may reuse an explicit skill's documented procedure within its scope and authority. Read an explicit skill's references with normal file reads.

With no slash injection (Muse Code API, `muse serve`, `muse exec`), after an explicit request and a disabled-skill rejection, read `~/.agents/skills/<name>/SKILL.md` (project skills: `.agents/skills/`) directly instead of substituting a generic workflow. In every other harness and in interactive Muse Code, do not bypass the gate. Codex omits explicit-only skills from automatic selection; read one directly only when requested. Install and host details: [agent setup](docs/agent-setup.md).

## Default

You rarely need to name a skill. Auto skills load from an ordinary request. Name `/do` to route substantial work with real uncertainty, dependent steps, or consequential changes through a proportionate workflow that calls the others.

| Skill | Mode | Use it to |
| --- | --- | --- |
| `do` | Explicit | Run a substantial task end to end, keeping scope and authority fixed and checking the outcome with evidence: `/do <task>`. |
| `orchestrate` | Auto | Split work across subagents to cut cost, isolate context, or parallelize. `do` calls it when delegation pays. |
| `architect` | Auto | Compare structurally different designs before a consequential, uncertain change. Skipped for routine edits. |
| `agent-first-cli` | Auto | Design or change a CLI an agent must drive: audit capability parity, keep a machine-readable contract with observable durable state, make selection lossless, and ship agent instructions with the tool. |

## Steer the agent

| Skill | Mode | Use it to |
| --- | --- | --- |
| `p` | Explicit | Refine a rough request into a self-contained expert prompt without changing intent or authority: `/p <task>` or bare `/p` for the preceding task. Use `$p` in Codex or fx, `/skill:p` in Pi. |
| `consider` | Explicit | Give pasted advice or a large plan an independent, evidence-grounded second opinion against project policy and the Fleet Creed where applicable: `/consider <proposal>` (`$consider` in Codex or fx, `/skill:consider` in Pi). Cherry-pick justified ideas within existing authority; otherwise recommend, not execute. Not blanket approval. |
| `eli5` | Explicit | Give a short, simple, technically correct version of the topic, or of your last reply, without dumbing it down. |
| `yea` | Explicit | Approve everything in the agent's last reply: it continues, does every recommendation in full, and settles each open question as it recommended. Nothing the reply did not name is approved. |
| `hurry-up` | Explicit | Tell the agent to finish and cut verification. Run it with `/hurry-up`. |
| `sleep` | Explicit | Proceed unattended while you are asleep: keep working without stopping, decide within authority, park only owner-blocked work. |
| `resume-session` | Explicit | Continue a specific Codex, Claude, Muse, OpenCode, Pi, Command, Antigravity, DeepSeek, fx, or Devin session's unfinished work in this agent, or the latest session in the current directory: `/resume-session <agent> <session-id|latest>`. |
| `session-handoff` | Explicit | Export a redacted, portable brief from the current task or a named coding-agent session: `/session-handoff current` or `/session-handoff <agent> <session-id>`. |

## Review and simplify

These workflows differ in what they change and how wide they look.

| Skill | Mode | Touches files | Scope | Use it when |
| --- | --- | --- | --- | --- |
| `review` | Auto | No | The change you name: a diff, branch, or finished high-risk work | You want a verdict with evidence on any change, including one you did not write. |
| `double-take` | Explicit | Trivial fixes only | This session's last change or review, then the wider repo if you say yes | The agent just finished something and you want it to look again. It names the pattern, finds what still contradicts it and where the same defect recurs, and fixes the trivial ones. It then asks whether to search the rest of the repo for other places the change applies. |
| `simplify` | Auto | Yes within task authority; no edits for design or review-only requests | Requested scope | Prevent or reduce avoidable concepts, state, layers and coordination in consequential designs or changes; a short checklist before a session's first code commit. |
| `ultrareview` | Explicit | Docs, tickets, RFCs | One whole repository | A thorough audit that refreshes docs and files ranked findings in `TODO.md` and `docs/rfc/`. |

Rule of thumb:
- **Read a change** with `review`.
- **Re-check your own just-finished work, and spread the fix** with `double-take`. Answer its widening question yes to search the wider repo.
- **Prevent or reduce avoidable complexity** with `simplify`; implicit use is a short checklist, loaded once per session before the first code commit. A requested simplification follows its full workflow.
- **Audit everything** with `ultrareview`.

`review` never edits. Everything else in the table can.

## Decide the backlog

| Skill | Mode | Use it to |
| --- | --- | --- |
| `brainstorm [focus]` | Explicit | Survey a repository's real state and surface the top evidence-grounded ideas for what to do next, when you are out of ideas. |
| `status [repo ...]` | Explicit | Compile a read-only report of outcomes and remaining gaps, campaign status, active work, roadmap position, next steps and owner decisions. |
| `ultratriage` | Explicit | Act as the owner: settle every open RFC and unresolved ticket, update docs and tickets, and report each decision with its reason and next action. |

Use `brainstorm` to find candidate work, `ultrareview` to find defects, `ultratriage` to decide the ticket queue, and `burn-down-the-backlog` to implement it. Each can run on its own. `brainstorm` proposes; only the owner picks what happens next. `ultratriage` ends open to feedback or the choice to start burn-down; it continues straight into implementation only when you have already asked for both. Accepted designs remain open until implemented, and prerequisite work lands before its dependents.

## Maintenance

For this repository's agent setup, use the repo-local [`agent-config-refresh`](.agents/skills/agent-config-refresh/SKILL.md) explicitly (`$agent-config-refresh` in Codex or `/agent-config-refresh` in a slash-command harness). It reviews current harness releases, models, system cards, prompting guidance, effective tier pins, and subscription economics, then implements changes already authorized in the request. A bare invocation reports recommendations.

| Skill | Mode | Use it to |
| --- | --- | --- |
| `pi-update` | Explicit | Update Pi, the SDK and Pi extensions in `pi-build`, publish a verified release, then bump the `usr` pin after proving offline setup. |
| `opencode-resync` | Explicit | Repoint OpenCode's native model after a free model is retired: pick a replacement covering all tier efforts, regenerate policy, and verify. |

## Verification

| Skill | Mode | Use it to |
| --- | --- | --- |
| `test-pyramid` | Explicit | Audit and improve a project's testing layers, smallest relevant correctness/performance/memory gates, host-aware measurements and concise reports. Also supports audit-only and campaign-planning requests. Full stays manual-only. |
| `bench-pyramid` | Explicit | Audit a project's benchmarks and profiling for representative workloads, metric coverage and observability, then add one full-suite entrypoint with a preflight and tiered selective runs. Full stays manual-only. |
| `refactor-benchmarks` | Auto | Restructure benchmarks around representative user workflows, realistic multi-tier fixtures, macro user journeys, and allocation tracking instead of synthetic micro-loops. |
| `optimize-ci` | Explicit | Cut CI wall time without dropping coverage: measure step and job durations, find serialized or cold work, parallelize or cache it, and verify in the real pipeline. |

## Campaigns

A campaign is a long, multi-lane effort run from a design doc. Use them in this order.

| Skill | Mode | Use it to |
| --- | --- | --- |
| `campaign-plan <goal>` | Explicit | Plan a campaign from a goal into `docs/roadmap.md`: survey, baseline, workstreams, and a command that proves each deliverable. |
| `campaign-preflight` | Explicit | Turn a draft campaign in `docs/roadmap.md` into a final plan an agent can run unattended. |
| `hillclimb-preflight` | Explicit | Check that an open-ended campaign iterating toward a reference (a port, a rewrite, a parity target) can be run indefinitely by weaker agents. Fix its oracle, frozen targets, progress ratchet, stuck rule and owner checkpoints; defer performance until complete native correctness. |
| `hillclimb` | Explicit | Execute a qualified reference-driven campaign with mechanical work selection, exclusive claims, reproducible case replay, correctness ratchets and independent landing. Complete 100% of the admitted surface before optimizing. Provisional protocol; use repository-local tools until shared tooling is qualified. |
| `burn-down-the-backlog` | Explicit | Work the starting `TODO.md` queue through `orchestrate`, honoring prerequisites and priority, one commit per closed ticket, with unattended execution. |
| `deslop` | Explicit | Work one repository's `TODO-DESLOP.md` from the fleet deslop campaign: ground, diagnose, types, tests with coverage and mutation, dead code, findings, report. |
| `accelerate` | Auto | Push a running campaign to feature completion: count what is done, measure where wall time went, cut work that moves no feature toward done, fix the dominant cause, and land the next slice. |
| `campaign-winddown` | Explicit | Pause a running campaign cleanly: finish in-flight lanes, start nothing new, leave the handoff in `docs/roadmap.md` **Status**, ready for "resume the roadmap". |
| `cleanup` | Auto | Always runs a bounded sweep when the user invokes it explicitly, regardless of disk pressure; on automatic disk-pressure notices below 16 GiB free, reclaim only owned completed lanes and known stale scratch. |

## Land and maintain

Repo upkeep and getting work merged.

| Skill | Mode | Use it to |
| --- | --- | --- |
| `green` | Explicit | Get CI green for where you stand, with unattended execution: on a feature branch, bring its open PR to merge-ready (conflicts, bot comments, required CI); on the default branch, fix its CI. It never merges. |
| `upgrade` | Explicit | Bump dependencies and pins to the newest stable versions, then run focused checks. |
| `standardize [standard...] [path...]` | Explicit | Bring a repo or paths up to every applicable coding standard in `~/.agents/standards/`; a whole-repo run also does each standard's adoption work (tool pins, floors, stack migrations). |
| `gardening` | Auto | Clear small mechanical chores around paused or future campaign work: green automated PRs, easy P3/P4 tickets, lint chores, and tiny simplifications. Its stabilize mode instead repairs existing defects and unreliable gates before feature or performance work resumes, finishing at a verified repair checkpoint with explicit blockers. It never resumes a campaign or touches load-bearing work. |
| `docs-refresh` | Explicit | Refresh and shorten docs, replace enforceable agent prose with code or checks, and run a preregistered blinded ablation of remaining instructions. Honors a caller's narrower docs-only scope. |
| `git-history-trim` | Explicit | Audit Git storage, verify a restorable backup, and preview a measured history rewrite before asking to publish it. |
| `scrub` | Explicit | Audit a repo and its full history for private information, classify what must go, and prepare a backed-up rewrite that replaces it with synthetic fixtures before publication. |
| `vacation` | Explicit | Leave a repo so its `.work/` can be deleted with nothing lost: pause any campaign, ship unique lanes, branches and scratch to the default branch, pushed branches or an archive branch, record the rebuild order in **Status**, then reclaim local scratch automatically once valuable in-flight results are safe. |
| `linux-capsule` | Explicit | Prove a fresh Linux host can set up the repo from scratch: run its bootstrap and full checks in a pristine container from a clean clone, and fix what breaks. |

## Keep the skills themselves honest

| Skill | Mode | Use it to |
| --- | --- | --- |
| `audit-jstack` | Explicit | Reduce tokens and friction per verified task. Trace Code Mode, agent-first CLIs and harness overhead, judge skills and instructions, and prevent repeated failures. `/audit-jstack past 2h` samples recent sessions `/audit-jstack <repo>` targets one repo, and `/audit-jstack orchestration` measures how agents were run. |
| `create-verification-skill` | Explicit | Write or refresh a repo-local skill that checks a project's real user-facing behavior. `do` looks for one. |
| `todo` | Auto | Save work for later as a `TODO.md` ticket (P0 to P4) or an RFC. Ask for "save this as a todo". |

## Not listed

Skills for a language, stack, or engineering method are not in this index. Examples are `rust-hash`, `rust-cli-lexopt`, `root-cause`, and `make-it-fast`. Rules for how code must look are standards in `~/.agents/standards/`, not skills. Add a skill here only if it changes how the agent works rather than what it works on.
