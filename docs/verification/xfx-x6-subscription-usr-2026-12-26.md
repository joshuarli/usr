# XFX X6 ChatGPT subscription: usr consumer contract (2026-12-26)

**Status.** Lane A3 consumer contract and offline telemetry consumer for the
[usr XFX + XD adoption campaign](../roadmap.md#campaign-xfx--xd-adoption-and-harness-retirement).
usr base is `34015beb`; the telemetry producer interface is XFX's
`session.observe/v1`. XFX main `8639817` already emits per-request usage rows
(`request_id`, `purpose`, uncached `input_tokens`, `prompt_tokens`, token and
cache counters, `cache_epoch`, configured and observed `model`/`effort`,
`unknown`); XFX X6 Sign in with ChatGPT is a separate new provider profile, not
part of the frozen FX-parity denominator, and is not implemented at `8639817`. This pass adds this
contract, the [xfx-telemetry](../../tools/xfx-telemetry/README.md) consumer and
its fixtures/tests. It edits no policy, route, generated configuration, sync
installer, session, usage or audit tool, and it makes no live sign-in, account
access or inference request.

**Status update (wave 3, 2026-12-26).** usr policy now carries the
off-by-default `xfx-subscription` switch, typed `gateway`/`openrouter`/
`subscription` XFX providers and routes, one pinned subscription model and
effort with `XfxSubscriptionBudgets`, and the generated
`dotfiles/base/.fx/profiles/subscription/settings.json` (broker auth, loopback
placeholder, `max_agent_steps`). Policy, generation and fixture evidence live
in [tools/policy/README.md](../../tools/policy/README.md) and the policy tests;
the pinned subscription model id is provisional pending the parked G2
entitlement discovery, and the gates, negative controls and live checks below
are unchanged.

**Authority.** The campaign section of [the roadmap](../roadmap.md) (A3), the
[frozen corpus](../xfx-xd-retirement-corpus.json) items CG-01..CG-13, PI-25,
CX-05 and OB-04, the [XFX X6 owner
direction](https://github.com/laputa-systems/xfx/blob/main/docs/roadmap.md#x6--chatgpt-subscription-provider-and-codex-retirement-qualification-owner-direction),
and the public Sign in with ChatGPT authority the XFX direction names:
[OSS/local-hosted flow](https://developers.openai.com/siwc/token-sharing-open-source),
[models and inference](https://developers.openai.com/siwc/token-sharing-open-source/models-and-inference),
and [preview limitations](https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations).
The producer observation contract consumed below is XFX's
[session observation v1](https://github.com/laputa-systems/xfx/blob/main/docs/session-observation.md).

## 1. Fixed boundaries

- usr typed policy remains the authority over provider, model, effort, budgets,
  admission, fallback and receipts. XFX X6 is an execution provider selected
  explicitly by that policy; XFX owns protocol projection, credentials on its
  trusted side, request receipts and cache epochs.
- The subscription route is opt-in and off by default. Default routes,
  harness switches and pins stay unchanged until the principal approves them
  (G6). Rollout stays reversible per host.
- Subscription plan limits and quota are not API billing, API credits or token
  prices. Missing usage, entitlement or limits are unknown, never zero and
  never an inference of unlimited allowance or catalog parity.
- No legacy Codex login token reuse, private ChatGPT backend, vendor
  impersonation, browser automation, Codex app-server dependency, API-key
  billing fallback or implicit account/model/effort switch.
- No new scheduler, daemon, agent loop or policy clone in usr. Any credential
  broker/transport boundary is minimal and coordinated with usr; it authenticates
  transport only.

## 2. usr policy authority: opt-in route, pin and config shape

XFX X6 must be an ordinary typed-policy route whose configuration is generated,
never hand-edited:

- **Opt-in switch.** A subscription-provider switch (in `harnesses.json` and
  generated policy projections, alongside the existing harness switches) is off
  by default. With it off, sync installs no X6 configuration, no route resolves
  to the subscription provider and nothing can spend. Turning it off again and
  regenerating returns the host to the prior routes.
- **Route entry.** A tier route names executor `xfx`, the subscription provider
  identity, one exact model id from entitlement discovery, one exact effort and
  explicit bounds. The model is a single verified id, never a default, alias,
  wildcard or array. Unlisted models, efforts, accounts or workspaces are
  refused before any request is sent. A route is admitted only after owner
  approval and the G2 live check.
- **Budgets.** usr policy owns local step, wall/deadline, tool-call, output
  (including reasoning), attempt and continuation bounds. The subscription
  route has no API-key spend cap to rely on, so local budgets bound work and
  plan-limit/quota events stop admission. No fallback to an API-key-billed
  route; fallback to another explicitly configured route follows policy order
  only, and never switches account or model implicitly.
- **Generated configuration.** The policy projection generates the XFX profile
  settings and launcher configuration: provider route, documented public
  endpoint, keyless worker mode, trusted-side credential state location
  (outside worker scope), session state home (`~/.local/state/xfx`) and no
  token material. `make generate` and the generated-file check must reproduce
  it; a hand-edited projection is refused as with other routes.
- **Receipts.** Admission and resume receipts pin the admitted model, effort
  and authorized account/workspace identity along with the XFX version and
  route. Entitlement is rechecked before use; a revoked, expired, unknown or
  mismatched account/model/workspace stops rather than switching. Ambiguous
  completion is not retried blindly.
- **Default unchanged.** Until G6 approval, the shipped default remains FX for
  scout/mechanic/worker with Pi fallback and Codex enabled as recorded in the
  corpus.

The exact policy entries, generated files and tests are listed in
[Section 10](#10-follow-ups-once-xfx-x6-lands-not-implemented-here); none are
changed in this pass.

## 3. Trusted credential lifecycle and keyless worker transport

**Trusted side owns credentials.** XFX implements the documented SIWC OAuth
flow natively: browser consent opened by the user (never automated), dynamic
client registration/reuse, loopback callback, PKCE/state/nonce validation, ID
token issuer/audience/signature and scope validation against discovery,
account/workspace-bound profile, stable opaque per-host identifier, and
supported secure self-hosted enrollment if used. Credential acquisition is
outside worker scope.

**Private state.** Access/refresh tokens and ID material live only in private
trusted-side state (private directory, mode 0600 files, atomic replace,
refusing symlinked or group/other-writable files). Refresh is serialized,
rotation persisted before use, logout/revocation clears state, and expiry and
entitlement metadata have bounded refresh. A malformed, expired or revoked
credential fails closed with a typed provider failure.

**Keyless worker boundary.** usr's worker boundary requires:

- No access token, refresh token, ID token, authorization header or API key in
  a worker's environment, arguments, workspace files, transcripts, session
  records, XD task/effect stores, receipts, telemetry, logs, status/doctor/CLI
  output (including `xfx observe --json` and error text) or tool scope (shell,
  MCP servers, Code Mode cells or child processes).
- The trusted component obtains and attaches credentials outside the tool
  scope. If a local broker or authenticated transport is used between usr and
  XFX, it is loopback-only, authenticates each request, never returns token
  material to the worker, holds no durable conversation history, and adds no
  scheduler or agent loop. The interface is settled with usr before X6 lands.
- Provider failures (401/403, expiry, revocation, plan limit, declined
  consent) surface as typed stops. Workers stop on them; they do not retry
  ambiguous submitted inference or tools, and do not fall back to an API key.
- Account/workspace selection happens on the trusted side and is recorded by
  identity, not by token, in admission and resume receipts.

**Required negative fixtures and review (with XFX).** A keyless worker run
whose environment and files contain no token while a provider fixture serves
inference; token rotation/refresh/expiry/revocation/logout cases; mutated
account/workspace mismatch; scans of worker env, workspace, transcripts, XD
store and `observe` output for canary token material; a present legacy Codex
login file that is ignored and never copied. This contract and its
closing set — these fixtures plus the implementation and independent review
once XFX X6 lands — close CG-03 and CG-10; neither is claimed closed by this
pass alone.

## 4. Per-request cache and usage telemetry usr consumes

Producer command: `xfx observe --json` emitting `session.observe/v1`. usr reads
only structured records, never a parallel transcript parser. XFX's X6 direction
requires one receipt per actual model request; XFX main `8639817` already
populates per-request `usage` rows for its current providers, and the X6 route
must do the same; an aggregate-only emitter stays honest by reporting one row
with `request_id: null` and the absent fields listed in `unknown`.

**Session and lineage identity** (from `session`):

| Field | usr use |
| --- | --- |
| `id` | Stable 32-hex session id; identical across migration and resume; dedupe key with `request_id` |
| `provenance` | `xfx` or `legacy` source store; never conflated |
| `workspace.cwd` | Resolved workspace for audit grouping |
| `lineage.parent_id`, `lineage.relation`, `lineage.resumed_from` | Subagent/compaction/resume identity; kept distinct from duplicate counting |

**Per-request `usage` row fields**:

| Field | usr requirement |
| --- | --- |
| `request_id` | Opaque unique id per actual model request, stable across retries of that attempt; `null` only when unrecorded, then listed in `unknown` |
| `model`, `effort` | Configured request model and effort; nullable when unrecorded |
| `model_observed`, `effort_observed` | Model and effort actually returned or reported by the provider; `null` when absent and listed in `unknown`; a mismatch with the configured model is refused by the producer |
| `purpose` | One of `primary`, `auxiliary`, `compaction`, `aborted`, `interrupted` |
| `turn_id` | Turn identity within the session, or `null` |
| `timestamp` | Recorded time when available, else `null` |
| `input_tokens` | Returned uncategorized/uncached input tokens (see normalization below) |
| `prompt_tokens` | Returned provider prompt total (cached + uncached), emitted separately so the cache denominator is checkable; `null` when unreported |
| `output_tokens` | Returned output tokens |
| `reasoning_tokens` | Returned reasoning tokens, separate from output; not added again |
| `cache_read_tokens` | Returned input tokens served from provider cache |
| `cache_write_tokens` | Returned input tokens written to provider cache |
| `cache_epoch` | Opaque epoch label when recorded; `null` otherwise; new epoch on intentional compaction, config or model change |
| `status` | `completed`, `aborted`, `interrupted` or `failed` |
| `unknown` | Names of fields the provider did not report (may include `request_id` and token fields) |

**Token normalization pinned by usr.** Counters are returned values recorded
separately; nothing is estimated from text. usr consumes `input_tokens` as
uncategorized/uncached new input, excluding `cache_read_tokens`; total returned
prompt tokens are reported separately as `prompt_tokens` and must equal
`input_tokens + cache_read_tokens` when all three are known (XFX `8639817`
enforces this and refuses a cache read larger than the prompt total).
`tools/xfx-telemetry` refuses a row whose known `prompt_tokens` disagrees with
`input_tokens + cache_read_tokens`. If a provider returns OpenAI-style inclusive
input with cached tokens as a subset (as the incumbent FX qualification found
for FX), the XFX producer subtracts the cache read before emitting
`session.observe/v1`. Reasoning stays separate from output and is never added
to it again. A token field is a non-negative integer or `null`; when `null` it
is listed in `unknown` and is never emitted or consumed as `0`. `cache_epoch`
being `null` means unrecorded, not "unchanged".

**No prompts or credentials.** Telemetry carries identity, counters and
statuses only: no prompt text, tool arguments/results, account credentials or
tokens. `entries` and `tool_calls` stay bounded outside telemetry. The
consumer in `tools/xfx-telemetry` reads only `session` identity fields and
`usage` rows, and its golden-document test asserts that entry and tool-call
text never appears in its output.

## 5. Aggregation and audit rules

`tools/xfx-telemetry` implements rules 1-5 and the per-session lineage reporting
of rule 7 for one `session.observe/v1` document; rule 6 (subscription limits vs
API billing) and the cross-session `(session.id, request_id)` aggregation of
rule 7 govern the future `usage`, `stats`, `session-inspect` cost and
`audit-jstack` consumers once they ingest request rows.

1. **Count each actual request once by `request_id`.** Exact duplicate rows are
   collapsed and reported; differing rows with the same `request_id` are refused
   (exit 2) rather than choosing one. Rows without `request_id` cannot be
   deduplicated: each is counted and reported as unknown identity. Retries that
   issued a distinct request are separate actual requests counted once each;
   aggregate turn totals are never added on top of request rows.
2. **Spend includes all actual work.** Session totals include every request
   regardless of purpose or status: `primary`, `auxiliary`, `compaction`,
   `aborted`, `interrupted` and `failed`. `by_purpose` separates the five
   purpose values; aborted and interrupted usage still counts in spend.
3. **Unknown never becomes zero.** Each token category is reported as
   `known_sum` over rows that reported it plus `unknown_rows`; `known_sum` is
   `null` when no row reported it. Known zeros stay `0`. Ratios exclude rows
   with unknown inputs and report how many were excluded.
4. **Token-weighted cache reuse.**

   ```
   cache_reuse = sum(cache_read_tokens) / sum(input_tokens + cache_read_tokens)
   ```

   over requests where both fields are known. It is token-weighted, never an
   average of per-request percentages. `cache_write_tokens` is reported
   separately and is not reuse, so it is not in this denominator.
5. **Eligible unchanged prefix reuse.** Only conversation requests
   (`primary`, `aborted`, `interrupted`) participate; `auxiliary` and
   `compaction` use separate prompts or change the epoch and stay out. Within
   each recorded non-null `cache_epoch`, in document order, the first eligible
   request is cold and later ones are warm. The metric is

   ```
   eligible_prefix_reuse =
       sum(cache_read_tokens) / sum(input_tokens + cache_read_tokens)
   ```

   over warm eligible requests with both fields known. Warm rows with an
   unknown field are counted and excluded; eligible rows without a recorded
   `cache_epoch` are counted separately, never assigned an inferred epoch.
   Epochs are listed in first-seen order; changes of epoch label count as
   boundaries. XFX records a new epoch for compaction, config or model changes
   and preserves stable session identity and unchanged prefix bytes across
   resume and XD recovery where semantics allow. usr never weakens policy or
   compaction and never sends extra inference to warm a cache.
6. **Subscription limits are distinct from API billing and quota.** usr
   `usage` and status report subscription plan limits, plan-limit/quota events
   and remaining allowance separately from API credit balances, API billing and
   API-key quota. For the subscription route there is no token-price-to-currency
   conversion and no invented spend cap; missing limits are unknown. Quota or
   plan-limit stops are recorded as typed events and never trigger an API-key
   or implicit account/model fallback.
7. **Session and lineage aggregation.** Cross-session aggregation keys by
   `(session.id, request_id)`, so a session observed from both a migrated copy
   and its source is not counted twice. `lineage` keeps parent, compaction and
   resume identity; a resumed session's inherited prefix is not re-counted as a
   new request. Historical stores stay read-only evidence.

`tools/xfx-telemetry` reports these computations per session with fixtures
covering duplicate rows, unknown cache fields, all five purposes, multiple
cache epochs and a golden document with entries/tool calls. Its tests run
offline; no producer or live provider is needed.

## 6. Negative controls

| Control | Requirement and evidence |
| --- | --- |
| No legacy Codex login token reuse | The subscription provider authenticates only with its own SIWC OAuth state. It never reads, imports, refreshes or copies Codex auth files/token caches or Codex CLI credentials, including when they exist on the host. Fixture with a present legacy token never sends or exports it. |
| No private backend or impersonation | Only documented public endpoints are used: authenticated model discovery at `/v1/models` and direct Responses at `/v1/responses` (`store=false`, `stream=true`, full HTTP input history, no `previous_response_id`). No private ChatGPT/ChatGPT backend path, vendor impersonation or Codex app-server dependency. |
| No browser automation | Browser consent is opened for the user to complete; no automated browser login, credential scraping or token minting. |
| No API-key billing fallback | No OpenAI API-key environment/vault fallback, no implicit key scope, no mixed billing. A missing, expired or revoked subscription credential stops with a typed failure. No implicit account/model/effort switch. |
| No unexpected hosted tools or fields | Only preview-supported fields and tools are sent. Unsupported hosted tools, server-side history fields, generic API cache options/retention/keys/TTL/pricing and unsupported preview fields are refused explicitly. Local XFX tools, MCP and Code Mode stay behind the existing permission gate and usr policy. |
| No secrets or prompts in telemetry | Tokens never appear in worker env/files, transcripts, XD stores, telemetry, CLI output or tool scope; telemetry has no prompts, tool arguments/results or credentials. Canary-token and marker scans cover worker env, files, observe JSON and CLI text. |
| No silent default change | Off-by-default opt-in, generated configuration reproducible, default routes unchanged without G6 approval, reversible per host. |

These are confirmed by XFX/usr fixtures and independent review (CG-10) before
X6 can be admitted; this pass records the requirements and adds the usr-side
no-leak fixture for the telemetry consumer only.

## 7. Live-check plan for G2 (parked)

**Current state: parked.** Nothing runs live in this pass: no sign-in, no
account access, no credentials read, no model request and no spend. G2 stays
open until the principal consents and XFX X6 exists. Blockers: principal
consent to plan sharing and live tests, a designated subscription account and
workspace with credentials held on the trusted side, an explicit bounded budget,
and XFX X6 implementation with offline protocol/auth fixtures and entitlement
discovery.

**Consent and conditions.** The owner explicitly consents for a named account
and workspace before any sign-in or request, including plan sharing required by
SIWC. Use a scratch home/profile, disposable workspace and synthetic prompts
only (no repository content). Never reuse an existing Codex login token or copy
credentials into evidence. Capture dated protocol snapshots and pin offline
fixtures before implementation, as XFX X6 requires.

**Entitlement discovery (no inference).** After consented sign-in, call the
documented authenticated model discovery endpoint and record the returned model
ids and any advertised effort/limit metadata, account/workspace identity
class, and stable per-host identifier. Do not assume catalog parity with Codex
or with API models; a model or effort absent from discovery stays unadmitted.
Discovery and sign-in themselves must not submit a model prompt.

**Bounded live checks (separate approval after discovery).** For one discovered
model/effort under an explicit owner-set bound (request count, output token
limit, wall time; start with one short synthetic turn):

1. Run one bounded turn and verify terminal `response.completed`, requested
   and observed model/effort, no unexpected hosted tools/fields, and returned
   usage. Record actual token counters (input, cached input, cache write,
   output, reasoning) or explicit unknowns; no cost conversion.
2. Run at most one continuation/tool or cancellation case if included in the
   approved budget, verifying local permission gate, truthful terminal state
   and aborted work still counted.
3. If a plan limit, quota, revocation or expiry is encountered, record the
   typed event and stop immediately; do not retry ambiguous inference and do not
   fall back to an API key.
4. Run `tools/xfx-telemetry` over the observed session document to audit
   per-request rows, totals, unknowns, duplicate refusal and reuse ratios. Keep
   only redacted aggregate evidence in the repo; no tokens, account identifiers
   or raw provider payloads.

**Acceptance for CG-02/G2.** Consent recorded; entitlement, model/effort,
successful turn and any limit event recorded within the bound; no API-key
fallback; no unauthorized spend or account access; offline fixtures pinned.
Until then CG-02 and G2 remain parked.

## 8. Cache hillclimb methodology against incumbent Codex subscription

**Gate and target.** Run only after 100% admitted functional correctness across
the complete product and adoption surface, including the retirement corpus.
Cache telemetry and deterministic prefix correctness are functional
correctness and are required now; actual tuning and the hillclimb wait. The
target of at least 90% reuse of the eligible unchanged prefix on long warm
append-only turns is aspirational, measured, not guaranteed and not a
correctness gate. No performance gate blocks functional qualification (G8).

**Matched design.** Compare the exact installed incumbent Codex subscription
harness with XFX X6 under the same owner-approved account, entitled model id
and effort, task/workspace fixture, tool surface and token/step/time budgets.
Use only synthetic or approved public tasks and disposable workspaces. Run
isolated cohorts with separate profiles, state and session stores so cache
state, sessions and affinity are not shared; delete or never conflate oracle
warm state between arms. Alternate arm order across pairs and predeclare the
schedule. Report cold (fresh profile/process/store) and warm separately.

**Scenarios.** Cold first request; warm append-only continuation; long
multi-tool sequences; compaction (an intentional new cache epoch); idle
intervals; same-host process restart; XD durable resume; separately approved
multi-host transitions. Do not mistake carryover from the oracle or a previous
arm for a candidate win.

**Metrics per actual request and per session.** From `session.observe/v1`
request rows (both arms normalized to the same token definitions, never
summing aggregates with rows): uncached input, cached input, cache write,
output, reasoning, model calls, request/session/turn/lineage identity, status
and purpose; token-weighted cached/input ratio and eligible unchanged-prefix
reuse with the formulas above; per-request miss reasons where evidenced
(epoch change from compaction/config/model, cold start, unknown); time to first
token, completed-task wall time, accepted-task quality checks and plan-limit
or quota events. Unknown remains unknown and excluded with counts. Include
auxiliary, compaction, aborted and interrupted spend in totals while reporting
them separately. Explain material misses; do not infer savings from averages
or percentages.

**Recording.** The owner-budgeted run produces its own evidence document and
aggregates when approved; this contract records the method and no measurement.

## 9. Corpus mapping

| Item | Where usr satisfies or will satisfy it |
| --- | --- |
| CG-01 | Section 2 fixes opt-in route, pins, budgets, generated configuration, receipts and unchanged defaults. Landed in wave 3: the off-by-default `xfx-subscription` switch, typed subscription pin/budgets, generated profile and policy tests. |
| CG-02 | Section 7 is the G2 live-check plan: consent, entitlement discovery, bounded checks, stop on limit; parked pending owner credentials/budget and XFX X6. |
| CG-03 | Section 3 documents the trusted credential lifecycle and keyless worker transport boundary; the usr broker-launch, key-unlink and keyless-transport fixtures landed in wave 3 (producer XFX owns credential storage and refresh). |
| CG-04 | `tools/xfx-telemetry` consumes per-request rows, separates all five purposes, deduplicates by `request_id`, keeps unknowns explicit and never reads prompts/credentials; tests cover the mixed and golden fixtures. Producer per-request emission landed at XFX `8639817` (the X6 route itself is not implemented yet); folding the report into usage/stats/audit-jstack follows Section 10. |
| CG-05 | `tools/xfx-telemetry` computes token-weighted cache reuse and eligible unchanged-prefix reuse per session with epoch boundaries, warm/cold counts and unknown exclusions; fixtures cover warm append-only, compaction epoch change and unknown cache usage. Restart/XD-resume fixtures and cross-session audit come with CG-11 and the usage/session integration. |
| CG-06 | Section 8 defines the matched incumbent comparison, isolation, alternating order, scenarios, metrics and gate. No live run; parked after full correctness. |
| CG-07 | X6 provider parity for interactive and bridge workflows is XFX-owned and verified through usr admission/worker receipts; policy/worker follow-ups are in Section 10. Not satisfied in this pass. |
| CG-08 | Section 5 fixes subscription limits/quota as distinct from API billing and credit, with unknown limits never zero and no prompt. `tools/usage` provider read is a follow-up once X6 exposes trusted-side limits. |
| CG-09 | Sections 2 and 3 pin model/effort/account identity, entitlement recheck, revocation/expiry stops and no blind retry. Admission/resume `subscription` receipt fields and fixtures landed in wave 3. |
| CG-10 | Section 6 lists the negative controls; `tools/xfx-telemetry` tests assert no entry, tool-call or marker text leaks. XFX/usr negative fixtures and independent review land with X6. |
| CG-11 | Section 5 keys aggregation by stable `(session.id, request_id)` and keeps lineage, epochs and unknown handling for XD recovery. `tools/xfx-telemetry` reads lineage and epochs; deterministic prefix/XD resume evidence is owned by XFX/XD and adds fixtures when implemented. |
| CG-12 | `tools/xfx-telemetry --json` is the ingestible per-session report with known/unknown sums, dedupe and refusals; stats/audit-jstack reference and ingestion remain follow-ups. |
| CG-13 | No Claude Code reader, launcher, hook, MCP or native coordination changes in this pass; Claude Code stays native and unaffected. Re-run its fixtures at each X6 landing. |
| PI-25 | Sections 5 and 6 keep subscription plan limits/quota events separate from API-key routes and never treat unknown as zero; `tools/xfx-telemetry` tests the unknown/known distinction, `tools/usage` reports `xfx-subscription` limits separately (wave 2) and the policy route projection landed in wave 3. |
| CX-05 | Out of scope of the subscription pass and unchanged: the direct API-credit `codex-api` capability is not replaced by X6 (X6 forbids API-key fallback). It remains until XFX provides an equivalent launcher under the same contract or the principal approves retiring it. |
| OB-04 | `tools/xfx-telemetry` produces per-request rows and session totals separating primary, auxiliary, compaction, aborted and interrupted requests with input, output, reasoning, cache read/write and observed model/effort, keeping missing fields unknown. Producer per-request usage landed at XFX `8639817`; the X6 route itself is not implemented yet. |

## 10. Follow-ups once XFX X6 lands (not implemented here)

- **Policy and generated configuration:** add the off-by-default subscription
  switch and typed route/model/effort/budget entries in
  [tools/policy/policy_data.xsh](../../tools/policy/policy_data.xsh), extend
  the generator in [tools/policy/generate_core.xsh](../../tools/policy/generate_core.xsh)
  and regenerate [tools/policy/policy.generated.json](../../tools/policy/policy.generated.json)
  and the sync-generated settings alongside
  [tools/sync/fx-settings.json](../../tools/sync/fx-settings.json) and
  [tools/sync/harnesses.xsh](../../tools/sync/harnesses.xsh); add the switch to
  [harnesses.json](../../harnesses.json); run `make generate` and the generated
  check and policy tests. Keep defaults unchanged without G6 approval.
- **Credential/transport boundary:** wire the coordinated trusted broker/keyless
  worker path in the XFX launcher and bridge admission, with token-exclusion and
  redaction fixtures in [tools/subagent-bridge](../../tools/subagent-bridge/README.md)
  and sync installer/doctor checks, without adding a scheduler or agent loop.
- **Admission/resume receipts:** extend [tools/subagent-bridge](../../tools/subagent-bridge/README.md)
  receipts and session records to pin observed model/effort/account and
  entitlement recheck outcomes, plus revocation/expiry/limit/ambiguous-completion
  fixtures (CG-07, CG-09).
- **Usage and limits:** add the XFX subscription provider/limits read to
  [tools/usage/src/usage.xsh](../../tools/usage/src/usage.xsh) and its README
  once X6 exposes trusted-side plan limits without submitting a prompt; keep
  plan limits distinct from API billing and explicit unknowns (CG-08, PI-25).
- **Session and usage integration:** A1 owns the XFX reader through
  `session.observe/v1`; fold the `tools/xfx-telemetry` fields/report into
  [tools/session/cost.xsh](../../tools/session/cost.xsh) or reference it from
  usage/session cost and
  [tools/session/README.md](../../tools/session/README.md) rather than adding a
  second parser; register `sh tools/xfx-telemetry/tests/test.sh` in
  [tools/checks/check_registry.xsh](../../tools/checks/check_registry.xsh) and
  regenerate [docs/development.md](../development.md) when the registry owner
  accepts it.
- **Audit-jstack:** update the XFX/XD bullet in
  [dotfiles/base/.agents/skills/audit-jstack/references/sessions.md](../../dotfiles/base/.agents/skills/audit-jstack/references/sessions.md)
  to consume X6 request receipts through `session.observe/v1` and
  `tools/xfx-telemetry`, keeping subscription limits/quotas separate from API
  billing and preserving no-double-count rules.
- **Live check and hillclimb:** after owner consent and X6 implementation,
  execute the G2 bounded checks (Section 7) and record the evidence; only after
  whole-surface functional correctness, run the owner-budgeted matched
  comparison (Section 8) and record its report separately.

## Verification of this pass

```sh
TMPDIR="$PWD/.work/tmp" sh tools/xfx-telemetry/tests/test.sh
TMPDIR="$PWD/.work/tmp" sh dotfiles/base/.local/bin/mdtool links docs/verification/xfx-x6-subscription-usr-2026-12-26.md
TMPDIR="$PWD/.work/tmp" sh dotfiles/base/.local/bin/mdtool refs docs/verification/xfx-x6-subscription-usr-2026-12-26.md
sh sync check --changed
```

No live command, sign-in, credential read or model request was run. XFX X6 was
not implemented or modified; only XFX's existing `session.observe/v1` contract at
`8639817` is consumed.
