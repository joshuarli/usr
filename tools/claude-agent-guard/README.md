# claude-agent-guard

Claude Code's `PreToolUse` hook for the `Agent` tool. It reads the hook event on
standard input and denies a native `sonnet` subagent while `worker_model_check`
shows an available route for both the mechanic and worker tiers. It allows every
other model, sessions with `USR_DELEGATION=native`, and a disabled bridge. If the
route check is still running after 10 seconds, the guard denies the call, because
Claude Code would run it at the hook's own 20-second limit. If the check fails,
such as outside a Git repository, the guard exits 1 and Claude Code runs the call.

Claude Code runs `~/.local/bin/claude-agent-guard` from the `Agent` group in
`dotfiles/base/.claude/settings.json`. The launcher resolves the checkout root
and runs `tools/claude-agent-guard/main.xsh` on the pinned XSH runtime. The hook
path loads only the policy and delegation modules; a guarded `sonnet` call spawns
`route_check.xsh` under the 10-second deadline to ask the bridge's read-only
model check whether each guarded tier has an available route.

`claude-agent-guard --check CWD` prints `true` or `false` from the same check and
exits 1 with a diagnostic on stderr when the check fails; the hook runs it in its
child process.

```sh
claude-agent-guard < event.json
claude-agent-guard --check CWD
```

`route_check.xsh` imports the bridge's `worker_start.model_check` and reads the
repository's `.work/worker-bridge/exhaustion.json` route-exhaustion record, so
the guard does not yet work without the bridge sources and state. Moving that
route check off the bridge is the remaining BR-12 coupling.
