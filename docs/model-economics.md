# Model economics and controlled routing evaluations

Policy companion to [agent-config-refresh](../.agents/skills/agent-config-refresh/SKILL.md) and `orchestrate`. Pricing research last performed **2026-11-20**; Codex policy aligned with the owner's Astra 6.3 selection **2026-12-11** (see [model baseline](model-profiles.md#astra-63-model-baseline)). Prices, promotions, model identities, and entitlements are time-sensitive; refresh official sources **on each invocation** before recommending changes. This file is a methodology and initial baseline, **not** a quota or API-entitlement proof. No model switch occurs merely because it appears here.

## Decision hierarchy

1. Hard model/data-use bans, user constraints and runtime/effort attestation.
2. Is the model actually selectable, authenticated, within its quota, and permissible for the repository's confidentiality?
3. End-to-end acceptance: reproducible result, bounded corrections, tool reliability, and wall time for a realistic slice.
4. **Subscriber marginal economics**: which existing quota bucket is depleted, renewal date, effective rate multipliers, remaining capacity and the risk of hitting limits.
5. Public per-token API pricing, as a secondary comparator or when actually using a metered API.

The subscription fee is already committed within the billing period. This does **not** make all further calls 'free': they consume model-specific or shared allowances and have a shadow cost when remaining headroom is scarce. Flat-rate, metered, Contributor-mode and promotional free lanes are different products. Never reduce them to one token-price leaderboard. Never purchase additional API credits or silently switch plans.

## Baseline: subscription and allowance ledger

| Route | Subscription/allowance observation | Marginal evaluation |
| --- | --- | --- |
| OpenCode Go | Subscription-backed with model-specific access and Contributor implications. Exact current caps and replenishment are **not verified here**. | Inspect signed-in account's current allowance and effective available model list; verify the current typed Pi policy and its effective runtime pins rather than relying on historical routing summaries. |
| Muse Code | Native default Ember 1.1; reasoning effort and Contributor mode are local settings. The introductory API promotion has expired; actual signed-in subscription allowance is **not verified here**. | ZDR applies only to OpenRouter routes. Compare subscription headroom and acceptance; Contributor mode allows Meta to use prompts, code and outputs for training. Do not substitute metered Meta API credentials. |
| Claude Code | Plan-governed model usage, native aliases and rate windows; exact user-specific quota **unknown**. | Opus remains the allowed frontier default; Fable is **prohibited**, notwithstanding its listing or historical pricing. |
| Codex | Signed-in account usage/rate windows (not assumed API billing); Astra 6.3 medium parent, Luna scout and mechanic, Sol 6.2 medium worker, Astra 6.3 medium expert and Astra 6.3 high god. | OpenAI's December 11 launch advertises 3× Astra usage on Plus, Pro and Business versus 6.2; actual account headroom is unverified. Standard API text rates remain $8/$40 per MTok input/output (long-context premium above 272K input); account-backed Codex is not API billing. |
| Google AI Ultra / Antigravity | Subscription-governed Neon/Helium native allocations; exact remaining entitlement **unknown**. | Never purchase API credits. Confirm actual concrete child model and effort: abstract `flash` and `pro` selectors do not guarantee exact pins. |
| Devin, FX / Vercel Gateway | Separate subscription, promotional or gateway-metered budgets; user-specific entitlement **unknown**. | Measure each separately and require approval before trying a newly paid route. FX Contributor models require a data-use guard. |

**Devin terms checked 2026-12-11:** The [current model documentation](https://docs.devin.ai/desktop/models) now lists SWE-2.1 as free without a stated end date on Pro, Max and Teams plans in Devin Desktop and CLI, excluding Ultrafast and cloud sessions. Trial-plan free use ended December 8; discounted trial pricing runs through January 30, 2027. Confirm the signed-in plan; this does not establish Pi SDK billing.

**Frontier candidates checked 2026-12-11 (no routing changes):** [Muse Ember 1.1](https://dev.meta.ai/resources/blog/build-with-muse-ember-1-1) launched December 7 with lower list rates ($0.07/$0.35 per MTok input/output) and a temporary free offer through December 15; evaluate as a mechanic/scout alternative, not a permanent free pin. [OpenCode Go](https://opencode.ai/docs/console/go/) now lists GLM-5.4, MiniMax M4 and Qwen4 Max with zero-day retention, alongside existing lower-tier options. GLM-5.4 and MiniMax M4 warrant a controlled expert/worker comparison on a subscribed route; verify exact pins, allowance debits and acceptance before promotion. Claude Opus/Sonnet/Haiku 5.5 and Gemini 4 Neon/Hydrogen remain current allowed allocations; no replacement is established. Keep all bans, disabled harness switches and Contributor safeguards unchanged.

**Claude 5.6 baseline (owner decision 2026-12-21):** [Opus 5.6](https://platform.claude.com/docs/en/models/opus-5-6/overview) and [Sonnet 5.6](https://platform.claude.com/docs/en/models/sonnet-5-6/overview) standard API prices per MTok are $4/$20 and $2/$10 input/output, respectively; cache reads $0.20/$0.10, 5-minute writes $5/$2.50, 1-hour writes $8/$4. The native subscription allocation and API launcher defaults are described in [model profiles](model-profiles.md#claude-56-model-baseline). The [launch evidence](https://www.anthropic.com/claude-opus-5-6-and-sonnet-5-6) and [playbook](https://claude.dev/blog/getting-the-most-out-of-opus-5-6/) motivate medium Opus and low Sonnet for bounded mechanical tasks. Compare accepted fixes per allowance debit and wall time on matched real tasks before further changes; record failures, review overhead and effective effort. The launch offers temporary double usage on eligible accounts through January 3, 2027; do not treat that as steady-state allowance. No paid benchmark or authenticated entitlement check was performed. Verify retention terms before using sensitive inputs; no new Gateway/OpenRouter route or relaxation of the Fable ban is authorized.

**DeepSeek Flash baseline (owner decision 2026-12-14):** Adopt [DeepSeek-V4.1-Flash-1214](https://huggingface.co/deepseek-ai/DeepSeek-V4.1-Flash-1214) in every existing DeepSeek Flash role, without changing providers, effort, tiers, or subscription terms. The [official API](https://api-docs.deepseek.com/) now serves 1214 under `deepseek-flash` (including the Claude Code launcher); [OpenCode Go's catalog](https://models.opencode.ai/providers/opencode-go/) maps `deepseek-v4.1-flash` to 1214, so native Pi and OpenCode, their defaults, and dormant bridge Go routes retain their existing wire IDs. Do not append `-1214` to those aliases. Do not silently dispatch to an older checkpoint or switch to metered OpenRouter/Vercel (where the explicit ID is `deepseek/deepseek-v4.1-flash-1214`). The separate optional Zen free alias is not an active pin; verify its checkpoint and supported effort before considering it. Existing historical benchmark receipts retain their original model names. Public catalog evidence is not authenticated runtime attestation. The [release notes](https://api-docs.deepseek.com/news/news261214/) report improved long-horizon coding and parallel tool calls at unchanged official pricing; measure accepted work and wall time on the existing routes before changing tier allocations.

**Allocation decision (2026-12-16; ordinary software development):** The [roadmap](roadmap.md#campaign-openrouter-zdr-and-free-first-subagents) supersedes the December 14 no-tier-change decision for future qualified pins. Prefer Ember 1.1 low/medium below worker, DeepSeek 1214 high for worker and max for expert, and approved frontier models for coordination or exceptional expert escalation. Native-only harnesses keep supported pins until qualification; this is not an activation receipt. No new paid route or change to OpenRouter ZDR policy is authorized by this comparison.

| Official API rate (USD/MTok, 2026-12-16) | Ember 1.1 | DeepSeek 1214 off-peak | DeepSeek 1214 peak |
| --- | ---: | ---: | ---: |
| Cached input | 0.002 | 0.003 | 0.006 |
| Uncached input | 0.07 | 0.15 | 0.30 |
| Output | 0.35 | 0.60 | 1.20 |

Sources: [Meta developer announcement](https://dev.meta.ai/resources/blog/build-with-muse-ember-1-1), [DeepSeek](https://api-docs.deepseek.com/quick_start/pricing/). Meta advertised introductory free pricing through December 15, 2026; independent included allowances are separate and require verification. DeepSeek direct API peak windows are 01:00–04:00 and 06:00–10:00 UTC on weekdays except Chinese public holidays; all other times are off-peak. These are direct API rates, not OpenRouter quotes or subscriber allowance debits. DeepSeek High versus Ember Max is a hypothesis: compare cost per accepted change, including reasoning tokens, retries, wall time and subscriber debits on matched tasks. DeepSeek's 1.71× off-peak output price is not a 1.71× per-task cost. Use the existing measurement protocol below; include failed attempts and count reasoning tokens only once if already included in reported completion usage.

**Multiplier meaning:** $100 model-specific monthly credit / $10 GOAT monthly subscription = 10× *nominal credit face value relative to subscription fee*, **not** a 10× token discount. Credit exhaustion, rate multipliers, peak windows, overage settings and plan-wide caps may change the real work capacity. A model that burns $1 of its $15 bucket may be a worse default than one that burns $2 of a mostly untouched $100 bucket, depending on accepted-work throughput and renewal horizons.

## Measurement and accounting protocol

For each approved trial, record: date/time/timezone, repository/commit, task ID/acceptance proof, harness/provider, requested and *observed* concrete model, requested and *observed* effort, account plan, subscriber bucket, credit headroom before/after (if exposed), estimated API-equivalent input/output/cache billing, peak/off-peak window, retries, total turns, accepted/rejected, independent checks and wall-clock time. Record quota observations privately, not in tracked files. Never log credentials, prompts or private code in reports.

Calculate per route and task class:

- **Accepted slices / consumed allowance credit**, when credit debit can be measured.
- **Accepted slices / active wall-hour**, including review and retry.
- **Marginal headroom required until renewal**, incorporating other scheduled work and shared limits.
- **Paid overage dollars / accepted slice**, only when actual metered billing is enabled and known; otherwise mark unknown or disallowed.
- **Failure and escalation rate**, including refusals, reasoning-effort clamping and identity mismatches.

Avoid naive multiplication of API cost by the nominal plan multiplier. When a provider has free messages, rate limits rather than token credits, report requests, cooldown and acceptance per request. Treat cache-read discounts, variable provider billing, long context, and model-specific price bands separately. An unavailable model or unobservable effective effort is not an eval success.

Use `model-attest < receipt.json` after obtaining a **real** runtime receipt from an authenticated host; this is an offline field validator, not a probe. Banned families must fail closed. A repo may track `.agents/no-contributor` or set `USR_CONTRIBUTOR_MODE=deny` to suppress Contributor-backed Pi and FX worker routes. Other native clients must be controlled separately.

## Lightweight review summary

Reuse existing normalized usage records and independent acceptance evidence; no new billing daemon, scheduler or mandatory per-agent paperwork. For a completed batch of ordinary coding tasks, summarize accepted/attempted assignments by tier, wall time, retries, known tokens, reported metered charges separately from estimated API-equivalent costs, and the count and stated reasons for frontier escalations. Leave unreported costs, subscription debits and acceptance unknown rather than treating them as zero or inferring acceptance from completion. Count each attempt once, excluding nested totals already included in parent totals. Compare against direct interactive work where appropriate. Use this evidence before changing defaults.

## Controlled next shootout (opt-in, no automatic promotion)

1. **Mechanic:** existing Muse Ember/Contributor Spark lanes, matching edit scope and tool set. Only run on shareable code for Contributor routes.
2. **Worker:** compare the provisional DeepSeek 1214 High preference directly against Ember 1.1 Max on matched tasks before considering other models. Use only qualified existing or owner-approved routes. Record model-specific subscriber debits, not just provider token list prices.
3. **Expert:** qualify DeepSeek 1214 Max first on difficult representative ordinary coding tasks. Existing native expert pins are the pre-cutover baseline, not the desired routine allocation. Compare with approved frontier models only when necessary and separately account for exceptional escalation. Preserve existing model bans and provider gates.
4. Use at least three independently accepted tasks per category drawn from Rust systems work, TypeScript services and Python tooling, with the same initial revision, exact acceptance gates, model effort, and independent review. Repeat where stochasticity materially affects ranking; cap cost and attempts *before* starting.
5. Promote only if improved **accepted output per scarce subscription allowance** and reliability are demonstrated on representative tasks. Otherwise preserve the known-good defaults. Require a fresh explicit user approval for a route change.

## Primary sources to refresh

- https://opencode.ai/docs/ and https://opencode.ai/changelog
- https://dev.meta.ai/docs/muse-code/configuration and https://dev.meta.ai/docs/muse-code/changelog
- https://code.claude.com/docs/en/ and https://docs.anthropic.com/en/docs/about-claude/pricing
- https://learn.chatgpt.com/docs/models and https://developers.openai.com/api/docs/models
- https://antigravity.google/docs/ and https://deepmind.google/models/model-cards/
- https://docs.devin.ai/ and https://vercel.com/docs/ai-gateway

The authenticated current plan and model catalog outrank unsourced secondary price comparisons. Every audit must state its timestamp, stale/unknown fields and the exact proposed change. **Research and recommendations are read-only by default; apply only an explicitly approved scope.**
