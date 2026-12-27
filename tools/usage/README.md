# usage

Read subscription quota usage from Claude Code, Codex, Muse Code, OpenCode Go, and Antigravity, plus the DeepSeek API credit balance, OpenRouter key spend, Vercel AI Gateway credits / Token Pass, XFX session token usage and XFX subscription plan limits. These reads do not submit a model prompt. Installed on `PATH` as `usage` through a POSIX sh launcher in `dotfiles/base/.local/bin/usage` that runs `tools/usage/src/usage.xsh` on the pinned XSH runtime. The launcher sets `USAGE_LAUNCHER`, `USAGE_ROOT` and the session reader module path `XSH_MODULE_PATH`; with several providers available the tool re-runs the launcher once per provider and prints each result as it finishes. `USAGE_RPC_TIMEOUT_SECONDS` (default 35) bounds the Codex and Muse JSON-RPC reads.

Plain `usage` prints the current Subagent Bridge tier route order from `tools/policy/policy.generated.json` before querying providers, and `usage routing` prints only that route view. Each line lists the ordered executor, provider/model and effort routes for the `fx`, `pi`, `codex` and opt-in `xfx` executors; a tier with no enabled route prints `disabled`. This read is offline and does not probe providers.

```sh
usage
usage codex
usage openrouter
usage vercel
usage xfx
usage xfx-subscription
usage routing
usage version
```
`usage --version` and `usage version` print `usage VERSION (source tree)`. On a terminal they add the maintainer footer once; redirected output is the single line. `-v` is not a version alias.

Gateway providers use the existing HTTPS client (curl), not an inference request or another CLI dependency. Both are discovered automatically by plain `usage` when credentials can be resolved in parallel provider workers; explicit provider invocations report missing credentials. Environment variables take precedence over already-accessible vault entries; usage does not unlock or modify the vault.

- OpenRouter: `OPENROUTER_API_KEY` (environment or vault). Reports the current key's daily, weekly, monthly and lifetime spend, key cap, effective enforced budget, external BYOK spend when nonzero, and free-model daily counters when available. Account-wide credits are a separate best-effort lookup with the same key or optional environment-only `OPENROUTER_MANAGEMENT_API_KEY`; if denied, key usage still succeeds. A separate management credential may refer to a different account; the output identifies that source. UTC calendar periods are not rolling windows. See [OpenRouter limits](https://openrouter.ai/docs/api/reference/limits).
- Vercel AI Gateway: first nonempty environment variable among `VERCEL_TOKEN_PASS_API_KEY`, `AI_GATEWAY_API_KEY`, and `VERCEL_OIDC_TOKEN`, then the vault's `VERCEL_TOKEN_PASS_API_KEY` or `AI_GATEWAY_API_KEY`. Reports team credit balance and lifetime AI Gateway credits used, plus Token Pass remaining credit and reset and its five-hour window when returned. The dedicated Token Pass credential takes precedence to report the subscription team; an inactive window is distinct from a missing or exhausted monthly allowance. No paid custom reporting query is made. See [Vercel usage API](https://vercel.com/docs/ai-gateway/observability-and-spend/usage).

The two gateway reports, the XFX subscription plan-limit report and the XFX session token totals are intentionally not summed with subscription percentages or with each other. Missing amounts and limits are unknown, not zero.

- XFX: reads local `session.observe/v1` records through the XFX CLI (`xfx observe`) and the shared [session reader](../session/README.md), aggregating each session with [`tools/xfx-telemetry`](../xfx-telemetry/README.md). Reports session count, request count by purpose and status, and known/unknown token totals. Every recorded request is counted once: `primary`, `auxiliary`, `compaction`, `aborted` and `interrupted` rows are all included, aborted and interrupted turns stay in accounting, and rows without a `request_id` are counted individually. A non-null `request_id` seen again across sessions (for example a resumed or forked view) is collapsed only when the whole canonical telemetry row matches and refused when any field differs. Null token counts stay unknown and are reported as an unknown-row count next to the known sum, or as `unknown (N)` when no row reported the field, never as zero; `-` means no request reported the field. Only counts and token totals are printed: prompts, tool arguments/results and credentials are never printed. A host with no XFX session store yet reports zero sessions; a missing or malformed store elsewhere still fails explicitly. This is token accounting from recorded session rows, not subscription quota, API billing or currency cost; it is never summed with the XFX subscription plan-limit report or with the gateway API billing rows.
- XFX subscription: reads trusted-side Sign in with ChatGPT plan limits through `xfx subscription status --json` (read-only, offline, bounded, no prompt; never read from worker scope or credentials) under the [XFX X6 subscription contract](../../docs/verification/xfx-x6-subscription-usr-2026-12-26.md). Prints only safe summary fields: configured yes/no, plan usage yes/no, entitlement cached (fresh or expired) or uncached, limits known/unknown, and the last typed plan-limit event code and kind when recorded. Account identity, host id, scopes, tokens and entitlement internals are never printed. Missing limits stay unknown, never zero and never converted to currency; the report is distinct from API credit/spend rows and XFX session token accounting and is never summed with either.

Test with `sh dotfiles/xsh-test.sh usage`.
