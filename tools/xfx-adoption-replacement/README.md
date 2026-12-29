# XFX replacement-configuration qualification fixture

Offline namespace fixture and test for the replacement configuration that
[the FX-18 row](../../docs/verification/xfx-xd-retirement-2026-12-26.md)
records: the retirement branch leaves no enabled worker route, so this check
qualifies, in isolation and without changing source defaults, the
configuration that replaces FX, Pi and Codex with the pinned XFX worker route
and the XD durable lane.

`test.sh` and `run.sh` are the narrow pinned-runtime bootstraps (`bootstrap/xsh-run`);
`replacement_inputs.xsh` resolves the inputs in XSH: the XFX and XD source
checkouts (`XFX_SRC`, default `~/repos/xfx`; `XD_SRC`, default
`~/repos/laputa-systems/xd`), the pinned XFX release archive (`XFX_REAL_ARTIFACT`,
default `$XFX_SRC/out/xfx-<target>.tar.xz`) and the XFX XMCP module tree
(`XFX_MODULES` or the installed payload/dev cache). `test.sh` runs `test.xsh`,
which skips with a diagnostic when the checkouts or the archive are absent so
the offline suite stays green elsewhere, and otherwise drives `run.sh NAMESPACE`
over a disposable empty namespace under `<repo>/.work/tmp/`.

`run.sh NAMESPACE` runs `fixture.xsh` over an existing empty namespace directory
under `<repo>/.work/tmp/` (create one with `mkdir -p .work/tmp/name` to debug by
hand); the fixture resolves its inputs the same way.

The fixture installs the verified pinned archive as `xfx` in the namespace
`$HOME/.local/bin`, puts `fx`, `pi` and `codex` trap executables beside it that
record any invocation and exit 99, uses a scripted loopback provider upstream
for the turns and the fixture agent-mail hub, and drives the real bridge CLI
over a copied checkout whose `harnesses.json` enables `xfx`, `xfx-worker`,
`opencode-go` and `subagent-bridge` while `fx`, `fx-worker`, `pi`, `codex`,
`codex-bridge-worker` and `xfx-subscription` stay off. It proves:

- the branch's `harnesses.json` keeps the retired switches off and ships no
  enabled worker route; only the isolated copy enables it;
- the pinned archive matches `tools/sync/xfx.pin.json` by size and SHA-256 and
  reports its pinned version;
- the worker admission plan of the worker tier carries no FX, Codex or Pi
  route (`model-check` reports `primary.backend: xfx`);
- turn 1 runs the real `xfx acp` through the bridge's supervisor and proxy, a
  scripted shell tool call commits `src/replacement.txt`, the turn ends
  `succeeded` with `acceptance_claim: met`, `reason: end_turn`, verified
  termination, receipt usage 300/30 and the lease released;
- the first resume triggers automatic threshold compaction
  (`compaction: {auto: true, threshold_bytes: 32768}` in the isolated worker
  profile): the log gains a `turn_compacted` record carrying one
  `purpose: "compaction"` usage row, `xfx observe --json` projects the
  `compaction` marker and `summary` entries plus the compaction usage row, and
  the receipt usage (100/14) includes the summarizer tokens;
- the second resume's settled pending record exceeds `MAX_LOG` with the active
  segment, sealing `segments/000001.jsonl`: the active segment stays within
  512 KiB, `seq` is continuous across segments, the raw-file usage sums and
  `xfx observe --json` usage sums both equal the tokens the scripted upstream
  reported (500 prompt, 58 output over 4 primary and 2 compaction rows), and
  the last receipt again carries the compacted turn outcome (100/14);
- `subagent-bridge xd-run` and `xd-drive` admit and drive the XD lane on a
  second lane worktree against the real `xd_driver` and canonical XD store,
  advancing the generation and releasing the lease;
- the trap log never appears, `command -v fx/pi/codex` resolves to the traps,
  no other worker PATH directory holds an `fx`, `pi` or `codex` executable,
  and the outer HOME, production bridge journal and source checkout stay
  unchanged.

Requirements: run from the usr repository with `TMPDIR="$PWD/.work/tmp"`
(the test wrapper sets it). It never edits the source checkout or changes usr
defaults.
