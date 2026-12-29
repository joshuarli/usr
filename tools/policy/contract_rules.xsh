##! The rules that every generated Working Contract shares.

## The types a commit subject may start with. `make generate` copies them and the limit below into the contracts and tools/owned-git-hook/hook.xsh.
## Stuff's PR-title rule is not generated: change xsh/repomod/conventional_commits.xsh in laputa-systems/stuff too.
export const COMMIT_TYPES = "feat|fix|perf|refactor|docs|test|build|ci|chore|revert"
## The most characters a commit subject may have.
export const COMMIT_SUBJECT_MAX = 72

## The shared rules, one Markdown bullet per line.
export pure shared_rules() -> Str {
  r"""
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
- Commit and push completed, verified changes without waiting for another request; stage only your work, one coherent change per commit that passes its checks, lane and campaign commits included. Use Conventional Commits: `type(scope): subject`, types `@TYPES@`, lowercase imperative subject at most @MAX@ characters, no final period. The body explains why; contract changes use `!` or `BREAKING CHANGE:`. Integrate by fast-forward, rebase or merge commit to preserve history. Squash-merge only for an authorized work PR in `getsentry` when the repository or target branch requires squash. Folding your own unpushed work-in-progress commits before the first push is allowed.
""".trim().replace("@TYPES@", with: COMMIT_TYPES).replace("@MAX@", with: f"{COMMIT_SUBJECT_MAX}")
}

## The commit rule of the Claude child contract, one Markdown bullet.
export pure child_commit_rule() -> Str {
  f"- Commit only when the brief says so, staging only your work: `type(scope): subject` with a type from `{COMMIT_TYPES}`, a lowercase imperative subject of at most {COMMIT_SUBJECT_MAX} characters without a final period, and a body that says why. Never squash, merge, amend others' commits or open pull requests, issues or comments unless the brief says so."
}

## The constants of the commit-msg hook, as XSH source.
export pure hook_constants() -> Str {
  f"const COMMIT_TYPES = \"{COMMIT_TYPES}\"\nconst SUBJECT_MAX = {COMMIT_SUBJECT_MAX}"
}
