# xfx-telemetry

Read-only consumer of the per-request usage, cache reuse and prefix audit
telemetry in `session.observe/v1` documents. It reads the producer's structured
receipts, not a transcript, and prints a JSON report or a concise text table.
It never writes to a store and never prints prompts, tool arguments, results,
xd task payloads, notes or credentials: only session identity, the usage
fields listed below, the opaque `prefix_hash` digest and xd recovery counts; `tools/xfx-stats` reads this report to send one event per request.

```sh
sh tools/xfx-telemetry/run.sh --json SESSION.json
sh tools/xfx-telemetry/run.sh SESSION.json
xfx observe --json | sh tools/xfx-telemetry/run.sh --json -
sh tools/xfx-telemetry/run.sh --json --lineage PRIOR.json RESUMED.json
```

`FILE` is one `session.observe/v1` JSON document; `-` reads standard input.
Other top-level fields and unknown usage fields are ignored (additive v1
compatibility). The document must have `schema: "session.observe/v1"` and
`version: 1`; another schema or major version is refused. Exit status is 0 on
success and 2 on invalid input, refusal or a usage error.

`--lineage FILE...` reads several documents as one resumed session chain:
sessions are ordered by `session.lineage.resumed_from`, and the last eligible
`prefix_hash` of the prior session is compared with the first eligible
`prefix_hash` of each resumed session. Duplicate session ids across documents
and `resumed_from` cycles are refused. Without `--lineage` exactly one `FILE`
is accepted.

## Input fields read

From `session`: `id`, `provenance`, `workspace.cwd`, and `lineage`
(`parent_id`, `relation`, `resumed_from`). From each `usage` row: `request_id`,
`model`, `model_observed`, `effort`, `effort_observed`, `purpose`, `turn_id`,
`timestamp`, `status`, `input_tokens`, `prompt_tokens`, `output_tokens`, `reasoning_tokens`,
`cache_read_tokens`, `cache_write_tokens`, `cache_epoch`, `prefix_hash` and
`unknown`. `model`/`effort` are the configured request values and
`model_observed`/`effort_observed` the provider-reported ones; `timestamp` is
the recorded time as the producer wrote it and is passed through; the report never infers missing values. `entries`, `tool_calls`,
`skills` and `lifecycle` are not read. From `xd` tasks only
`recovery.attempts`, `recovery.restarts` and each `effects[].state` are read;
task ids, keys, operations, notes, resolutions and payloads are never read or
printed.

`purpose` is one of `primary`, `auxiliary`, `compaction`, `aborted`,
`interrupted`; `status` is one of `completed`, `aborted`, `interrupted`,
`failed`. A token count is a non-negative integer or `null`; `null` is unknown
and is listed in the row's `unknown` array. It is never treated as zero.

`cache_epoch` is the producer's epoch label (`e1-` plus the first 12 hex digits
of `prefix_hash` in current XFX). `prefix_hash` is the producer's full 64-hex
lowercase SHA-256 of the request prefix identity (model, effort, provider,
route, instructions and tool schemas). When present it must be 64 lowercase
hex digits or the document is refused; when absent or `null` (older producers
and summary rows), prefix identity is unknown and is never inferred.

## Token semantics and exact formulas

`input_tokens` is the returned uncategorized/uncached input for the request;
`prompt_tokens` is the provider prompt total (cached + uncached);
`cache_read_tokens` is the input served from the provider cache;
`cache_write_tokens` is input written to the cache; `output_tokens` and
`reasoning_tokens` are returned output counters. When `prompt_tokens`,
`input_tokens` and `cache_read_tokens` are all known the tool requires
`prompt_tokens == input_tokens + cache_read_tokens` and refuses a disagreeing
row (exit 2). No token category is inferred.

**Per-request rows.** One row per actual request, in document order after
deduplication. A row with a non-null `request_id` is counted at most once. An
exact duplicate row (byte-for-byte equal after JSON canonicalization) is
collapsed and counted in `duplicates.rows_collapsed`; two differing rows that
share a `request_id` are refused with exit 2 rather than choosing one. Rows
without a `request_id` cannot be deduplicated; each is counted and reported in
`without_request_id`.

**Session totals.** Every request is included in spend, whatever its purpose or
status: `primary`, `auxiliary`, `compaction`, `aborted` and `interrupted` are
reported separately under `by_purpose` and together in `totals`. Each token
category is `{known_sum, unknown_rows}`: `known_sum` sums only rows that reported
the field and is `null` when no row reported it; `unknown_rows` counts rows where
it is null. A known zero stays `0`.

**Token-weighted cache reuse.**

```
cache_reuse = sum(cache_read_tokens) / sum(input_tokens + cache_read_tokens)
```

over all requests where both `input_tokens` and `cache_read_tokens` are known.
Rows with either field unknown are excluded from both numerator and denominator
and counted in `excluded_unknown_requests`. Cache writes are reported separately
and are not in this reuse denominator; they are not reuse. This is a
token-weighted ratio, not an average of per-request percentages.

**Eligible unchanged prefix reuse.** Only conversation requests participate:
purposes `primary`, `aborted` and `interrupted`. `auxiliary` and `compaction`
requests use separate prompts or change the epoch and are excluded from this
metric (they remain in all token totals). Within each non-null `cache_epoch`, in
document order, the first eligible request is a cold start; later eligible
requests are warm and eligible for prefix reuse because the producer records a
new epoch on an intentional compaction, config or model change. The metric is

```
eligible_prefix_reuse = sum(cache_read_tokens) / sum(input_tokens + cache_read_tokens)
```

over warm eligible requests with both fields known. Warm requests with an
unknown field are counted in `warm_unknown_requests` and excluded. Epochs are
listed in first-seen order with their counts and ratio; `epoch_boundaries` counts
changes of non-null epoch label; eligible requests with no recorded
`cache_epoch` are counted in `unrecorded_epoch_requests` and excluded. The
metric is where the prefix is recorded as unchanged through `cache_epoch`; it
does not infer an unrecorded epoch and is unchanged when `prefix_hash` is
absent.

## Prefix projection audit

`prefix_audit` walks the eligible conversation requests (`primary`, `aborted`,
`interrupted`) in document order, the same sequence as eligible prefix reuse,
and records one transition per request. The reusable prefix is identified by
`prefix_hash`; a document carries no prefix bytes or items, so the digest is
the proof of identity, and no missing digest is inferred from `cache_epoch`.

- `outcome` is `cold` for the first request of a new session (`miss_reason`
  `cold_start`), `reuse` when `prefix_hash` equals the previous eligible
  request (`proof` `proven_unchanged`), `miss` when it differs (`miss_reason`
  and `proof` `prefix_changed`, an epoch boundary), and `unknown` when either
  side is missing.
- `miss_reasons` counts every non-reuse outcome: `cold_start`,
  `prefix_changed`, `prefix_unknown` (a request or its predecessor has no
  `prefix_hash`), and `resume_unlinked` (a resumed session was read without
  its prior session document).
- `transitions[]` carries the request identity, `cache_epoch`, `prefix_hash`,
  `previous_prefix_hash`, `outcome`, `miss_reason` and `proof`. A request after
  an unknown prefix is itself `unknown` until a known prefix re-anchors the
  sequence; it is never counted as reuse.
- `resume` records `resumed_from`, whether a prior document was linked
  (`linked`, `linked_session`), the compared `prior_prefix_hash` and
  `first_prefix_hash`, and the result: `not_resumed`, `resume_unlinked` (miss
  reason `resume_unlinked`), `prefix_unchanged`, `prefix_changed` (miss reason
  `prefix_changed`) or `prefix_unknown` (miss reason `prefix_unknown`).
- A restart inside one session document is the same session identity with
  continuing rows, so the transition sequence proves the prefix unchanged or
  records `prefix_changed` like any other turn. A resumed session carries
  `lineage.resumed_from`; `--lineage` links the prior document and compares
  the boundary, while a single-document read reports `resume_unlinked` rather
  than guessing.
- `unrecorded_epoch_requests` counts eligible requests with no `cache_epoch`.
- `xd_recovery` summarizes the document's `xd` tasks at the data level the
  document exposes: `tasks`, summed `restarts` and `recovery_attempts`,
  `effect_states` counts for `pending`, `applied`, `rejected`, `not_applied`,
  `doubt`, `unknown`, `resolved` and any `other` state, and
  `unresolved_effects` (`doubt` + `unknown`). Documents carry no task-to-request
  link, so the audit proves the prefix unchanged across the session's requests
  around XD recovery from their `prefix_hash` sequence and records a boundary
  when it changed; it never infers the link.

No cost, currency, billing or plan quota is computed. Subscription plan limits
and quota events are distinct from API billing and are not token prices; this
tool reports returned token counters only. Missing counters remain unknown.

## Output

`--json` prints one object with schema `xfx.telemetry/v1`:

- `session`: `id`, `provenance`, `cwd`, `parent_id`, `relation`, `resumed_from`.
- `requests`: per-request rows with identity, purpose, status, epoch,
  `timestamp` and `prefix_hash` and tokens.
- `duplicates`: `rows_collapsed` and `request_ids` (sorted).
- `statuses`, `without_request_id`.
- `totals` and `by_purpose`: requests and `{known_sum, unknown_rows}` token
  totals for each purpose.
- `cache_reuse`: basis, sums, ratio, request count and excluded count.
- `eligible_prefix_reuse`: basis, eligible purposes, sums, ratio, warm and cold
  counts, `epochs`, `epoch_boundaries` and `unrecorded_epoch_requests`.
- `prefix_audit`: basis, eligible purposes, request/cold/reuse/boundary/unknown
  counts, unrecorded epoch count, `miss_reasons`, `resume`, `xd_recovery` and
  `transitions`.

With `--json --lineage` the object has schema `xfx.telemetry/lineage/v1`:
`sessions` lists one full report per linked document in lineage order, and
`prefix_lineage` carries the link `basis`, `links` (per resumed session:
identity, prior session, prior/first `prefix_hash`, `outcome`, `miss_reason`)
and `chains` (`sessions` in lineage order).

The text form prints the request table, the purpose-total table (including a
`total` row), status and duplicate counts, both reuse lines, the epoch list,
the prefix audit summary, the resume line and the xd recovery line. `?` in a
request row means the field is unknown (`null`); token cells in the totals
table print the unknown-row count, and `-` means the purpose had no known value
and no unknown rows. `--lineage` prints each session's text report followed by
the lineage link and chain lines. `-h`/`--help` prints usage.

## Checks

```sh
TMPDIR="$PWD/.work/tmp" sh tools/xfx-telemetry/tests/test.sh
```

Fixtures under `tools/xfx-telemetry/fixtures/` cover primary, auxiliary,
compaction, aborted and interrupted requests, an exact duplicate `request_id`,
missing cache fields listed in `unknown`, distinct `cache_epoch` values, a
conflicting duplicate, a golden document with `entries` and `tool_calls` whose
text must not appear in telemetry output, stable warm `prefix_hash` reuse with
a collapsed retry row, a compaction prefix boundary, a restart with the same
prefix, cross-document resume with an unchanged or changed prefix, absent and
null `prefix_hash` cases, and an XD recovery document whose task and effect
markers must not appear in telemetry output.
