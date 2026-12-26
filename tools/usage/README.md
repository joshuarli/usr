# usage

Read subscription quota usage from Claude Code, Codex, Muse Code, OpenCode Go, and Antigravity, plus the DeepSeek API credit balance, OpenRouter key spend and Vercel AI Gateway credits / Token Pass. These reads do not submit a model prompt. Installed on `PATH` as `usage` through a POSIX sh launcher in `dotfiles/base/.local/bin/usage` that runs `tools/usage/src/usage.xsh` on the pinned XSH runtime. The launcher sets `USAGE_LAUNCHER` and `USAGE_ROOT`; with several providers available the tool re-runs the launcher once per provider and prints each result as it finishes. `USAGE_RPC_TIMEOUT_SECONDS` (default 35) bounds the Codex and Muse JSON-RPC reads.

Plain `usage` prints the current Subagent Bridge tier route order from `tools/policy/policy.generated.json` before querying providers, and `usage routing` prints only that route view. Each line lists the ordered executor, provider/model and effort routes; a tier with no enabled route prints `disabled`. This read is offline and does not probe providers.

```sh
usage
usage codex
usage openrouter
usage vercel
usage routing
usage version
```
`usage --version` and `usage version` print `usage VERSION (source tree)`. On a terminal they add the maintainer footer once; redirected output is the single line. `-v` is not a version alias.

Gateway providers use the existing HTTPS client (curl), not an inference request or another CLI dependency. Both are discovered automatically by plain `usage` when credentials can be resolved in parallel provider workers; explicit provider invocations report missing credentials. Environment variables take precedence over already-accessible vault entries; usage does not unlock or modify the vault.

- OpenRouter: `OPENROUTER_API_KEY` (environment or vault). Reports the current key's daily, weekly, monthly and lifetime spend, key cap, effective enforced budget, external BYOK spend when nonzero, and free-model daily counters when available. Account-wide credits are a separate best-effort lookup with the same key or optional environment-only `OPENROUTER_MANAGEMENT_API_KEY`; if denied, key usage still succeeds. A separate management credential may refer to a different account; the output identifies that source. UTC calendar periods are not rolling windows. See [OpenRouter limits](https://openrouter.ai/docs/api/reference/limits).
- Vercel AI Gateway: first nonempty environment variable among `VERCEL_TOKEN_PASS_API_KEY`, `AI_GATEWAY_API_KEY`, and `VERCEL_OIDC_TOKEN`, then the vault's `VERCEL_TOKEN_PASS_API_KEY` or `AI_GATEWAY_API_KEY`. Reports team credit balance and lifetime AI Gateway credits used, plus Token Pass remaining credit and reset and its five-hour window when returned. The dedicated Token Pass credential takes precedence to report the subscription team; an inactive window is distinct from a missing or exhausted monthly allowance. No paid custom reporting query is made. See [Vercel usage API](https://vercel.com/docs/ai-gateway/observability-and-spend/usage).

The two gateway reports are intentionally not summed with subscription percentages or with each other. Missing amounts are unknown, not zero.

XFX is not a `usage` provider yet. Under the [XFX + XD adoption campaign](../../docs/roadmap.md#campaign-xfx--xd-adoption-and-harness-retirement), the XFX Sign in with ChatGPT subscription route (X6) will report subscription limits and plan-limit events separately from API billing and quota, read by the trusted launcher side (never from worker scope or credentials), and per-request cache and usage telemetry from `session.observe/v1` is aggregated by [`tools/xfx-telemetry`](../xfx-telemetry/README.md). The usr consumer contract is [XFX X6 subscription](../../docs/verification/xfx-x6-subscription-usr-2026-12-26.md); policy, generated configuration and the `usage` provider read are follow-ups once X6 exposes trusted-side limits and plan-limit reporting.

Test with `sh dotfiles/xsh-test.sh usage`.
