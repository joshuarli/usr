---
name: sentry-deploy-watch
description: "Use whenever the user asks to watch, monitor, track, or check the health of a Sentry deploy, rollout, release, or cutover — fleet or per-region rollouts, 'is it deployed everywhere yet', canary/stable promotion, an MCP server or service release, cache-repair/pinning cadence, or a gated PR that must not merge until the floor is ready. Also use when they say 'keep an eye on the deploy', 'let me know when X lands', or ask for macOS notifications on deploy events, even without naming tools. Combines Datadog via pup, the Sentry MCP server (releases, issues, monitors), and GitHub state into a baseline-seeded watcher that only pings on transitions. Skip for one-off 'did this deploy' lookups that need no ongoing watch, and for general incident triage with no deploy to follow."
---

# Sentry deploy watch

Watch a Sentry rollout to completion and ping the user only when something
changes. The pattern that works: **seed a silent baseline first, then alert
on transitions** — never alert on steady-state noise (chronic issues,
already-quiet regions, sampled-metric singletons).

## Signals, cheapest first

| Signal | Tool | What it proves |
|---|---|---|
| Fallback / error counts per region, tag, or component | Datadog `pup metrics query` | Traffic is (or stops) hitting a path — e.g. legacy-store reads trending to zero per region means a cutover landed |
| Pod rotation / image pin | `pup containers list` | New image actually running; compare oldest `started_at` and `short_image` against the merge/pin time |
| Release adoption + new issues | Sentry MCP `find_releases`, `get_release_details` (`includeHealth`) | A release exists, when it was created/released, events and new issues against it |
| New/ongoing errors | Sentry MCP `search_issues` (`age:-2h`, `lastSeen:-1h`) | What a release broke, vs. weeks-old chronic issues |
| Monitors | Sentry MCP `find_monitors`, `find_alert_rules`, `find_metric_monitors` | Existing alerting truth — reuse it, don't re-derive thresholds it covers |
| Config-change gates | `gh pr view`, getsentry pin commits | A gated PR (e.g. store restriction) must not merge before its preconditions |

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

Report the baseline to the user as a small table: each region/signal →
active or quiet, last seen, one-line verdict.

## Two-tier watcher

Recurring checks split by cost and tool access:

1. **Shell tier (every 10–15 min, no model):** a Python script using
   `pup` + `gh` only. Compares against its JSON state file and sends a
   macOS notification on transitions. Template: `scripts/deploy_watch.py`
   in this skill — copy it into the repo's `.work/tmp/` (scratch, per
   repo convention), edit its CONFIG block (queries, guards, thresholds),
   run once to seed. Deterministic, cheap, and still works when no
   session is open.
2. **Agent tier (every 30 min):** a prompt automation targeting a
   subagent for signals that need MCP tools (Sentry releases/issues).
   The prompt must be self-contained: org/project, state file path and
   seed contents, exact alert criteria, and “update state, stay silent
   unless criteria fire”. It checks the shell tier's state file age and
   re-runs the script if stale.

Create both with `tools.automation.create` (Code Mode): shell action for
tier 1, prompt action with `to: {subagent: "general"}` for tier 2. Always
set `expires` (default `in 12 hours`) and tell the user both automation
ids and how to stop them.

## Alert rules that don't cry wolf

- **Quiet transition:** a signal active in baseline goes silent for the
  quiet window (default 45m of zero points) → notify “looks cut over” —
  with the caveat that traffic silence ≠ verified config (seed dry-runs,
  in-pod checks, real callbacks still need their own evidence).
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
- **New-issue rule (Sentry MCP tier):** alert only on unresolved issues
  whose short ID is not in the seeded known set, or a new release with
  new issues above a small occurrence threshold. Add newly seen IDs to
  the known set every run whether or not they fired.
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
  sentry-sudo dry-runs.
- End-to-end callbacks (Symbolicator auth, artifact fetches) — needs a
  real event through the path.
- Log-line evidence — needs GCP log access (not available yet).

Traffic silence plus release adoption is strong circumstantial evidence,
not verification. Keep the store fallback / old path until the formal
checks pass.

## Report format

Baseline and transition summaries to the user, compact:

```
<region/signal>: quiet|active (last <HH:MM>Z, <pts/total in window>)
```

plus one verdict line per target. Final wrap-up when the watch completes:
what landed where, what evidence backs it, what remains unverified, and
the next gate it unblocks.

## Teardown

When the watched thing finishes (rollout complete, gate merged), say so,
point at the remaining manual verifications, and delete or pause the
automations — a watcher nobody asked to keep is noise with a cron
schedule. Leaving state files in `.work/tmp/` is fine; they are scratch.
