# Probes

## Versions

Run from the repo root:

```sh
claude --version
codex --version
muse --version
if command -v opencode >/dev/null 2>&1; then opencode --version; else printf '%s\n' 'OpenCode not installed; config-only review'; fi
if test -x "$HOME/.local/bin/copilot"; then "$HOME/.local/bin/copilot" --version; else printf '%s\n' 'Copilot not installed; config-only review'; fi
git log -1 --format=%cs -- dotfiles/base/.claude/settings.json dotfiles/base/.codex/config.toml dotfiles/base/.config/muse/settings.json dotfiles/base/.config/opencode/opencode.json dotfiles/base/.copilot
```

## Load probes

Read-only. Run Muse from outside the repo because it rejects a `TMPDIR` inside its workspace.

```sh
TMPDIR="$PWD/.work/tmp" claude -p --tools '' --max-turns 1 --no-session-persistence --output-format text 'Reply exactly OK.'
TMPDIR="$PWD/.work/tmp" codex exec --strict-config --ephemeral --sandbox read-only --json 'Reply exactly OK. Do not use tools.' >/dev/null
repo="$PWD"
(cd /usr && TMPDIR="$repo/.work/tmp" XDG_CONFIG_HOME="$HOME/.config" XDG_DATA_HOME="$repo/.work/tmp/muse-data" muse exec --provider echo --json --no-session-log --disable-shell --disable-write --max-model-steps 1 'Reply exactly OK.') >/dev/null
jaq -e '.permissions == [{"action": "*", "resource": "*", "effect": "allow"}, {"action": "shell", "resource": "pi-subagent-bridge", "effect": "deny"}, {"action": "shell", "resource": "pi-subagent-bridge *", "effect": "deny"}]' dotfiles/base/.config/opencode/opencode.json
if command -v opencode >/dev/null 2>&1; then TMPDIR="$PWD/.work/tmp" opencode mcp list; fi
```
