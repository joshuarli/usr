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
export AI_GATEWAY_API_KEY="$(vault get VERCEL_TOKEN_PASS_API_KEY)"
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
credential source: an FX build without the Gateway rejects the whole settings
file when `credential_source` is `ai_gateway_api_key`. The pinned FX release does
not include the Gateway; it needs a release built after the Gateway was restored.
Do not introduce a custom provider or a second auth mechanism to work around it.

If a previous login supplied a regular Gateway key, remove that saved Gateway
credential or replace it with the restricted key using the harness's native
auth interface. Pi's saved provider credentials may override the environment.
OpenCode V2's background server may need to be restarted after changing its
environment; check the effective account rather than assuming a new terminal
changes an existing server. FX must not have a conflicting gateway_endpoint
override. Do not delete unrelated logins, configuration or sessions.

The managed interactive defaults, model allowlists for delegated subagents and
automatic bridge routes remain unchanged. A model selection for a parent does
not automatically move its native child profiles to Gateway.

## Verification

After `sh sync`, use a short request in each actual installed client and confirm
the effective credential, model and Token Pass usage in the Gateway dashboard.
Check the provider/model appears in the installed Pi catalog and OpenCode
integration list, and verify FX reports the environment credential source.
Do not test quota exhaustion with a metered key. The native client behavior
and subscription billing require this live qualification.

Implementation reference:
[Vercel coding-agent setup source](https://github.com/vercel/vercel/tree/main/internals/cli-core/src/util/ai-gateway/coding-agents/agents).
