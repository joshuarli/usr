# XFX + XD live qualification: one consolidated owner proposal (2027-01-02)

One owner ask to re-authorize a **single bounded live-qualification campaign**
so the open live rows of the [retirement corpus](../xfx-xd-retirement-corpus.json)
and gates G2 and G9 can close. It replaces the individual live asks: the
13 `blocked` rows, the two interactive `pending` rows (FX-07, PI-07) and
CG-02, XD-06, XD-09 all hinge on a live check or an owner disposition, and the
owner's 2026-12-26 14:05Z decision skipped the bounded live turn and kept D7
offline-only ([D7 pilot](xfx-xd-d7-pilot-2026-12-26.md)).

**Scope boundary:** this campaign changes no production default. Every run
happens in a scratch namespace or an opt-in checkout on the candidate branch;
`harnesses.json` keeps `xfx: false` and `xfx-worker: false` in production.
G6 (production defaults) and G7 (retirement) are **not** part of this ask and
remain separate decisions after the evidence exists.

## What is asked

Re-authorize the bounded live checks below (L1-L6) and answer the two
dispositions (L7). Nothing else is requested.

| # | Live check | Rows | Credential | Models and efforts | Budget | Acceptance |
| --- | --- | --- | --- | --- | --- | --- |
| L1 | XFX headless worker turns on OpenCode Go | FX-01, PI-01, PI-04 | owner's existing OpenCode Go token, read from the trusted auth file (mode 0600), never in the worker environment | `opencode-go/deepseek-v4.1-flash` at scout `low`, mechanic `high`, worker `high`, expert `max` | one turn per tier (4 turns) plus at most one transient retry; each turn capped by the existing briefs (a one-word `READY` reply), 120 s timeout, no tool side effects (`writable_paths: []`) | every tier reaches a terminal receipt with usage rows in `xfx observe --json`; the token canary scan finds the token only in the trusted auth file |
| L2 | Vercel Token Pass gateway route | FX-02, PI-02 | dedicated Token Pass key in a mode-0600 secret file | same model ids at the pinned tier efforts through the gateway | one turn per route (2) plus one absent-key probe | the route resolves the key and fails closed without it; one successful turn is recorded |
| L3 | Terminal OpenRouter ZDR route | PI-03 | OpenRouter key | `deepseek/deepseek-v4.1-flash-1214` only, at each tier's pinned effort | one turn plus one refusal probe of a non-approved model | the turn succeeds under the strict ZDR and spend gates; the non-approved model is refused before any request |
| L4 | Interactive XFX TUI live session | FX-07, PI-07, FX-08, FX-17 | same as L1 | interactive profile, `deepseek-v4.1-flash` at `high` | one interactive session: one prompt, exit, resume, one `kill -9` and resume (at most 4 prompts); one hook and agent-mail probe | the generated contract loads once, skills and project instructions are discovered, generated native profiles are used; resume and kill -9 resume keep the session identity; agent mail and usr-hook are exposed |
| L5 | Sign in with ChatGPT subscription | CG-02, CG-07, G9 | owner consent in the browser through the official Sign in with ChatGPT flow; no API-key fallback | XFX subscription route | one successful turn plus entitlement discovery and one limit-event observation | the owner signs in during the run; entitlement, model/effort, a successful turn and a truthful limit event are recorded; no API key is used as fallback |
| L6 | XD D6 live-provider pilot | XD-06 | L1 credential | as L1 | one bounded worker in the isolated threadripper namespace (run C repeated live) | the pilot records a live worker turn with the incumbent preserved; no production claim or default changes |
| L7 | Owner dispositions (no live call) | CX-01, CX-02, XD-09, G6, G7 | none | none | none | the owner answers: CX-01 keep or retire the off-by-default Codex bridge-worker switch; CX-02 which Codex daily workflows move to XFX or are removed; whether the D7 promotion proposal is reviewed for G6/G7 after L1-L6 |

CG-06 (the matched Codex subscription comparison) is **not** in this campaign:
it starts only after functional correctness is 100 %, as the corpus states.

## Budgets

- At most **12 live provider turns** in total (L1 4-5, L2 2-3, L3 1-2,
  L4 up to 4, L5 1-2, L6 1) — a ceiling, not a target; any refusal or quota
  error stops that row without retries beyond one transient retry.
- Existing credits and quotas only: OpenCode Go included weekly quota (the
  2026-12-26 attempt hit HTTP 429; the quota resets weekly), the owner's Token
  Pass key, one OpenRouter model, and the owner's ChatGPT subscription.
- Wall clock: the whole campaign fits in a single bounded run of at most
  60 minutes; interactive rows stop after the listed prompts.
- No background jobs, no unattended loops, no spend outside the listed turns.

## Acceptance criteria

- Each row above flips from `blocked` to `pass` (or `pending` to `pass`) only
  with a dated evidence document and the command output recorded in the
  ledger row; G2 passes with the dated live-check record, G9 with the
  owner-consented subscription record; then G1 is recalculated.
- G4 (independent review of the D7 promotion proposal) and G6/G7 then follow
  as separate owner decisions; the ledger's `verified` rows flip to `pass`
  only after the G7 answer.
- Every live run keeps the token canary invariant (the only file containing a
  credential is the trusted auth file) and leaves the scratch namespace
  removable.

## Rollback

- Every live check runs in a scratch namespace or an opt-in checkout with
  `USR_ADMISSION=off` and scratch `HOME`/`XFX_STATE_HOME`/`XDG_STATE_HOME`;
  no production default, host state, or tracked file outside the candidate
  branch is changed.
- Rollback is deleting the scratch namespace and restoring the pin; no key is
  written into the repository or logs (the canary scan is part of each
  acceptance).
- If a credential is suspected exposed, the owner rotates it; the campaign
  record names only the credential source, never its value.

## What the owner needs to supply with the go

1. Re-authorization of L1-L6 (superseding the 2026-12-26 14:05Z skip).
2. Confirmation that the OpenCode Go token (quota reset), Token Pass key,
   OpenRouter key and the in-browser Sign in with ChatGPT consent are available
   for the run window.
3. The L7 dispositions (CX-01, CX-02), and whether D7 promotion is reviewed
   after L1-L6.
4. Any tighter caps than the budgets above (a lower turn ceiling or a spend
   cap on a key is honored as-is).
