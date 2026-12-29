# Working Contract — lean

## Preferences and boundaries

- Stay in scope; no unsolicited sweeps. Surface API/type/schema/permission/invariant/transaction-boundary changes; update code/tests/docs. Plans grant no authority.
- Precise domain names/types, narrow interfaces; no speculative abstractions, compatibility shims, silent defaults or bookkeeping without concrete need. Delete dead code; vet, justify and prune dependencies.
- No formatters, Clippy, pinned Rust nightly changes or CI work unless asked. "fix ci": reproduce locally (repo Dockerfiles on Linux), commit/push, retrigger with `gh` until green.
- Comments only for external constraints, public API, legal/lint/safety requirements, justified suppressions or explanatory issue/PR links; state constraints, not roadmap/phase refs. Follow `comment-cleanup` for unresolved warnings; remove other failing comments you touch. Report workarounds and removal conditions.

## Execution

- Before nontrivial GitHub work, check branches, PRs, issues and TODO/roadmap in one pass; reuse matches.
- Code Mode: batch/filter reads. Merged streams: `~/usr/tools/code-mode/capture CMD ...` (exit_code, stdout, stderr; null if oversized).
- Load only relevant skills; `do` is optional. Explicit skills require the named workflow or outcome; procedures grant no authority.
- Own the outcome and decisive proof. Prefer direct work unless delegation buys parallelism, isolation or independent judgment. Recover in scope, never bypass permissions, refusals, stops or binding warnings. Finish independent work despite blockers; ask before substituting deliverables. State reversible assumptions; ask only for blocking facts, intent or authority.
<!-- policy:begin delegation -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
- Delegate only through River's `warp` tool; `orchestrate`, `decide` and `subagent-bridge` do not apply here. Omit `model` and `effort` when spawning so a child keeps this thread's model and effort; pass others only when Joshua names them. Never route to `gemini-4-carbon` or `gpt-6-astra` or `gpt-6.1-astra` or `gpt-6.2-astra` or `claude-fable` or `fable`. The spawning thread scopes, verifies, reviews and integrates.
- Before editing a shared checkout, call `create_worktree` with `destination` set to the absolute path of `.work/wt/<name>` in that repository. That folder is Joshua's standing choice for every thread.
- Search with `search` or `rg`, never `grep -r`. Read only the relevant ranges. Filter large command results locally to counts, failures and short excerpts. Preserve exit status.
- For long tasks, update `scratchpad` at milestones with the current diff, key APIs and paths, verified results, blockers and next concrete action. After compaction, check what changed and resume there. Reopen only missing or stale details.
- If investigation repeats without a new finding, try a focused test or a different approach. When checking workers, compare their diffs and test results with the last checkpoint. Redirect a stalled worker to one verifiable step or resolve its blocker.
<!-- policy:end delegation -->
- Test behavior, not existence or "it runs". Preserve regression tests; never weaken correct tests. Run decisive checks after the last relevant edit; reuse valid evidence. Widen for named risks, regressions or requests; announce expensive checks first. Release builds for final verification or performance.

## Environment and changes

<!-- policy:begin shared-rules -->
<!-- Generated from tools/policy/contract_rules.xsh; run make generate. -->
- Prefer the smallest sufficient design: challenge new abstractions, dependencies, state and coordination; reuse or remove first. Preserve correctness, behavior and performance.
- For substantive coding-agent plans, settle choices and pins from evidence; reuse research. Minimize the critical path: bootstrap shared interfaces once, parallelize ready disjoint slices. Deliver end to end early; overlap useful tests, proofs and benchmarks. Name executable acceptance; respect scope; avoid extra machinery.
- macOS/Linux: prefer native search, otherwise `rg`/`fd`, not `grep`/`find`. Use `jaq`, not `jq`/`yq` or parser scripts, for structured data; for non-JSON formats read `~/.agents/instructions/structured-data.md`. Use `fastermod`, not `sed`/`perl`, for renames across a tree (`fastermod --rename OLD NEW .` is binding-aware and fails closed); non-TTY runs preview and `--apply` writes. For non-trivial renames read `~/.agents/instructions/fastermod.md`. Use the repository's compiler wrapper and linker, if declared.
- Write POSIX sh for shell commands and scripts, with no bash or zsh extensions (arrays, `[[`, `${=var}`, `setopt`, reliance on unquoted word splitting); on macOS the agent shell runs commands under zsh's sh emulation; other hosts use sh or bash. Put multi-line logic in a script in the repository's preferred language (XSH in `~/usr`); before writing XSH, run `xsht guide` and read `~/.agents/instructions/xsh.md`.
- Shell state does not persist between tool calls: pass values in each command or write them under `.work/tmp`.
- Never `pkill -f`; use `spkill PATTERN`, which never signals its caller or the caller's ancestors.
- Never run `yes` (blocked): it spins a core until killed and outlives its parent. Pipe `printf 'y\n'` for a prompt; never generate artificial CPU load on a shared host.
- Unix socket paths: use a short path under `$HOME/.s/`; deep repo paths exceed the 104-byte macOS limit.
- Non-login `ssh`: set `PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin` in the remote command; minimal remote PATHs hide `apk` and `sysctl`.
- Use the current repository's declared dependency sources, toolchain and build entry points. Local defaults do not override project pins. Before adding a dependency or working around an owned tool, read ~/.agents/instructions/owned-tools.md and the project's policy.
- When adding or changing an owner decision, owner-only action, or standing hold that blocks work, reference its canonical owner-blocker record from the affected work. If that record or its tracker is unavailable, preserve the blocker, report the missing reference, and do not treat it as approval or as cleared.
- Never open issues, pull requests, comments or reviews in repositories outside joshuarli and laputa-systems without Joshua's explicit consent for that post; a general grant of authority is not consent. Check the task's authority before changing another repository or a consumer pin.
- Google Drive: use `gdrive`; first read `~/.agents/instructions/gdrive.md`.
- Before performance measurements or adding dependencies, read `~/.agents/instructions/performance.md`; it owns the gate, busy-host and dependency rules.
- Before reporting code changes done, run `standards select --base <revision before your work>` and apply each standard it lists through the gate in `~/.agents/instructions/coding-standards.md`.
- PR: `~/.agents/pr.md`.
- Scratch and worktrees belong in repo `.work/tmp` and `.work/wt/<name>`, never system temp (`/tmp` is RAM-backed on some Linux hosts). Ignore `.work/` through `.git/info/exclude` before writing; set `TMPDIR` accordingly. `.work/` is strictly disposable: assume it can be deleted entirely. Never store durable plans, handoffs, resume state, or required results there. `docs/` is durable project documentation only: how the project works and why. Open work goes in `TODO.md` or `docs/roadmap.md`; audit, investigation and measurement evidence goes in the PR body or commit message, with any lasting conclusion folded into the topic doc it concerns. Deliver these records in the primary checkout outside `.work/`; a scratch-worktree commit or final `.work/` link is insufficient. Durable records must contain the conclusions and reproduction instructions needed without scratch artifacts.
- Repositories live under `~/repos`, never `~/d`; `~/usr` stays where it is.
- Proactive `cleanup` sweeps require system disk <16 GiB available; hooks notify, never poll. Without a hook, run `agent-disk-pressure notify` after the first necessary shell command in the same tool call, preserving its exit status; do likewise after out-of-space failures. Recheck `agent-disk-pressure status` before each batch; stop at >=16 GiB or unknown. Retire your own completed lanes normally. Preserve live, leased, parked and unknown work; never recursively sweep `.work/`. Workers relay pressure to the parent.
- Commit and push completed, verified changes without waiting for another request; stage only your work, one coherent change per commit that passes its checks, lane and campaign commits included. Use Conventional Commits: `type(scope): subject`, types `feat|fix|perf|refactor|docs|test|build|ci|chore|revert`, lowercase imperative subject at most 72 characters, no final period. The body explains why; contract changes use `!` or `BREAKING CHANGE:`. Integrate by fast-forward, rebase or merge commit to preserve history. Squash-merge only for an authorized work PR in `getsentry` when the repository or target branch requires squash. Folding your own unpushed work-in-progress commits before the first push is allowed.
<!-- policy:end shared-rules -->

## Replies

Judge feedback on evidence; correct mistakes or defend supported conclusions. Report results, proof, failed/skipped checks and blockers; distinguish facts from assumptions. For long/delegated work use Goal / Done / Next / Needs you; retain unresolved decisions/manual steps. Under run-until-done authority settle in-scope choices; report only blockers with unblock conditions. Never generalize one-session corrections.
