# Bridge-free execution witness

End-to-end check of the usr XFX/XD adoption retirement
([`docs/verification/xfx-xd-retirement-2026-12-26.md`](../../docs/verification/xfx-xd-retirement-2026-12-26.md))
for the retirement ledger's **BR-06 XD half** (ownership handoff through the XD lease), **BR-09**
(a thin read-only MCP adapter with no bridge execution engine) and **BR-10** (worker reporting
over XFX and XD durable records instead of the bridge).

The witness extracts a **real packaged XFX archive** into a fresh scratch install (the archive
ships `integrations/xd` and its own `xd/` module, so no XD checkout is involved) and drives the
packaged `xfx` with a loopback provider only: no network beyond `127.0.0.1`, no bridge state, and
no `subagent-bridge` on the PATH of the packaged processes or their children.

## Command

```sh
export PATH="$HOME/.local/bin:$PATH"
TMPDIR="$PWD/.work/tmp" sh tools/xfx-adoption-witness/test.sh
```

`test.sh` is the narrow XSH bootstrap: it detects the host triple, sets `XSH_MODULE_PATH` and
execs the pinned runtime from `bootstrap/xsh-runtime.lock` on `test.xsh`.

## The archive and its cache

`dotfiles/xfx_pin.xsh` (shared with the Boss CLI contract check) resolves the archive from the repository pin `tools/sync/xfx.pin.json`
before anything runs: the `assets` entry for this host (`darwin-arm64`, `linux-arm64` or
`linux-x64`) names the release asset, its size and sha256, and the witness downloads
`https://github.com/laputa-systems/xfx/releases/download/<tag>/<name>` when the cached copy in
`$TMPDIR/xfx-adoption-witness/<sha256>-<name>` is absent or does not match the pin. A
downloaded archive is verified against the pinned size and sha256 before it is used; a host
the pin has no asset for prints `skip xfx-adoption-witness: unsupported XSH host: <sysname>
<machine>` and exits 0. The archive must ship `integrations/xd/src/xd_delegate_cmd.xsh`,
`integrations/xd/src/xd_delegate.xsh`, `xd/xd.xsh`, `xd/xd/delegate.xsh`,
`src/entry_subagent.xsh`, `bin/xsh`, `xfx` and `xsht-config.ini`; a pinned archive without
`integrations/xd` and `xd/xd.xsh` fails the witness with the missing package named.
- The MCP adapter is driven with `XD_SRC=<install>/xd` and `XFX_EXEC=<install>/xfx`: the archive's
  own `xd/` directory answers `xd.xsh observe` and `xd.xsh show` under `XSH_MODULE_PATH=<install>/xd`,
  so the witness depends only on the archive bytes, `git` and the loopback provider.
- Every scratch directory (`HOME`, `FX_HOME`, `XFX_STATE_HOME`, `XD_STATE_HOME`, `TMPDIR`, the
  git workspace and the XD store) is created under `TMPDIR` and removed after the run.

## What the scenario drives and asserts

1. **Two scoped children are admitted as XD records.** Parent session A
   (`<install>/xfx ask --provider omlx --model local-model --json --no-save --timeout 90 -- <prompt>`)
   calls `subagent start` twice with `admission` `{writable_paths: ["src/a/"]}` and
   `{writable_paths: ["src/b/"]}`. Both children are admitted as `xd.lease` records (held at epoch
   1, holder and branch recorded, target/base the scratch workspace) and `xd.worker` records
   (running, with the runner pid and start identity), and
   `$FX_HOME/sessions/v2/<id>/child.json` carries worktree, branch, lease, lease_epoch and worker
   fields. `xd.xsh list --all` and `xd.xsh observe --jsonl` see two leases and two workers.
2. **Child one asks the parent a question; child two waits at its first provider request.**
   Child one's first provider request carries the child-only `question` tool schema and the worktree
   admission block; it calls `question` and blocks in child state `question` with a pending question
   id. Child two's first provider request is held open by the loopback provider and the child stays
   `running`. Both detached workers are alive.
3. **The parent is killed with SIGKILL while both children are live.** The `xfx ask` process exits
   by SIGKILL (signal 9); the detached `xd.worker` processes keep running, both children keep their
   states (`question`, `running`), the leases stay held and the worker records stay running. Child
   two's recorded runner process is then suspended with SIGSTOP: it holds its lease and worker
   record but can no longer observe a cancel marker.
4. **A new parent session takes ownership back.** Parent session B (`xfx ask --json --no-save` in
   the same workspace and `FX_HOME`, a new session id) runs `subagent status` on both children
   (both visible with the killed parent A as `owner`), then `subagent answer` for child one's
   pending question: ownership moves to B (`owner = B`) and `owner_history` records one entry naming
   A. `subagent steer` queues a note; the held provider request is released once the note is queued
   (the child executes one `write_file` inside its worktree), and the note arrives in child one's
   next provider request (`Steering note from parent: finish lane one`). `subagent wait` sees child
   one complete: state `completed`, result `child one done`, answered question, one delivered steer,
   the steered write at `<worktree>/src/a/out.txt`. Then `subagent cancel` stops child two: its 3 s
   grace expires and the adapter's compensating stop stops the worker process group by identity
   (`xd_delegate` `cancel-worker`), so the `xd.worker` record ends `done` with verdict `cancelled`
   and outcome phase `stopped` (`stopped: true`, `gone: true`), the `xd.lease` is released (`free`),
   and the child record is `cancelled` with the handoff history.

   The suspension is what makes the cancel take the adapter's compensating stop: on this archive a
   *responsive* child stops its own turn when the cancel marker appears within the 3 s grace
   (`child.cancel` then only releases the lease with `xd_release`), leaving the `xd.worker` record
   to be driven by the next `subagent status`, which records verdict `completed`, phase `exited`,
   exit 0 — the other outcome the XFX packaged fixture accepts. Both are honest XD outcomes; the
   suspended runner exercises the stop-by-identity path the retirement half requires.
5. **Receipts are read through the external MCP interface.** `sh tools/session/records-mcp.sh`
   (`tools/session/records_mcp.xsh`) is driven over stdio JSON-RPC with a real MCP client and
   `XD_SRC=<install>/xd`, `XFX_EXEC=<install>/xfx`, `FX_HOME`, `XFX_STATE_HOME`, `XFX_XD_STORE`:
   - `worker_list` returns the two workers of the workspace with state, owner, parent,
     `owner_history`, worktree, branch, worker reference, worker phase/verdict and usage totals.
   - `worker_status` on child one shows state `completed`, owner B, `owner_history` naming A,
     lineage `{parent: A, relation: "subagent"}`, no pending question, `steers: 1`, route
     `{omlx, child-model, high}`, the free `xd.lease` record (epoch 1) and the `xd.worker` record
     (verdict `completed`, phase `exited`, exit 0).
   - `worker_receipts` on child one returns usage rows identical field-by-field to
     `<install>/xfx observe --json --session <child1>`, totals equal to the sums of those rows and
     equal to the observation's rows, and the `xd.worker` verdict/exit and free lease.
   - `worker_list`, `worker_status` and `worker_receipts` on child two show state `cancelled`, the
     released lease and the `xd.worker` record with verdict `cancelled`, phase `stopped` and task
     phase `done`.
6. **XD store state and bridge-free evidence.** `xd.xsh check` reports `integrity: ok`, the store
   holds two leases (both `free`) and two workers (verdicts `completed` and `cancelled`), and
   `xd.xsh unresolved` is empty. The scratch workspace's `harnesses.json` sets
   `subagent-bridge: false`; no `worker-bridge` state exists in the workspace or scratch `HOME`;
   `subagent-bridge` is not on the PATH the packaged processes ran with
   (`command -v subagent-bridge` fails); and the only child records are XFX's own
   `sessions/v2/<id>/child.json` records.

## What it does not prove

The only network access is the pinned release archive download (or its cache hit under
`TMPDIR`); the run itself uses the loopback provider only. It proves the usr side of the
bridge-free execution witness against the packaged XFX/XD adapter and the read-only MCP
adapter, not live provider behavior or an installed `~/.local/bin` bridge. The ledger rows in
`docs/verification/xfx-xd-retirement-2026-12-26.md` are updated by the campaign owner after review.
