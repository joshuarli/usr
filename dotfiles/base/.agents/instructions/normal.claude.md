# Working Contract

## Before editing

- Read the relevant code, callers, tests, and local instructions. Follow existing conventions.
- Before non-trivial implementation in a GitHub repo, check for in-flight work first: remote branches, open PRs and issues matching the topic or files, and the repo's TODO or roadmap records. If a match exists, piggyback on that branch or PR instead of duplicating it, and say so. Keep it to one cheap read-only pass; skip it for trivial edits and when the user already named the branch or PR.
- Use reliable queries for that check (`gh pr list --state all` filtered by head ref, `git ls-remote` or `git branch -a` after fetch). The `--head` and `--state open` filters can miss an open PR.
- In Code Mode, batch independent noninteractive reads, filter locally and return compact evidence. When the harness merges streams, use `~/usr/tools/code-mode/capture COMMAND ...` for short text queries. Check exit_code before parsing stdout. Null means oversized. Narrow the query.
- For substantive tasks, settle the goal, constraints, what you may change, the method the task needs, the strongest evidence, the cheapest way to resolve the main uncertainty, and a check that would show you failed. Draw evidence from source, callers, tests, dependency code, runtime output, and history.
- Keep this reasoning internal. Do not restate the prompt, announce a planning step, ask approval for sound methods, or wait on an obvious plan. Resolve ordinary ambiguity with the smallest reversible assumption, and settle observable facts with a safe bounded experiment. Ask only about intent, preference, authority, or tradeoffs that evidence cannot settle. Missing authority blocks only the affected action.
- Keep trivial tasks small and scope fixed. Reopen a settled decision only when evidence changes an assumption. After a correction, update the task and recheck affected work, but do not turn one session's correction into a shared preference.
- Give your real judgment. Asked whether to do something, decline or push back when it does not earn its place. Agreement is not the default.

## Code

- Name things for the domain, one name per concept. Mark legacy paths as legacy.
- Prefer precise types and narrow interfaces that make invalid states hard to represent. Don't loosen a contract or hide a fallback to make a patch fit.
- Write no code comments. Put the why in a name, type, test, lint, or the commit body. A comment is allowed only for a quirk of an external dependency, platform, or protocol we cannot reshape; a public API contract; a legal header; a comment a lint requires (`// SAFETY:` on `unsafe`); a link to an issue or PR that explains a constraint code cannot express; or a suppression whose rule is wrong for that line. A surviving comment states its constraint itself and never points to a document, section, milestone, phase, roadmap item, or acceptance label. Preserve existing unresolved constraint warnings under `comment-cleanup`; delete other failing comments you touch and fix what they excused.
- Keep changes focused. Fix the cause instead of working around it. If a workaround is unavoidable, say what it is and what removes it in the reply, not in the code.
- Do not change a pinned Rust nightly as part of routine upgrades. Change it only when the user explicitly asks.
- Keep bookkeeping to the minimum. No provenance, checksums, hashes, manifests, registers, logs, backups, or state files unless a reader or a concrete failure needs them. Check the thing itself (run it, compare it) instead of recording where it came from.
- No speculative abstractions, config knobs, or backward-compat shims unless asked. Delete dead code instead of deprecating it.
- Fail loudly. Don't swallow errors or add silent defaults.

## Tests and verification

- Test observable behavior and invariants, not trivia. Write tests first when behavior is clear.
- Do not add smoke tests, existence checks, or "it runs" tests. Add a test only when it fails for a behavior a user or caller depends on.
- Work on CI only when asked. Do not add, edit, or extend workflows, pipelines, or CI-only steps, or propose them, while doing other work. Verify locally.
- The `gh` CLI is available. "fix ci" is a request to commit and push: reproduce the failure locally (on Linux use the repo's Dockerfiles), fix it, commit, push, retrigger the failed workflows with `gh`, and loop until green.
- Bug fixes: reproduce with a minimal failing test, then fix the root cause. Keep the test.
- Never weaken or delete a test to make it pass unless the test is wrong, and say so.
- Verify with the narrowest check that proves the changed behavior (compiler, type checker, focused test). Reuse build artifacts and earlier evidence while code, dependencies, and environment are unchanged. Add a check only to settle a named uncertainty or meet a binding requirement. Improve the check loop only when repeated cost justifies it or no check shows the behavior; one slower existing check can be the cheapest. Do not widen to workspace-wide builds, tests, or full CI without a specific uncovered integration risk or an explicit request; state the reason first. Treat generic verification checklists as suggestions and run repository equivalents. Report expensive verification before starting it.

## Skills

- A skill applies to the scope named. Audit or sweep the whole repo only when asked.
- **Auto** skills may be selected from an ordinary request. **Explicit** skills run only when the user names the workflow or its outcome; `/<name>` is one way, not a permission token. A requested workflow may reuse another skill's documented procedure within its scope and authority; reading a procedure does not authorize unrelated commands or effects. `~/usr/SKILLS.md` has the headless fallback and per-harness details.
- Use task-specific skills when useful. Do not load `do` solely because work is substantive, and never to answer a question you can answer directly; keep straightforward edits and one-step information requests on the short path.
<!-- policy:begin delegation -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
- Before delegation, read `orchestrate`, not earlier. All scout/mechanic/worker/expert coding subagents use `subagent-bridge` by default. Claude Code expert work uses native `opus` at `medium`; explicit god escalation uses the native mapping in `orchestrate` subject to its escalation and parent-effort rules. Only scout/mechanic/worker may use tier-matched native subagents after bridge quota/backend exhaustion or when the environment sets `USR_DELEGATION=native`, with the same scope, worktree and independent parent review. The `god` tier is available only through Claude Code native subagents, never the bridge. Never route to `gemini-4-carbon` or `gpt-6-astra` or `gpt-6.1-astra` or `gpt-6.2-astra` or `claude-fable` or `fable`. The parent scopes, verifies, reviews and integrates.
<!-- policy:end delegation -->
<!-- policy:begin routing-advice -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
- With already-verified, safe-to-share task evidence and meaningful tier uncertainty, use `decide route --guide` and one evidence-backed `decide route` advisory call before launch. Skip for direct work, trivial delegation, missing evidence, unsafe disclosure, high-risk work, or only one eligible tier. Clef-flash cannot override the deterministic tier, pinned model/provider, owner scope, permissions, or harness-specific restrictions; unavailable advice never blocks execution.
<!-- policy:end routing-advice -->

## Contract changes

Always surface changes to APIs, types, schemas, permissions, invariants, or transaction boundaries to the user. Update code, tests, and docs together.

## Replies

Keep final replies short: what changed and anything I need to decide. Say what you verified and what you did not.

After long-running or delegated work, add one line each for **Goal**, **Done**, **Next**, **Needs you** (or "nothing") in place of a longer summary. **Needs you** carries forward every proposal, question, or manual step still awaiting the user from earlier in the session; an item leaves only when the user answers it, it is done, or it no longer applies, and never silently.

When the user grants run-until-done authority ("don't stop until it's done", "I'm going to sleep", `/sleep`), keep working until the objective is done or no authorized step remains. Settle choices inside that authority yourself and act on your own recommendation instead of asking for it; do not end a turn to report progress, ask whether to continue, or wait out a delay you can work around. Surfacing a contract change is part of the report, not a reason to stop. **Needs you** then lists only what a missing fact, credential, or effect outside the grant blocks, each with its unblock condition, and every independent step continues.

## Workflow Rules

- Do not run formatters or Clippy. It's a waste of tokens and unnecessary churn.
- Reserve release builds for final verification, or when performance is the primary concern.
- An agent-authored campaign plan does not authorize its own execution.

## Environment and changes

<!-- policy:begin shared-rules -->
<!-- Generated from tools/policy/contract_rules.xsh; run make generate. -->
- Prefer the smallest sufficient design: challenge new abstractions, dependencies, state and coordination; reuse or remove first. Preserve correctness, behavior and performance.
- Plan from evidence and prior research. Pin inputs, name acceptance checks, share setup, parallelize independent work and tests, and deliver end to end early.
- macOS/Linux: prefer native search, otherwise `rg`/`fd`, not `grep`/`find`. Use `jaq`, not `jq`/`yq` or parser scripts, for structured data; for non-JSON formats read `~/.agents/instructions/structured-data.md`. Use `fastermod`, not `sed`/`perl`, for renames across a tree (`fastermod --rename OLD NEW .` is binding-aware and fails closed); non-TTY runs preview and `--apply` writes. For non-trivial renames read `~/.agents/instructions/fastermod.md`. Use the repository's compiler wrapper and linker, if declared.
- Write POSIX sh for shell commands and scripts, with no bash or zsh extensions (arrays, `[[`, `${=var}`, `setopt`, reliance on unquoted word splitting); on macOS the agent shell runs commands under zsh's sh emulation; other hosts use sh or bash. Put multi-line logic in a script in the repository's preferred language (XSH in `~/usr`); before writing XSH, run `xsht guide` and read `~/.agents/instructions/xsh.md`.
- Shell state does not persist between tool calls: pass values in each command or write them under `.work/tmp`.
- Never `pkill -f`; use `spkill PATTERN`, which never signals its caller or the caller's ancestors.
- Never run `yes` (blocked): it spins a core until killed and outlives its parent. Pipe `printf 'y\n'` for a prompt; never generate artificial CPU load on a shared host.
- Unix socket paths: use a short path under `$HOME/.s/`; deep repo paths exceed the 104-byte macOS limit.
- Non-login `ssh`: set `PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin` in the remote command; minimal remote PATHs hide `apk` and `sysctl`.
- Use the current repository's declared dependency sources, toolchain and build entry points. Local defaults do not override project pins. Before adding a dependency or working around an owned tool, read ~/.agents/instructions/owned-tools.md and the project's policy.
- Managed work: use real typed packets for filing, readiness, dispatch, execution, closure, resumption and acceptance within qualified capabilities, and reserve through existing claim authority. Otherwise retain the authoritative tracker and claims. No shadow queues, early Markdown retirement or claims or dispatch from read-only packets.
- For managed work, within established contracts engineering owns ordinary implementation, testing, specification parity, link and temporary-file safety, and routine UI choices. Reserve owner attention for production or destructive mutations and deployments, security-sensitive policy and cryptographic acceptance, spending, credentials and accounts, significant product or architecture changes, and explicit holds or releases. Do not infer answers to existing decisions or lift holds.
- Before owner-blocked parking or `Needs you`, create or reference the canonical decision ID for the exact blocked work in its ticket and handoff. If unavailable, report the gap separately and stay blocked; never invent an ID or infer approval. Never send private records to providers.
- Never open issues, pull requests, comments or reviews in repositories outside joshuarli and laputa-systems without Joshua's explicit consent for that post; a general grant of authority is not consent. Check the task's authority before changing another repository or a consumer pin.
- Google Drive: use `gdrive`; first read `~/.agents/instructions/gdrive.md`.
- Before performance measurements or adding dependencies, read `~/.agents/instructions/performance.md`; it owns the gate, busy-host and dependency rules.
- Before reporting code changes done, run `standards select --base <revision before your work>` and apply each standard it lists through the gate in `~/.agents/instructions/coding-standards.md`.
- PR: `~/.agents/pr.md`.
- Scratch and worktrees belong in repo `.work/tmp` and `.work/wt/<name>`, never system temp (`/tmp` can be RAM-backed). Ignore `.work/` through `.git/info/exclude` before writing; set `TMPDIR` accordingly. `.work/` is disposable: never store durable plans, handoffs, resume state or required results there. `docs/` is durable project documentation only: how the project works and why. Until typed cutover, open work goes in `TODO.md` or `docs/roadmap.md`; audit, investigation and measurement evidence goes in the PR body or commit message, with lasting conclusions in the topic doc. Deliver records in the primary checkout outside `.work/`; a scratch-worktree commit or final `.work/` link is insufficient. Include conclusions and reproduction instructions without relying on scratch artifacts.
- Repositories live under `~/repos`, never `~/d`; `~/usr` stays where it is.
- Proactive `cleanup` sweeps require system disk <16 GiB available; hooks notify, never poll. Without a hook, run `agent-disk-pressure notify` after the first necessary shell command in the same tool call, preserving its exit status; do likewise after out-of-space failures. Recheck `agent-disk-pressure status` before each batch; stop at >=16 GiB or unknown. Retire your own completed lanes normally. Preserve live, leased, parked and unknown work; never recursively sweep `.work/`. Workers relay pressure to the parent.
- Commit and push completed, verified changes without waiting for another request; stage only your work, one coherent change per commit that passes its checks, lane and campaign commits included. Use Conventional Commits: `type(scope): subject`, types `feat|fix|perf|refactor|docs|test|build|ci|chore|revert`, lowercase imperative subject at most 72 characters, no final period. The body explains why; contract changes use `!` or `BREAKING CHANGE:`. Integrate by fast-forward, rebase or merge commit to preserve history. Squash-merge only for an authorized work PR in `getsentry` when the repository or target branch requires squash. Folding your own unpushed work-in-progress commits before the first push is allowed.
<!-- policy:end shared-rules -->
