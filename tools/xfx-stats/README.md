# xfx-stats

Sends the XFX request usage of the local session store to
[Stats](https://github.com/joshuarli/stats) as application events, once per
request, and exits. It is an explicit cron-invoked command with no daemon and
no queue. Without its configuration file it does nothing, so a host reports
only once it has that file.

```sh
xfx-stats
xfx-stats --help
```

It reads every `session.observe/v1` document in the XFX store through the
shared `tools/session` reader (`xfx observe --json --session ID`) and the
request rows of `tools/xfx-telemetry --json`. It never sends prompts, model
output, tool arguments or results, skills, xd task ids/keys/notes/payloads or
credentials; only request counters, purpose, status and a derived time leave
the host.

## Events

One Stats application event per deduplicated actual request row, built with the
pinned `stats_producer.xsh` (release `1`):

| Field | Value |
| --- | --- |
| `operation` | `xfx.usage.<purpose>`: `primary`, `auxiliary`, `compaction`, `aborted` or `interrupted` |
| `outcome` | `ok` for a `completed` row; `aborted`, `interrupted` or `failed` otherwise |
| `error.code` | absent for `ok`; `request.aborted`, `request.interrupted` or `request.failed` |
| `eventId` | `stats_producer.event_id(config, durable_id)`: `request:<request_id>` for a row with a request id, so the same request copied across a resumed lineage document is one event; otherwise `row:<session id>:<sha256 of the canonical row>:<copy number>` |
| `atMs` | the row `timestamp` when recorded (epoch ms, or the epoch-seconds/ISO compatibility forms the shared reader accepts), else the session `updated_at`, else the observation time |
| `durationMs` | `0`, because observation usage rows record no request duration |
| `work` | token counters and explicit unknown markers below |

`work` keys (at most 8 of the contract's 16):

- `input_tokens`, `prompt_tokens`, `output_tokens`, `reasoning_tokens`,
  `cache_read_tokens`, `cache_write_tokens`: the returned counter when known; a
  known zero stays `0`.
- `<field>_unknown`: `1` when that counter is unknown; the counter key is then
  absent, never zero.
- `duration_unknown`: `1` always.
- `time_unknown`: `1` when the row had no recorded timestamp and `atMs` used the
  session `updated_at` or the observation time.

A request row is one actual request. Identical duplicate request ids inside one
document collapse in `tools/xfx-telemetry`; identical copies across documents
for the same run collapse in `xfx-stats`; conflicting duplicate request ids for
the same run are refused with exit 2 before anything is sent. A previously
settled request row whose content later changes (XFX reclassifying a pending
turn from `interrupted` to `completed` or `aborted`) keeps the first event
Stats stored and is counted as `dropped: event_conflict` on the next run, so a
request is never counted twice.

## Sending and the durable cursor

`stats_producer.send` makes one request per batch of at most 128 events and
64 KiB to `POST /ingest/observe/v1/<service>/batches` with the bearer token
from the configuration. Answers follow `packages/xsh-producer`:

- Acknowledged events are recorded in `$XDG_STATE_HOME/xfx-stats/stats-sent.json`
  (default `~/.local/state/xfx-stats/stats-sent.json`) under
  `sha256(durable_id)` with the canonical row digest and settlement time, and
  the cursor is written after each settled batch.
- A Conflict or Refused answer halves the batch until the bad event is alone,
  drops and counts that event, and sends the rest. `future_event` waits for the
  next run.
- RateLimited, Misconfigured, Uncertain and a local `future_event` leave the
  rest for the next run and exit 1.
- An event older than the 7-day retention or refused by the contract is dropped
  and counted in the output (`expired_event`, `invalid_work`, ...); one that
  Stats refused on its own is dropped and counted too.
- Cursor entries whose row is absent from every current document and were
  settled more than 8 days ago are pruned when the cursor is next saved. To
  send the retained rows again, delete the file; Stats dedupes by `eventId`.

The output is `N stored, M already known` and one `K dropped: CODE` line per
drop. Exit status is 0 when nothing is left to send, 1 when the rest waits for
the next run, and 2 for a usage, setup or input error.

## Configuration

`$XDG_CONFIG_HOME/xfx-stats/stats.json` (default
`~/.config/xfx-stats/stats.json`) is a JSON object of strings, owned by the
user and closed to everyone else (mode 0600), as `stats_producer.load`
requires. `service` is the Stats service to register (for example `xfx`):

```json
{"endpoint": "https://stats.17166969.xyz", "service": "xfx", "host": "h_0123456789abcdef0123456789abcdef", "token_file": "/home/josh/.config/xfx-stats/stats-token"}
```

The endpoint is HTTPS or plain HTTP only on loopback or `.ts.net`; the token
file must be private too and is read again for each send. No value, error or
answer prints the token. Without the configuration file the command exits 0
and prints nothing.

**Run it.** Add this line to the user's crontab; `PATH` must include the
`~/.local/bin` directory that holds the sync-managed `xfx` launcher that
`xfx observe` needs:

```text
*/5 * * * * PATH=$HOME/.local/bin:/usr/sbin:/sbin:/usr/bin:/bin /home/josh/.local/bin/xfx-stats >/home/josh/.local/state/xfx-stats/stats-last 2>&1
```

Read the events from Stats with `statsctl observe application --service xfx
--by operation --window 24h`; known token sums are `work.<field>` and unknown
counts are `work.<field>_unknown`.

`src/stats_producer.xsh` is a verbatim copy from Stats main `99f8ce86`, pinned
in `src/stats_producer.lock`. Never edit it: copy it again as
[its README](https://github.com/joshuarli/stats/blob/master/packages/xsh-producer/README.md#copy-it-into-a-consumer)
says.

## Checks

```sh
TMPDIR="$PWD/.work/tmp" sh dotfiles/xsh-test.sh xfx-stats
```

`dotfiles/xfx-stats-test.xsh` runs the command against the offline fake Stats
server (`tools/admission-stats/tests/fake_stats.xsh`) and covers the wire
contract (path, method, headers, batch event and byte limits), event fields
and token sums per purpose and status, explicit unknown counters, no
prompt/tool/xd/credential markers in requests, cursor, output or state,
idempotent re-send, resumed lineage copies, conflicting request ids, Stats
conflict and batch halving, reclassified rows, rate-limit and lost-answer
retry, expired and future rows, unreadable configuration and the producer pin.
