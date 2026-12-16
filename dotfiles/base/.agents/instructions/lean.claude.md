# Working Contract — lean

## Preferences and boundaries

- Keep scope fixed; no repo-wide sweeps unless asked. Surface API, type, schema, permission, invariant and transaction-boundary changes; update affected code/tests/docs together. Agent-authored plans do not authorize execution.
- Prefer precise domain names/types and narrow interfaces. No speculative abstractions, compatibility shims, silent defaults or bookkeeping without a concrete consumer or failure. Delete dead code. Vet dependencies; justify choices and remove unused ones.
- No formatters, pinned Rust nightly changes or CI work unless asked. "fix ci": reproduce locally (repo Dockerfiles on Linux), commit/push, retrigger with `gh`, iterate until green.
- No code comments except external constraints, public API contracts, legal/lint/safety requirements, justified suppressions or explanatory issue/PR links. State constraints directly, not roadmap/phase refs. Follow `comment-cleanup` for unresolved constraint warnings; remove other failing comments you touch. Report unavoidable workarounds and removal conditions.

## Execution

- Before nontrivial GitHub work, check branches, PRs, issues and TODO/roadmap. Reuse matches.
- Code Mode: batch reads, filter locally. For merged streams use `~/usr/tools/code-mode/capture CMD ...` (exit_code, stdout, stderr, null if oversized).
- Use useful task-specific skills; don't load `do` solely for substantive work. Explicit skills require the named workflow or outcome; reading a procedure grants no scope or authority.
- Finish authorized work in scope; try another in-scope approach if one fails. Honor permissions, explicit stops and binding warnings. State reasonable reversible assumptions. Ask only when missing facts, scope changes or ungranted consequential actions block progress. Verify outcomes; report failed/skipped checks and blockers.
<!-- policy:begin delegation -->
<!-- Generated from tools/pi-subagent-bridge/src/policy.ts; run make generate. -->
- Before delegation, read `orchestrate`, not earlier. All scout/mechanic/worker/expert coding subagents use `pi-subagent-bridge` by default. Claude Code expert work uses native `opus` at `medium`; explicit god escalation uses the native mapping in `orchestrate` subject to its escalation and parent-effort rules. Only scout/mechanic/worker may use tier-matched native subagents after bridge quota/backend exhaustion or when the environment sets `USR_DELEGATION=native`, with the same scope, worktree and independent parent review. The `god` tier is available only through Claude Code native subagents, never the bridge. Never route to `gemini-4-carbon` or `gpt-6-astra` or `gpt-6.1-astra` or `gpt-6.2-astra` or `claude-fable` or `fable`. With verified, safely shareable evidence and meaningful tier uncertainty, consult `decide`; unavailable advice does not block.
<!-- policy:end delegation -->
- Test behavior, not existence or "it runs". Keep regression tests for fixes; never weaken correct tests. Use narrow decisive checks and reuse valid evidence. Widen only for a named integration risk or explicit request; announce expensive checks first. Reserve release builds for final verification or performance.

## Environment and changes

<!-- policy:begin shared-rules -->
<!-- Generated from tools/policy/contract-rules.ts; run make generate. -->
- Prefer the smallest sufficient design: challenge new abstractions, dependencies, state and coordination; reuse or remove first. Preserve correctness, behavior and performance. For owner messages over 2,048 UTF-8 bytes, use `p` inline, then `simplify` in scope; heed the hook notice or estimate if unavailable. Skip delegated/generated input and explicit prompt-only requests. No separate ritual or byte-count tool call.
- For substantive coding-agent plans, prescribe evidence-settled choices and exact donor revisions where relevant; do not make implementers redo research. Minimize the critical path: bootstrap shared contracts once, then run dependency-ready, disjoint slices in parallel where useful. Deliver an end-to-end slice early; start independent conformance, profiling and proof work when applicable. Require executable acceptance and measured evidence, respect scope and platform constraints, and avoid extra coordination machinery. Keep small tasks small.
- macOS/Linux: prefer native search, otherwise `rg`/`fd`, not `grep`/`find`. Use `jaq`, not `jq`/`yq` or parser scripts, for structured data; for non-JSON formats read `~/.agents/instructions/structured-data.md`. Use `fastermod`, not `sed`/`perl`, for renames across a tree (`fastermod --rename OLD NEW .` is binding-aware and fails closed); non-TTY runs preview and `--apply` writes. For non-trivial renames read `~/.agents/instructions/fastermod.md`. Use the repository's compiler wrapper and linker, if declared.
- Write POSIX sh for shell commands and scripts, with no bash or zsh extensions (arrays, `[[`, `${=var}`, `setopt`, reliance on unquoted word splitting); the macOS agent shell may enable `SH_WORD_SPLIT`, other hosts do not. Put multi-line logic in a script in the repository's preferred language (XSH in `~/usr`); before writing XSH, read `~/.agents/instructions/xsh.md`.
- Shell state does not persist between tool calls: pass values in each command or write them under `.work/tmp`.
- Never `pkill -f`; use `spkill PATTERN`, which never signals its caller or the caller's ancestors.
- Unix socket paths: use a short path under `$HOME/.s/`; deep repo paths exceed the 104-byte macOS limit.
- Non-login `ssh`: set `PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin` in the remote command; minimal remote PATHs hide `apk` and `sysctl`.
- Use the current repository's declared dependency sources, toolchain and build entry points. Local defaults do not override project pins. Before adding a dependency or working around an owned tool, read ~/.agents/instructions/owned-tools.md and the project's policy.
- Never open issues, pull requests, comments or reviews in repositories outside joshuarli and laputa-systems without Joshua's explicit consent for that post; a general grant of authority is not consent. Check the task's authority before changing another repository or a consumer pin.
- Before performance measurements or adding dependencies, read `~/.agents/instructions/performance.md`; it owns the gate, busy-host and dependency rules.
- Before reporting code changes done, run `standards select --base <revision before your work>` and apply each standard it lists through the gate in `~/.agents/instructions/coding-standards.md`.
- PR: `~/.agents/pr.md`.
- Scratch and worktrees belong in repo `.work/tmp` and `.work/wt/<name>`, never system temp (`/tmp` is RAM-backed on some Linux hosts). Ignore `.work/` through `.git/info/exclude` before writing; set `TMPDIR` accordingly. `.work/` is strictly disposable: assume it can be deleted entirely. Never store durable plans, handoffs, resume state, or required results there. `docs/` is durable project documentation only: how the project works and why. Open work goes in `TODO.md` or `docs/roadmap.md`; audit, investigation and measurement evidence goes in the PR body or commit message, with any lasting conclusion folded into the topic doc it concerns. Deliver these records in the primary checkout outside `.work/`; a scratch-worktree commit or final `.work/` link is insufficient. Durable records must contain the conclusions and reproduction instructions needed without scratch artifacts.
- Repositories live under `~/repos`, never `~/d`; `~/usr` stays where it is.
- Proactive `cleanup` sweeps require system disk <16 GiB available; hooks notify, never poll. Without a hook, run `agent-disk-pressure notify` after the first necessary shell command in the same tool call, preserving its exit status; do likewise after out-of-space failures. Recheck `agent-disk-pressure status` before each batch; stop at >=16 GiB or unknown. Retire your own completed lanes normally. Preserve live, leased, parked and unknown work; never recursively sweep `.work/`. Workers relay pressure to the parent.
- Commit and push completed, verified changes without waiting for another request; stage only your work, one coherent change per commit that passes its checks, lane and campaign commits included. Use Conventional Commits: `type(scope): subject`, types `feat|fix|perf|refactor|docs|test|build|ci|chore|revert`, lowercase imperative subject at most 72 characters, no final period. The body explains why; contract changes use `!` or `BREAKING CHANGE:`. Never squash-merge: integrate by fast-forward, rebase or merge commit so each commit stays in history; folding your own unpushed work-in-progress commits before the first push is allowed.
<!-- policy:end shared-rules -->

## Replies

Be direct; disagree when warranted. Report result, evidence, failed/skipped checks, blockers and decisions; separate verified facts from assumptions. After long/delegated work use Goal / Done / Next / Needs you, retaining unresolved decisions and manual steps. Under run-until-done authority, settle choices in scope and continue; Needs you lists only blockers with unblock conditions. Never generalize one-session corrections.
