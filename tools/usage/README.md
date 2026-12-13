# usage

Read subscription quota usage from Claude Code, Command Code, Codex, Muse Code, OpenCode Go, and Antigravity, plus the DeepSeek API credit balance. These reads do not submit a model prompt. Installed on `PATH` as `usage` via a shim in `dotfiles/base/.local/bin/usage`.

```sh
usage
usage codex
usage version
```
`usage --version` and `usage version` print `usage VERSION (source tree)`. On a terminal they add the maintainer footer once; redirected output is the single line. `-v` is not a version alias.

