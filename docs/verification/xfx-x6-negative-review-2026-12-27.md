# XFX X6 negative controls: independent review (2026-12-27)

**Status.** Independent read-only review record for CG-10 in the
[retirement ledger](xfx-xd-retirement-2026-12-26.md), the acceptance "Negative
fixtures and review confirm the subscription route uses only documented public
endpoints and refuses unsupported features explicitly" from the
[XFX + XD adoption campaign](../roadmap.md#campaign-xfx--xd-adoption-and-harness-retirement).
This is the independent review required by [the usr X6 consumer
contract](xfx-x6-subscription-usr-2026-12-26.md) §6 and called out as the
remaining gap in the ledger's CG-10 row. It edits no code, tests, policy or
generated file, and makes no live sign-in, account access, credential read or
model request.

**Reviewer statement.** This record was written by a separate read-only review
thread, independent of the thread that produced the wave-3 evidence. It
re-checked the claims against the usr code, fixtures and tests and against the
XFX producer source, not only against the recorded notes.

**Scope.** usr at `99ad59773` (the wave-3 merge `0b76e9fd` plus the unrelated
check-driver fix); every reviewed usr file below is identical to `0b76e9fd`.
XFX read-only reference checkout at `main` `3c7c213`; `git diff --stat
d88a92e..3c7c213 -- src tests integrations` is empty, so the reviewed XFX code
is identical to the pinned `release-d88a92e` (the two commits above it are
documentation only). `xfx` paths below are relative to that XFX checkout.
G6/G7, the `xfx`/`xfx-worker`/`xfx-subscription` switches and all other rows
are untouched.

**Verdict: APPROVE.** All six negative controls in
[xfx-x6-subscription-usr-2026-12-26.md](xfx-x6-subscription-usr-2026-12-26.md)
§6 hold on the evidence below. The same-uid credential-store residual is real
and already recorded under CG-03; it does not weaken the negative controls,
which cover token reuse, endpoints, browser automation, API-key fallback,
hosted tools/fields and token leakage. Live consent and sign-in remain
deferred under G2.

## 1. Evidence checked — usr side

**Generated profile and policy.** `tools/policy/xfx_profiles.xsh:81-89`
renders the subscription profile as `{protocol, base_url, auth: {type:
"broker"}}` only; the connection is `tools/policy/policy_data.xsh:58-59` and
`:248-251` (protocol `openai-responses`, loopback placeholder
`http://127.0.0.1:0/v1`), with the single model `gpt-5` and effort `high` at
`:261-263` and the pin at `:537-540`. `harnesses.json:22` keeps
`xfx-subscription` false. The committed
`dotfiles/base/.fx/profiles/subscription/settings.json:1-37` was read: broker
auth, loopback placeholder, local tools only, and no `api_key`, token, private
backend or auth-host field. `tools/policy/policy_data.xsh:422` gates the
provider on the off-by-default switch.

**Worker subscription path.** `tools/subagent-bridge/src/xfx_worker.xsh`:

- `:169-184` runs only `xfx subscription status --json` with a 10 s bound and
  rejects a non-zero exit or invalid shape; `:186-216` validates configured,
  plan usage, account subject, host id and cached entitlement, refusing
  not-configured, not-granted, unknown account, expired and empty-catalog
  states with typed messages.
- `:285-319` requires the generated profile's provider, protocol and `broker`
  auth type and overwrites `base_url` with the ephemeral loopback port; it
  never adds a key or token field.
- `:364-401` admits the subscription route only with the pinned runtime, model,
  effort and switch, and never consults an API-key provider for it;
  `:150-161` returns after the subscription status check, before the OpenCode
  key check.
- `:506-559` starts `xfx subscription broker --key-file ABS --port N` in a
  mode-0700 directory beside the job record (outside the worker `FX_HOME`),
  requires the key file mode 0600 and the loopback banner, and `:480-488`
  removes the key file and directory at teardown. No invocation passes
  `--auth-base` or `--api-base`.
- `:611-677` launches one `fx_acp_supervisor` per turn; the broker key reaches
  the child only as the `env_files` secret mapping (`:656`) and is unlinked by
  the supervisor before the worker starts
  (`tools/subagent-bridge/src/fx_acp_supervisor.xsh:1251-1265`,
  `tools/subagent-bridge/src/fx_supervision.xsh:168-189`).

**Fixtures and tests.**

- `tools/subagent-bridge/test/xfx-subscription-fixture.xsh:97-102` logs broker
  requests; `:124-192` serves only `POST /v1/responses` and `GET /v1/models`,
  answers 401 for a missing or wrong broker key, 403 `model_not_entitled` for
  an unlisted model, 429 `subscription_sharing_usage_limit_exceeded`, 401
  `subscription_sharing_invalid_user`, 403 `model_not_entitled` and a
  `response.failed` `subscription_sharing_usage_unavailable` stream;
  `:205-249` writes a fresh 64-hex key mode 0600 and listens on `127.0.0.1`
  only. Its accepted `--auth-base`/`--api-base` options are ignored by the
  fixture.
- `tools/subagent-bridge/test/xfx-acp-fixture.xsh:151-214` makes the fake ACP
  worker use the broker key only as `Authorization: Bearer` against the
  loopback `base_url` in the profile.
- `dotfiles/xfx-worker-test.xsh:198-208` records launcher arguments in
  `$HOME/xfx-calls`; `:304-343` runs the lab with `HOME` at the lab root and
  drops API-key and broker-key variables from the inherited environment;
  `:1458-1594` is the subscription transport test: profile shape and banned
  strings, a real legacy `.codex/auth.json` canary with a `SUB_LEGACY` token,
  worker environment/settings/job/receipt scans, 64-hex key file outside
  `FX_HOME` and absent while the worker runs, broker 401/403, one authorized
  `/v1/responses` with `store=false`/`stream=true`, request-log and filesystem
  scans for key/token/legacy/email, byte-identical legacy file, no copied
  `.codex`, and the call log containing no `login` and no secret argument;
  `:1595-1645` refusal cases; `:1646-1692` typed stops for 429, 403 and 401
  with one broker request and no `OPENAI_API_KEY` in the worker environment;
  `:1693-1715` cancellation tears the broker and key down; `:1716-1790`
  bridge admission, account-change refusal, resume and switch-off.
- `tools/xfx-telemetry/tests/test.xsh:283-289` asserts the prompt, token,
  secret-argument and result markers never appear in JSON or text output.

The usr evidence is honest about its fixture boundary: it scripts a fake `xfx`
status/broker/ACP rather than running a live producer. That is why the producer
source was reviewed directly below.

## 2. Evidence checked — XFX producer source

**Documented public endpoints only.** `xfx src/subscription/auth.xsh:16-25`
pins `https://auth.openai.com` with `/api/accounts/authorize` and
`/api/accounts/oauth/token`, and `https://api.openai.com/v1` with
`RESOURCE`; `:84-90` allows only those two public bases or a loopback fixture
base. `xfx src/config/identity.xsh:221-230` requires the Responses route to
use `openai-responses` with `broker` auth on a `127.0.0.1` endpoint, and
`xfx src/provider/client.xsh:180-201` fails unless the exchange URL matches a
loopback `http://127.0.0.1:<port>/v1/responses` and `XFX_BROKER_KEY` is
present. `xfx src/subscription/broker.xsh:268-298` serves only `POST
/v1/responses` and `GET /v1/models` (404 otherwise) and `:152-156` attaches
the upstream bearer token only on the forwarding hop. A repository-wide
search of `xfx src/` finds no `chatgpt.com/backend-api`, `chatgpt.com`,
`OPENAI_API_KEY`, `api_key` or `api-key` reference.

Note for the record: the XFX dated snapshot
(`xfx docs/x6-chatgpt-subscription.md:12-24`) and the code use
`auth.openai.com/api/accounts/authorize` + `/api/accounts/oauth/token` and
`api.openai.com/v1/{models,responses}`; there is no `/oauth/authorize` path or
`chatgpt.com/backend-api/codex/responses` endpoint in the source. The route
therefore uses only the documented public endpoints captured in the snapshot,
matching the usr contract §6.

**No legacy Codex login token reuse.** `xfx src/cli/sub_cmd.xsh:11-14` resolves
the state home to `$XFX_STATE_HOME` or `$HOME/.local/state/xfx`;
`xfx src/subscription/auth.xsh:139-141` and `:167-199` read and write only
`<home>/subscription/credentials.json` (directory 0700, file 0600, atomic
replace, refusing group/other-writable paths and non-regular entries). No file
in `xfx src/` or `xfx tests/` references `.codex` or a Codex auth path. The
usr canary fixture confirms behaviorally that a present `~/.codex/auth.json`
is unchanged and never copied, and that the per-launch broker key differs from
the legacy token.

**No browser automation.** `xfx src/subscription/auth.xsh:785-806` generates
PKCE S256, state and nonce, listens on loopback and builds the authorize URL;
`:863-870` prints the URL and waits for the loopback callback (`:810-861`
validates state, exchanges the code, checks ID-token signature/claims and
stores the account). The module imports no process or browser capability
(`:3-12`), and nothing opens a browser or scrapes credentials. usr never
invokes `login` (`tools/subagent-bridge/src/xfx_worker.xsh:174`, `:513`,
`:660`; asserted at `dotfiles/xfx-worker-test.xsh:1577-1580`).

**No API-key billing fallback.** There is no OpenAI API-key path in `xfx
src/` at all. `xfx src/provider/client.xsh:84-88` requires the per-launch
broker key; `xfx src/config/identity.xsh:223-224,312` admits only broker auth
for the Responses route with no `auth_path`; `xfx src/subscription/broker.xsh`
refreshes or fails on the stored SIWC credential and never falls back to a
key. Non-200 exchanges fail closed as `subscription route rejected
(<status>): <code>` (`xfx src/provider/client.xsh:189-197`), and the decoder
maps `response.failed`/`error` codes to `provider response failed: <code>`
(`xfx tests/subscription.xsh:283-343`, `:392-437`). usr stops the turn with
receipt `provider_stop`/`provider_stop_kind`, issues exactly one broker
request and never retries or falls back (`dotfiles/xfx-worker-test.xsh:1646-1692`).

**Model catalog gating.** `xfx src/subscription/entitlement.xsh:14-35` parses
`GET /v1/models` keeping `visibility == "list"` rows in order and failing on
malformed rows; `xfx src/subscription/broker.xsh:275-287` refuses a model
absent from the cached account catalog with 403 `model_not_entitled` before
forwarding anything; the broker requires `chatgpt.tokens.use.direct` at
startup (`:301-312`). XFX fixtures cover the 403 (`xfx
tests/subscription-auth.xsh:395-405`) and usr covers the stop
(`dotfiles/xfx-worker-test.xsh:1541-1542`, `:1646-1692`).

**No unexpected hosted tools or fields.** The Responses body is built from an
allowlist, never passed through: `xfx src/provider/client.xsh:72-82` emits only
`model`, `input`, `store: false`, `stream: true`, `reasoning`, optional
`instructions` and optional function `tools`; `:19-31` maps only `function`
schemas to flat `{type: "function", name, description?, parameters?}`;
`:33-70` accepts only system/user/assistant/tool messages and fails on other
roles or non-string content; effort `max` is refused (`:74`).
`xfx src/config/identity.xsh:268-283` accepts only the known local tool names
and rejects unknown or duplicate tools in settings. The projection test
asserts the exact body shape and that `previous_response_id`,
`max_output_tokens`, `temperature`, `top_p`, `truncation`, `user`, `metadata`,
`conversation`, `background`, `prompt_cache_retention`, `stream_options`,
`messages`, `max_tool_calls`, `safety_identifier`, `moderation` and `prompt`
are absent (`xfx tests/subscription.xsh:73-117`); non-loopback HTTPS and a
wrong protocol are refused (`:344-369`); a hosted `web_search_call` output item
fails closed with `unsupported response output item: web_search_call`
(`:425-429`). The snapshot lists the unsupported fields and hosted tools and
the decoder's fail-closed behavior (`xfx docs/x6-chatgpt-subscription.md:23-26`,
`:51-52`).

**Keyless worker boundary and credential storage.** `xfx
src/composition/environment.xsh:5-24` scrubs `XFX_BROKER_KEY` from shell, MCP,
editor and hook children; `xfx tests/subscription.xsh:217-282` proves a shell
tool cannot read the key and that the key and `Authorization` header never
reach the session log or `observe` output; `:119-216` shows the broker key and
Authorization appear only on the broker hop. Credential directory/file modes
are asserted at `xfx tests/subscription-auth.xsh:206-209` and the broker key
file mode 0600 at `:326-327`. The XFX closing set is frozen as a 17-case
profile with an independent review on record and its live sign-in row left
unmet under G2 (`xfx docs/x6-closing-set.md:1-9`, `:20-51`).

## 3. Residual boundaries and limits

- **Same-uid credential store (already CG-03).** The keyless boundary covers
  the environment, per-launch broker key, logs, receipts, transcripts and
  observation output, not a process running as the same Unix user without a
  filesystem sandbox. usr's CG-03 note records this
  (`docs/verification/xfx-xd-retirement-2026-12-26.md:81`), the XFX doc
  records it at `xfx docs/x6-chatgpt-subscription.md:36-46`, and the supervisor
  comment at `tools/subagent-bridge/src/fx_acp_supervisor.xsh:1264` states the
  unlinked key is the boundary enforced today. Closing it needs the OS
  boundary (macOS `sbx` or a distinct low-privileged user, with a separate
  broker `XFX_STATE_HOME`). It does not contradict any CG-10 control: no token
  is sent, exported, printed or stored in worker scope, and the credential
  file itself is mode 0600 in a 0700 directory.
- **Live consent and sign-in deferred under G2.** The usr live-check plan
  stays parked (`docs/verification/xfx-x6-subscription-usr-2026-12-26.md:287-333`)
  and XFX's `x6:live-sign-in-consent` row stays unmet (`xfx
  docs/x6-closing-set.md:44-47`). This review makes no live claim.
- **Read-only scope.** This review read code, fixtures and docs; it did not
  execute the live provider, did not re-run XFX's closing-set runner, and did
  not re-run `check:bridge-xfx-worker` (the check named in the ledger row).
  The usr fixture boundary (scripted fake `xfx`) is compensated by direct
  producer-source inspection; the pinned release `d88a92e` code equals the
  reviewed head for `src/`, `tests/` and `integrations/`.
- **Fixture precision.** The worker test asserts the launcher call log has no
  `login` and no secret arguments (`dotfiles/xfx-worker-test.xsh:1577-1580`);
  the fixed argv in `tools/subagent-bridge/src/xfx_worker.xsh:174`, `:513`,
  `:660` contains only `--version`, `subscription status --json`,
  `subscription broker --key-file ... --port ...` and `acp ...`, with no
  browser command and no endpoint override flag. The profile, settings, job
  environment and request log scans assert no `api_key`/`apiKey`, private
  backend URL, key, token or account email; the supervisor receipt is built
  from a fixed field list plus the pinned `subscription` and `budgets` objects
  (no endpoint or key field), and the bridge test scans the receipt for key
  material and the account email.

## 4. Verdict

APPROVE for CG-10. The subscription route uses only documented public
endpoints (`auth.openai.com/api/accounts/authorize`,
`auth.openai.com/api/accounts/oauth/token`, `api.openai.com/v1/models`,
`api.openai.com/v1/responses`, loopback broker in between), refuses the
unsupported fields, hosted tools, roles, efforts and configurations
explicitly, never reads or copies legacy Codex login state, never automates a
browser, never falls back to an API key, and keeps credentials and prompt text
out of worker scope and telemetry. The CG-10 row can move to `pass` with this
record cited; the CG-03 same-uid residual and the deferred G2 live consent stay
as stated.
