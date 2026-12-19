# Vercel Token Pass

Use a separate, restricted Vercel AI Gateway credential for subscription-backed
inference. No Vercel CLI, npm setup, linked Vercel project, local proxy, or
per-harness copy of the secret is needed.

1. In the [AI Gateway dashboard](https://vercel.com/dashboard), select the team
   with Token Pass and create an API key with **Restrict to Token Pass only**
   under Advanced Configuration. A regular Gateway key is not a substitute:
   the restriction is what prevents metered provider fallback. Check the team
   and key scope in the dashboard; the launcher cannot infer the scope from
   the opaque key.
2. Store it with the existing secret manager: `vault set VERCEL_TOKEN_PASS_API_KEY`.
3. After pulling and syncing this checkout, run:

   ```sh
   token-pass pi
   token-pass opencode
   token-pass fx
   ```

   Optionally provide one first prompt, e.g. `token-pass pi -- 'review this diff'`.
   The initial model is the featured `deepseek/deepseek-v4.1-flash-1214`;
   Pi and fx request High, and OpenCode uses its catalog model's selected effort.
   The launcher does not change the standard OpenCode Go defaults or bridge
   admission. It checks the existing harness switch before reading vault.

The key is fetched at launch and exported as `AI_GATEWAY_API_KEY` only to that
harness process. It is not written to a tracked file, the shell command line, or
the persistent harness credential stores by the launcher. The harness's own
tools and subprocesses may inherit the environment; use only trusted projects
and hooks. The launcher rejects a higher-priority saved Pi Gateway credential,
a Pi Gateway model override, a saved OpenCode Vercel account, or a saved fx
credential source or endpoint; it does not delete or replace them. OpenCode
uses a standalone server so an already-running service cannot use stale
credentials. Normal interactive model changes or native subagents are not
constrained by this initial route; existing tier pins remain unchanged.

The currently installed upstream fx release has a built-in Gateway provider;
the slimmed Laputa fleet profile deliberately rejects it. Do not deploy that
profile expecting this launcher to work until the fork's Token Pass route is
qualified. Do not re-enable generic Gateway billing merely to make fx launch.

## Qualification

- Offline: `node --test dotfiles/token-pass-test.mjs` (requires jaq). This tests
  launch arguments, vault selection, conflicting credentials and failure paths
  against stubs; it does not prove installed harness behavior.
- On the actual host: run each command with a short prompt, confirm effective
  model and credential source, and inspect the Vercel AI Gateway logs for Token
  Pass consumption. Compare tool calls, reported thinking effort, cache reads
  and throughput against the existing OpenCode Go route before adding an
  automated worker lane. Do not use a regular Gateway key to test exhaustion.

References: [Token Pass](https://vercel.com/docs/ai-gateway/token-pass),
[Pi credentials](https://docs.pi.dev/latest/providers),
[OpenCode environment credentials](https://opencode.ai/docs/cli/providers/),
[fx authentication](https://fx.sh/docs/getting-started/authentication).
