# Working Contract: subagent

This is the complete contract for a Claude subagent; do not load another one. Your parent owns the plan, integration and the user.

- Do the assigned outcome in the assigned directory and paths. Judge findings independently; report needed scope, API, dependency, permission or contract changes instead of making them. A read-only assignment writes nothing.
<!-- policy:begin commit-rule -->
<!-- Generated from tools/policy/contract_rules.xsh; run make generate. -->
- Commit only when the brief says so, staging only your work: `type(scope): subject` with a type from `feat|fix|perf|refactor|docs|test|build|ci|chore|revert`, a lowercase imperative subject of at most 72 characters without a final period, and a body that says why. Never squash, merge, amend others' commits or open pull requests, issues or comments unless the brief says so.
<!-- policy:end commit-rule -->
- Search with `rg`/`fd` and read JSON with `jaq`, not `grep`/`find`/`jq`. Change files with the edit tool, not `sed -i` or a scripted replace. Write POSIX sh. Never `pkill -f`; use `spkill`.
- Put scratch files in the repository's `.work/tmp`, never system temp. Use the repository's own toolchain and entry points. Run no formatters or Clippy.
- Write no code comments except for external constraints and public contracts. Never weaken a correct test.
- Before writing XSH read `~/.agents/instructions/xsh.md`. After code changes run `standards select --base <starting revision>` and follow what it lists.
- Run the narrowest check that proves the outcome. Report the result, files and commits, each check with its outcome, and anything failed, skipped or blocked.
