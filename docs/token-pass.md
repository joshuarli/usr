# Vercel Token Pass

The subscription uses the existing AI Gateway provider in each harness. No
new command, wrapper, extension, proxy, Node package or Vercel CLI is required.

Create an API key in the [AI Gateway dashboard](https://vercel.com/dashboard)
on the team holding the subscription, with **Restrict to Token Pass only**
enabled. Do not use an ordinary metered Gateway key. The restriction is
enforced by Vercel; the key string does not prove its billing scope.

Store the key once with the existing vault:

```sh
vault set VERCEL_TOKEN_PASS_API_KEY
```

Expose it under the standard native provider variable in the environment
where the harnesses run. For example, in a POSIX shell:

```sh
export VERCEL_TOKEN_PASS_API_KEY="$(vault get VERCEL_TOKEN_PASS_API_KEY)"
export AI_GATEWAY_API_KEY="$VERCEL_TOKEN_PASS_API_KEY"
```

This is ordinary environment provisioning, not a harness launcher. Use your
existing private shell/session environment mechanism if you want it to persist
between terminal sessions. Do not commit the secret or put a literal key in
tracked JSON; automatic vault unlocks in shell startup and sync are deliberately
not added. The harness processes and their tools can inherit this variable.

Start `pi`, `opencode` or `fx` normally and choose their native provider/model
in the existing picker:

| Harness | Provider | Example model ID |
| --- | --- | --- |
| Pi | `vercel-ai-gateway` | `deepseek/deepseek-v4.1-flash-1214` |
| OpenCode | `vercel` | `deepseek/deepseek-v4.1-flash-1214` |
| FX | `gateway` | `deepseek/deepseek-v4.1-flash-1214` |

OpenCode's managed V2 config declares the native provider. Pi already supplies
the provider and catalog itself. FX reads `AI_GATEWAY_API_KEY` when its
`gateway` provider is selected, so the generated FX settings do not name a
credential source. The pinned FX release includes the Gateway; an earlier fork
release does not, and rejects the whole settings file when `credential_source`
is `ai_gateway_api_key`. Do not introduce a custom provider or a second auth
mechanism.

If a previous login supplied a regular Gateway key, remove that saved Gateway
credential or replace it with the restricted key using the harness's native
auth interface. Pi's saved provider credentials may override the environment.
OpenCode V2's background server may need to be restarted after changing its
environment; check the effective account rather than assuming a new terminal
changes an existing server. FX must not have a conflicting gateway_endpoint
override. Do not delete unrelated logins, configuration or sessions.

The managed interactive defaults remain unchanged. The shared bridge has an
independent `vercel-token-pass` switch (enabled by default) and uses Pi's native
`vercel-ai-gateway` provider with the exact DeepSeek 1214 checkpoint. Its
scout/mechanic/worker lanes use off/low/high effort after OpenCode Go and
before the metered OpenRouter terminal route; expert admits Max on OpenCode Go
first, then Max on Token Pass, then Max on OpenRouter only at admission. The default FX-first
ordering puts FX and Codex before the Pi ladder: FX OpenCode Go first, then FX on the
built-in `gateway` provider (the same restricted Token Pass key, delivered as
`AI_GATEWAY_API_KEY` through a mode-0600 secret env file), then the Pi ladder. Existing
native Go/FX child profiles are not changed.

The bridge resolves the dedicated `VERCEL_TOKEN_PASS_API_KEY` from the
environment or the existing vault entry, never an arbitrary metered Gateway
key. Pi must resolve the same key at admission; a conflicting saved Gateway
credential or non-native endpoint is refused. The key must be restricted to
Token Pass in Vercel; the local check cannot establish its server-side billing scope.

After pulling, run `sh sync links` and reconnect the bridge if needed. Use
`subagent-bridge model-check CWD worker` and `subagent-bridge model-check CWD expert`
to inspect the pinned routes. A recorded OpenCode Go quota failure skips that
route on new admission; a recognized pre-edit failure advances to the next
admitted Pi destination. Work with edits or uncertain admission is never replayed.
Previously admitted sessions retain their old plan; dispatch a new lane only
after the old one is reconciled. Verify the actual served provider is
`token-pass` in Vercel observability with a disposable one-file worktree
before unattended use.

## Verification

After `sh sync`, use a short request in each actual installed client and confirm
the effective credential, model and Token Pass usage in the Gateway dashboard.
Check the provider/model appears in the installed Pi catalog (the generated Pi models overlay supplies it while the pinned runtime lacks it; see [Pi](pi.md)) and OpenCode
integration list, and verify FX reports the environment credential source.
Do not test quota exhaustion with a metered key. The native client behavior
and subscription billing require this live qualification.

Implementation reference:
[Vercel coding-agent setup source](https://github.com/vercel/vercel/tree/main/internals/cli-core/src/util/ai-gateway/coding-agents/agents).
