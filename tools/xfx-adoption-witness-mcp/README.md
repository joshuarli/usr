# Bridge-free witness MCP fixture

Offline fixture and test for the usr side of the bridge-free execution
witness (retirement ledger BR-09/BR-10): the read-only MCP adapter
[`tools/session/records_mcp.xsh`](../../tools/session/records_mcp.xsh)
(`sh tools/session/records-mcp.sh`) answers `worker_list`, `worker_status` and
`worker_receipts` from XFX and XD durable records with no bridge execution
engine and no `.work/worker-bridge` state. Its invocation, environment,
tools and result schemas are in the
[worker records MCP adapter](../../tools/session/README.md#worker-records-mcp-adapter)
section of the session README.

`test.sh` is the narrow XSH bootstrap; `test.xsh` is the test and `witness_inputs.xsh` resolves its inputs (a skip prints a diagnostic and exits 0). It needs
the XD checkout (`XD_SRC`, default `~/repos/laputa-systems/xd`) for
`make_store.xsh`, which opens a real scratch XD store with `xd.lease` and
`xd.worker` records and launches two real `/bin/sh` workers through
`delegate.drive`, and an XFX executable for the adapter's `xfx observe --json`
path: `XFX_EXEC`, or an extracted `XFX_REAL_ARTIFACT` archive, or `xfx` on
`PATH`. When the XD checkout or XFX executable is absent, `witness_inputs.discover`
reports the skip, `test.xsh` prints the diagnostic and exits 0, like `xfx-adoption-xd`.

The test writes scratch `FX_HOME`, `XFX_STATE_HOME` and `XD_STATE_HOME` data
(with `sessions/v2/<child>/child.json` records and XFX session logs carrying
usage rows) and a `harnesses.json` with `subagent-bridge: false`, then drives
the adapter over stdio as an MCP client. It asserts the tool list and
schemas, worker list rows, status lineage, pending questions, steers, route,
lease and worker records, receipts rows and totals equal to the XFX rows, and
the XD worker exit status, verdict and effects; missing sources, unknown
sessions or ids, foreign-version and incomplete child records, a no-session
child, malformed or non-object XD observe output, an empty XD task id, a
wrong-kind XD task, a foreign-version XD state and a record with both a
checkpoint and an outcome are MCP errors. It also asserts the adapter answers
with `subagent-bridge: false` and no `.work/worker-bridge` directory. It never
edits the source checkout or changes usr defaults.
