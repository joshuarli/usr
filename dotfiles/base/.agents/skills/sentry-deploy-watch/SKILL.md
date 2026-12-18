---
name: sentry-deploy-watch
description: "Use whenever the user asks to watch, monitor, track, or check the health of a Sentry deploy, rollout, release, or cutover — fleet or per-region rollouts, 'is it deployed everywhere yet', canary/stable promotion, an MCP server or service release, cache-repair/pinning cadence, or a gated PR that must not merge until the floor is ready. Also use when they say 'keep an eye on the deploy', 'let me know when X lands', or ask for macOS notifications on deploy events, even without naming tools. Combines Datadog via pup, the Sentry MCP server (releases, issues, monitors), and GitHub state into a baseline-seeded watcher that only pings on transitions. Skip for one-off 'did this deploy' lookups that need no ongoing watch, and for general incident triage with no deploy to follow."
---

# Sentry deploy watch

Watch a Sentry rollout to completion and ping the user only when something
changes. The pattern that works: **seed a silent baseline first, then alert
on transitions** — never alert on steady-state noise (chronic issues,
already-quiet regions, sampled-metric singletons).

A complete picture answers four questions per target; a missing leg is
`unknown`, never an assumed pass:

1. **Adoption** — is the new code/pin actually running (image fraction,
   oldest pod start vs pin time, pin contained in the deploy branch)?
2. **Silence/decay** — is traffic on the old path gone, or trending there
   (window totals vs the seeded baseline, not just binary active/quiet)?
3. **Downstream health** — is the consumer of the changed path succeeding
   (status-code mix, task/response counts, error ratio vs its own baseline)?
4. **Gates** — are the preconditions for the next step (e.g. a gated PR)
   all satisfied yet, evaluated as a checklist every run?

## Signals, cheapest first

| Signal | Tool | What it proves |
|---|---|---|
| Fallback / error counts per region, tag, or component | Datadog `pup metrics query` | Traffic is (or stops) hitting a path — e.g. legacy-store reads trending to zero per region means a cutover landed. Keep window totals vs baseline: a region at 2% of baseline is flipping long before it is quiet |
| Downstream consumer health | Datadog `pup metrics query` on the consumer's metrics (e.g. `sentry.events.symbolicator.status_code by {status_code}`, task-create/response counts, `request_error`) | The changed path still works end to end: 200s flowing, no new 401/403 auth series, error ratio at or below its own recent baseline. Some metrics group by region, some only aggregate fleet-wide — record which dims exist |
| Pod rotation / image pin | `pup containers list` (agent tier, sampled — fleet-wide listings are too heavy for the 15-min shell tier) | New image actually running; fraction at/past the pin and oldest `started_at` per target vs the merge/pin time |
| Pin containment | `gh api repos/<owner>/<repo>/compare/<required-sha>...<branch>` | The required commit is an ancestor of the deploy branch (`status: ahead|equal`). Cheaper and stronger than watching pin-bump PRs |
| Release adoption + new issues | Sentry MCP `find_releases`, `get_release_details` (`includeHealth`) | A release exists and is adopted, when it was created/released, events and new issues against it |
| New/ongoing errors | Sentry MCP `search_issues` (`age:-2h`, `lastSeen:-1h`, cross-checked at 30d) | What a release broke, vs. weeks-old chronic issues |
| Monitors | Sentry MCP `find_monitors`, `find_alert_rules`, `find_metric_monitors` | Existing alerting truth — reuse it, don't re-derive thresholds it covers |
| Config-change gates | `gh pr view`, pin containment | A gated PR (e.g. store restriction) must not merge before its preconditions — evaluate the whole checklist, not just the PR's own state |
| Watcher self-health | state-file `last_run` / failure flags (shell tier records its own errors) | The watcher itself is alive: an expired `pup` OAuth token must surface as "watch blind", not as continued silence |

GCP logs are **not** covered yet — no log access from here. Say so when the
question needs log lines, and note where log evidence would slot in
(per-pod fingerprints, callback traces) so the gap is explicit, not silent.

Tooling notes learned the hard way:

- `pup metrics query --query='sum:<metric>{<tags>} by {<tag>}.as_count()' --from='3h' --to='now'`
  returns JSON with `data.series[].scope` (comma-joined `tag:value` list) and
  `pointlist` of `[ts_ms, value]`. At 1% sampling, values are extrapolated —
  a lone `100` is one sampled event, not a rate.
- **Parse scopes by matching known values, never by counting tags.** A series
  can carry the group tag twice (`region:us,region:us-central1`) and those
  dual-tag series often carry most of the volume; requiring exactly one
  `region:` tag silently drops them and manufactures false "quiet" regions
  (bit us on 2026-12-17 — the solo-tag series went quiet while dual-tag series
  were still running at full volume). Sum every series carrying the wanted
  group value.
- **No series ≠ quiet.** A group with no series at all may report to a
  different Datadog org your `pup` login cannot see (s4s2 in the default org).
  Track it as `unknown`, never as cut over, and say so in the report.
- Sentry MCP: pass `organizationSlug` always. For org `sentry-s4s2`, omit
  `regionUrl` (allowed regions are only `sentry.io`, `us.`, `de.`; `od`/`s4s2`
  region URLs are rejected).
- **Discover metrics before querying them.** `pup metrics list
  --filter='*<component>*'`, then `pup metrics metadata get <name>` for
  type/description, then probe groupings (`by {region}`, `{status_code}`,
  `{error}`, …) and keep what returns series. Group tags are not uniform:
  the store-fallback metric groups by `region`, Symbolicator's
  `status_code` groups by `status_code` only. Missing dims (fleet-wide
  aggregate instead of per-region) are a stated limitation, not a reason
  to skip the downstream leg.
- **Enumerate visible Datadog orgs at baseline** (`pup auth list`). Only
  orgs you are logged into are visible; a target reporting elsewhere is a
  blind spot by construction. List blind targets in the baseline report,
  carry them as `unknown` in every run, and assign each a compensating
  signal (Sentry MCP org-level releases/issues, container listings) or
  record "no coverage" explicitly.
- Release version strings vary by deploy path (commit SHAs vs UUIDs can
  interleave in one project). Track the newest few, not just HEAD.
- Short-period issue filters lie: `age:-2h` / `firstSeen` queries at small
  periods can return `[]` or truncated stats for issues that exist. Cross-check
  "new" issues at a 30d period or via issue details before calling something
  new or absent. The chronic-known seed list is usually bigger than the
  top-5 — harvest it from a 30d `lastSeen` sweep, not just the last hour.

## Baseline first (always)

Before creating any recurring watch, run each signal once and record:
per-region/per-component last-nonzero timestamps and totals, the newest
release version(s) and their `newIssues`, known chronic issue short IDs
(weeks-old, high-occurrence — seed these as known-noisy), and gated-PR
state. The first watcher run seeds state silently; a watcher that alerts
from a cold start teaches the user to ignore it.

Baseline completeness checklist — every row gets a signal or an explicit
"no coverage", never a blank:

- [ ] **T0 anchored:** merge/pin/deploy time the rollout is measured from.
- [ ] **Primary traffic:** fallback/error query per target, grouping tags
      verified by probe, seeded window totals (the decay baseline).
- [ ] **Downstream:** consumer status/task/error metrics; baseline error
      ratio over ~24h so "at or below baseline" is checkable later.
- [ ] **Adoption:** pin containment query; container/image sampling plan
      (filter tags, target fraction, oldest-start check).
- [ ] **Releases/issues:** newest versions + `newIssues`, chronic-known
      set harvested from a 30d sweep (30d period, not just last hour).
- [ ] **Blind spots:** Datadog orgs enumerated; targets with no series
      marked `unknown` with a compensating signal or an explicit gap.
- [ ] **Gates:** the gated PR plus its precondition checklist, each item
      mapped to the signal that proves it.

Report the baseline to the user as a small table: each region/signal →
active or quiet, last seen, one-line verdict.

## Two-tier watcher

Recurring checks split by cost and tool access:

1. **Shell tier (every 10–15 min, no model):** an XSH script using
   `pup` + `gh` only. Compares against its JSON state file and sends a
   macOS notification on transitions. Template: `scripts/deploy_watch.xsh`
   in this skill — copy it into the repo's `.work/tmp/` (scratch, per
   repo convention), edit its CONFIG block (queries, guards, thresholds),
   run once to seed with `xsh deploy_watch.xsh` (from that directory, or
   pass its path; it needs the current `xsh` runtime, not a stale one).
   The state file `deploy-watch-state.json` is written next to the script;
   the script exits 1 when any source failed. Deterministic, cheap, and
   still works when no session is open.
2. **Agent tier (every 30 min):** a prompt automation targeting a
   subagent for signals that need MCP tools (Sentry releases/issues) and
   judgment (downstream error-ratio check, image-adoption sampling,
   gates-readiness evaluation). The prompt must be self-contained:
   org/project, state file path and seed contents, exact alert criteria
   (including the new-issue occurrence floor), and “update state, stay
   silent unless criteria fire”. It checks the shell tier's state file
   age: stale (>2 intervals) means the shell tier is blind — re-run it
   once, and if it still fails, notify as a watcher failure rather than
   staying silent.

Create both with `tools.automation.create` (Code Mode): shell action for
tier 1, prompt action with `to: {subagent: "general"}` for tier 2. Always
set `expires` (default `in 12 hours`) and tell the user both automation
ids and how to stop them.

## Alert rules that don't cry wolf

- **Quiet transition:** a signal active in baseline goes silent for the
  quiet window (default 45m of zero points) → notify “looks cut over” —
  with the caveat that traffic silence ≠ verified config (seed dry-runs,
  in-pod checks, real callbacks still need their own evidence).
- **Flipping (decay):** a still-active signal's window total falls to
  ≤10% of its seeded baseline (with a sane absolute floor, e.g. baseline
  ≥5000 extrapolated) → notify once, “flipping — residual pods draining”,
  well before the quiet window fires. Re-arm if it climbs back >25%.
  Volume trend is the earliest per-region cutover evidence there is.
- **Downstream regression:** error-series share/order-of-magnitude rises
  vs its seeded 24h baseline (e.g. 5xx per hour up ≥10×, a new 401/403
  series appearing) → notify immediately. A quiet primary with a sick
  downstream is a broken cutover, not a successful one.
- **Watcher failure:** any query/guard error → notify once when failures
  begin (“watch blind: <source> failing”), once on recovery. Partial
  failures keep the last good state for failed groups; never overwrite a
  group with a failed run. The agent tier treats stale state the same
  way: stale = blind, and says so instead of silently re-running.
- **Regression:** a quiet signal resumes → notify, but require real mass
  (≥10 points or ≥5000 extrapolated count in the window). Sparse sampled
  singletons from a residual pod are worth one note, not a flap-loop;
  hysteresis here is the difference between signal and spam.
- **Stuck rollout:** a signal still active with no quiet transition after
  the remind interval (default 4h) → one reminder with last-seen + totals,
  then keep waiting at that cadence.
- **Gate guard:** a gated PR changes state, or its preconditions break →
  notify immediately, loud. Merging a gate PR early is the expensive
  failure mode this whole watch exists to prevent.
- **Gates ready:** when every precondition on the checklist is satisfied
  (all targets quiet/flipping-complete, pin contained + adopted,
  downstream healthy, no blocking new issues) → notify once, “gate
  ready to evaluate”. The human still merges; the watcher's job is to
  say when evaluation is worthwhile, not to wait for a state change.
- **New-issue rule (Sentry MCP tier):** alert only when an unresolved
  issue is **not chronic and not noise**: short ID absent from the known
  set **and** (occurrences above a small-singleton floor, usersImpacted
  > 1, or firstSeen inside the watch window with a rising count). An
  occ‑1 issue first seen weeks ago is chronic regardless of which
  release it is currently attributed to — release `newIssues` can tick
  up purely from re-attribution, so verify with `release:<version>`
  searches before alerting on the count. Issues below the floor are
  seeded into the known set silently. Add every newly seen ID to the
  known set every run whether or not it fired.
- Dedup everything through the state file. If the user would not act on
  the notification, it should not fire.

## Notifications

macOS banner via shell, no extra tooling:

```sh
osascript -e 'display notification "<msg>" with title "<watch name>" sound name "Glass"'
```

Send one test banner at setup and ask the user to confirm it appeared —
silent failure modes are Focus/DND and notification permissions, and an
exit code of 0 does not prove display. Sanitize quotes/newlines out of
the message before interpolating.

## What the watcher cannot prove

Say these out loud in the baseline report and at cutover:

- In-pod configuration (env vars, fingerprints) — needs pod exec or
  sentry-sudo dry-runs. Metric silence never substitutes for this.
- Per-region downstream detail when the consumer's metrics only group
  fleet-wide (e.g. Symbolicator `status_code` has no region tag): you
  can prove "consumer healthy in aggregate, no auth-failure series", not
  "region X's callback authenticated with Y".
- Log-line evidence — needs GCP log access (not available yet).

What downstream metrics *do* prove (consumer-side, no logs needed):
200/task volumes still flowing at baseline rates, error ratio at or
below its own 24h baseline, and — critically — the *absence* of a new
401/403 series after a token/config change. That is real end-to-end
evidence from the consumer's side; pair it with primary-path silence
and adoption before calling a cutover verified, and keep the old path
until the formal in-pod checks pass.

## Report format

Baseline and transition summaries to the user, compact:

```
<region/signal>: quiet|active|unknown (last <HH:MM>Z, <pts/total in window>, <residual % of baseline>)
```

plus one verdict line per target covering adoption, downstream health,
and blind spots still carried as `unknown`. Final wrap-up when the watch
completes: what landed where, what evidence backs it, what remains
unverified, and the next gate it unblocks.

## Teardown

When the watched thing finishes (rollout complete, gate merged), say so,
point at the remaining manual verifications, and delete or pause the
automations — a watcher nobody asked to keep is noise with a cron
schedule. Leaving state files in `.work/tmp/` is fine; they are scratch.
