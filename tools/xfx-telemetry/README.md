# xfx-telemetry

Read-only consumer of the per-request usage and cache telemetry in one
`session.observe/v1` document. It reads the producer's structured receipts, not
a transcript, and prints a JSON report or a concise text table. It never writes
to a store and never prints prompts, tool arguments, results or credentials:
only session identity and the usage fields listed below.

```sh
sh tools/xfx-telemetry/run.sh --json SESSION.json
sh tools/xfx-telemetry/run.sh SESSION.json
xfx observe --json | sh tools/xfx-telemetry/run.sh --json -
```

`FILE` is one `session.observe/v1` JSON document; `-` reads standard input.
Other top-level fields and unknown usage fields are ignored (additive v1
compatibility). The document must have `schema: "session.observe/v1"` and
`version: 1`; another schema or major version is refused. Exit status is 0 on
success and 2 on invalid input, refusal or a usage error.

## Input fields read

From `session`: `id`, `provenance`, `workspace.cwd`, and `lineage`
(`parent_id`, `relation`, `resumed_from`). From each `usage` row: `request_id`,
`model`, `model_observed`, `effort`, `effort_observed`, `purpose`, `turn_id`,
`status`, `input_tokens`, `prompt_tokens`, `output_tokens`, `reasoning_tokens`,
`cache_read_tokens`, `cache_write_tokens`, `cache_epoch` and `unknown`.
`model`/`effort` are the configured request values and
`model_observed`/`effort_observed` the provider-reported ones; the report
passes them through and never infers a missing value. `entries`, `tool_calls`, `skills`, `lifecycle` and
`xd` are not read.

`purpose` is one of `primary`, `auxiliary`, `compaction`, `aborted`,
`interrupted`; `status` is one of `completed`, `aborted`, `interrupted`,
`failed`. A token count is a non-negative integer or `null`; `null` is unknown
and is listed in the row's `unknown` array. It is never treated as zero.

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
does not infer an unrecorded epoch.

No cost, currency, billing or plan quota is computed. Subscription plan limits
and quota events are distinct from API billing and are not token prices; this
tool reports returned token counters only. Missing counters remain unknown.

## Output

`--json` prints one object with schema `xfx.telemetry/v1`:

- `session`: `id`, `provenance`, `cwd`, `parent_id`, `relation`, `resumed_from`.
- `requests`: per-request rows with identity, purpose, status, epoch and tokens.
- `duplicates`: `rows_collapsed` and `request_ids` (sorted).
- `statuses`, `without_request_id`.
- `totals` and `by_purpose`: requests and `{known_sum, unknown_rows}` token
  totals for each purpose.
- `cache_reuse`: basis, sums, ratio, request count and excluded count.
- `eligible_prefix_reuse`: basis, eligible purposes, sums, ratio, warm and cold
  counts, `epochs`, `epoch_boundaries` and `unrecorded_epoch_requests`.

The text form prints the request table, the purpose-total table (including a
`total` row), status and duplicate counts, both reuse lines and the epoch list.
`?` in a request row means the field is unknown (`null`); token cells in the
totals table print the unknown-row count, and `-` means the purpose had no known
value and no unknown rows. `-h`/`--help` prints usage.

## Checks

```sh
TMPDIR="$PWD/.work/tmp" sh tools/xfx-telemetry/tests/test.sh
```

Fixtures under `tools/xfx-telemetry/fixtures/` cover primary, auxiliary,
compaction, aborted and interrupted requests, an exact duplicate `request_id`,
missing cache fields listed in `unknown`, distinct `cache_epoch` values, a
conflicting duplicate, and a golden document with `entries` and `tool_calls`
whose text must not appear in telemetry output.
