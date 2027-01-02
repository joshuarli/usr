# Direct OpenAI API-credit XFX route qualification

Offline scripted-loopback-gateway qualification for the usr side of the
XFX-native direct OpenAI API-credit route (retirement ledger rows PI-13 and
PI-14): the generated `openai` profile, the `xfx-codex-api` and
`xfx-codex-api-interactive` launchers, the typed policy allowlist and the
request-shape fixture the XFX producer binds to.

The request-shape fixture is
[`fixtures/request-shape.json`](fixtures/request-shape.json). It records the
admitted provider connection (`openai-responses`, `https://api.openai.com/v1`,
`auth: {type: "file", path}`), the model allowlist and efforts, the role pins,
the `subagent.routes` pin and the expected `POST /v1/responses` request:
`Authorization: Bearer <CODEX_API_KEY from the 0600 auth file>`,
`Content-Type: application/json`, `model`, `input`, `reasoning.effort`, only
`function`/`custom` tools, `service_tier` absent or `"default"`, no
gateway-only fields or headers, and no hosted tool types.

## What runs offline

- `direct-profile-and-fixture-contract` — the checked-in generated profile,
  `tools/policy/policy.generated.json`, `harnesses.json` route order and this
  fixture agree: the allowlist is `gpt-6-luna` (context 200000, low/medium/high),
  `gpt-6.2-sol` (258400, low/medium/high) and expert-only `gpt-6.3-astra`
  (258400, medium) with empty `reasoning_efforts` entries; the role pins are
  scout/mechanic Luna medium and worker/expert Sol medium (expert may select
  Astra at medium); the placeholder key path and settings hold no credential;
  prohibited families are absent; and the route slot is `pi:openai` then
  `xfx:openai`.
- `scripted-gateway-self-test` — starts [`gateway.xsh`](gateway.xsh) on a
  loopback port and drives it with the fixture key: one valid request passes
  with no violations; missing or wrong Authorization, wrong path, a model
  outside the allowlist, an inadmissible effort, `service_tier: "auto"`, a
  forbidden Chat Completions `messages` field and a hosted `web_search` tool
  are each recorded as violations; the gateway log never contains the key.

These exercise usr policy/launcher/profile contract and the scripted gateway,
not XFX's wire behaviour.

## What is gated on the real XFX-8 archive

XFX-8 is merged on XFX main (`3c1e9060`, docs `21abae9`) but no release is
marked yet, and the pinned 0.0.21 archive predates it. The check resolves the
pinned XFX release archive from [`tools/sync/xfx.pin.json`](../../tools/sync/xfx.pin.json)
for this host, verifies its size and SHA-256, and extracts it under `TMPDIR`;
`XFX_REAL_ARTIFACT` names a candidate archive instead, as in the other adoption
checks. It then probes `xfx status --json` with the direct profile and a
private 0600 key file:

- When the archive lacks XFX-8 (0.0.21 refuses file auth at
  `https://api.openai.com/v1` and reports the connection invalid), the real-XFX
  cases are skipped with a diagnostic and the check exits 0 after the offline
  cases. PI-13 stays pending.
- With an XFX-8 archive the check drives the real `xfx` and the usr launchers
  over the scripted loopback gateway
  (`USR_XFX_DIRECT_BASE_URL=http://127.0.0.1:<port>/v1`) and proves: the
  `/v1/responses` request shape and Bearer header (`Authorization` from the
  0600 file read per request; no gateway headers, no `service_tier`, no
  `max_output_tokens`), SSE streaming with usage rows in `xfx observe --json`
  (input/output/cached/reasoning tokens, `model_observed`, `effort_observed`),
  a tool-call round trip, first-request 401/403 rejection
  (`provider request rejected (<status>)`), a bounded 429 retry honouring
  `try again in` / `retry-after: 0`, refusal inside a 200 stream
  (`provider response failed: <code>`/`provider stream error: <code>`),
  absent/shared/relative key files failing closed before any request with the
  XFX-8 credential diagnostics, undeclared model and `max` effort refusals
  before any request, `subagent.routes` direct route pinning and pre-edit
  fallback on a 403 refusal, and credential isolation (the key appears only in
  the private 0600 file and never in sessions, logs, observations or the
  gateway log).

Known XFX-8 producer limits recorded in the fixture: no `max_output_tokens`, no
`service_tier`, no 200-request cap, 429 hint retries bounded to 3 (4 requests;
Pi used 12), absolute mode-0600 regular key file only (no pipe/fd), the decoder
requires `response.model` to equal the requested model (dated snapshot ids fail
closed), no PTY test for TUI `/model` on the direct route, and
`xfx settings generate` does not emit a direct profile (usr writes it from
typed policy).

XFX-8 is merged on XFX main (`3c1e9060`, docs `21abae9`) and not yet tagged.
Running `test.sh` with `XFX_REAL_ARTIFACT` naming the candidate darwin-arm64
archive built from that tree (`xfx-darwin-arm64.tar.xz`, 8,245,992 B, sha256
`a5d13272ac88df00dd0b7a880aa5b1ead8e455dcc105c24467ba3782ac0143ff`) passed all
six cases, including the four real-XFX ones. Two XFX producer gaps surfaced
there: `xfx status --json`/`doctor` report `tools_valid: false` for any profile
containing the native `subagent` tool because their `KNOWN_TOOLS` list omits
`subagent` (the check gates on `connection_ok` and `route: direct` instead of
`valid`), and the XFX CLI/ACP `provider_stop` pattern omits
`provider request rejected (401|403|429)`, so `xfx ask --json` reports a 401 as
`turn failed (provider exchange failed)` without a typed stop code (usr's
bridge supervisor accepts the message; the check accepts either CLI wording).

Requirements: run from the usr repository with `TMPDIR="$PWD/.work/tmp"`
(the wrapper sets it). It never edits the source checkout or opens vault.

The check is `xfx-adoption-direct-api` in
[`tools/checks/check_registry.xsh`](../checks/check_registry.xsh).
