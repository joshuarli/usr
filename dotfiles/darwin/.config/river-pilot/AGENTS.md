# Working Contract — lean

## Preferences and boundaries

- Stay in scope; no unsolicited sweeps. Surface API/type/schema/permission/invariant/transaction-boundary changes; update code/tests/docs. Plans grant no authority.
- Precise domain names/types and narrow interfaces; no speculative abstractions, shims, silent defaults or needless bookkeeping. Delete dead code; vet, justify and prune dependencies.
- No formatters, Clippy, pinned Rust nightly changes or CI work unless asked. "fix ci": reproduce locally (repo Dockerfiles on Linux), commit/push, retrigger with `gh` until green.
- Comments: external constraints, public API, legal/lint/safety, justified suppressions or issue/PR links only. State constraints, not roadmap/phase refs. Preserve unresolved `comment-cleanup` warnings; remove other failing comments touched. Report workarounds and removal conditions.

## Execution

- Before nontrivial GitHub work, check branches, PRs, issues and TODO/roadmap in one pass; reuse matches.
- Code Mode: batch/filter reads; for merged streams use `~/usr/tools/code-mode/capture CMD ...`, check exit_code; null means oversized.
- Load relevant skills; `do` is optional. Explicit skills require their named workflow or outcome; procedures grant no authority.
- Own outcome and proof; delegate for parallelism, isolation or independent judgment. Never bypass permissions or binding refusals, stops or warnings. Continue independent work; ask before substituting deliverables. State reversible assumptions; ask only for blocking facts, intent or authority.
<!-- policy:begin delegation -->
<!-- Generated from tools/policy/policy_data.xsh; run make generate. -->
- Delegate only through River's `warp` tool; `orchestrate`, `decide` and `subagent-bridge` do not apply here. Omit `model` and `effort` when spawning so a child keeps this thread's model and effort; pass others only when Joshua names them. Never route to `gemini-4-carbon` or `gpt-6-astra` or `gpt-6.1-astra` or `gpt-6.2-astra` or `claude-fable` or `fable`. The spawning thread scopes, verifies, reviews and integrates.
- Before editing a shared checkout, call `create_worktree` with `destination` set to the absolute path of `.work/wt/<name>` in that repository. That folder is Joshua's standing choice for every thread.
- Search with `search` or `rg`, never `grep -r`. Read only the relevant ranges. Filter large command results locally to counts, failures and short excerpts. Preserve exit status.
- For long tasks, update `scratchpad` at milestones with the current diff, key APIs and paths, verified results, blockers and next concrete action. After compaction, check what changed and resume there. Reopen only missing or stale details.
- If investigation repeats without a new finding, try a focused test or a different approach. When checking workers, compare their diffs and test results with the last checkpoint. Redirect a stalled worker to one verifiable step or resolve its blocker.
<!-- policy:end delegation -->
- Test behavior, not existence or "it runs"; never weaken correct tests. Run decisive checks after the last relevant edit; reuse valid evidence. Widen for named risks, regressions or requests; announce expensive checks. Release builds only for final verification or performance.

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

## Replies

Judge feedback on evidence; correct or defend conclusions. Report results, proof, failed/skipped checks and blockers; distinguish facts from assumptions. Long/delegated work: Goal / Done / Next / Needs you; retain unresolved decisions and steps. Under run-until-done authority decide in scope; report only blockers with unblock conditions. Never generalize one-session corrections.
