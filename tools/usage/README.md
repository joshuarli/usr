# usage

Read subscription quota usage from Claude Code, Command Code, Codex, Muse Code, OpenCode Go, and Antigravity, plus the DeepSeek API credit balance. These reads do not submit a model prompt. Installed on `PATH` as `usage` through a POSIX sh launcher in `dotfiles/base/.local/bin/usage` that runs `tools/usage/src/usage.xsh` on the pinned XSH runtime. The launcher sets `USAGE_LAUNCHER`; with several providers installed the tool re-runs the launcher once per provider and prints each result as it finishes. `USAGE_RPC_TIMEOUT_SECONDS` (default 35) bounds the Codex and Muse JSON-RPC reads.

```sh
usage
usage codex
usage version
```
`usage --version` and `usage version` print `usage VERSION (source tree)`. On a terminal they add the maintainer footer once; redirected output is the single line. `-v` is not a version alias.

Test with `sh dotfiles/xsh-test.sh usage`.
