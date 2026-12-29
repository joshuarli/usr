# xfx-adoption

A0 inventory checks and the A4 retirement qualification runner for the XFX + XD adoption and harness retirement campaign. The checkers validate the frozen corpus, its inventory document and the per-item retirement evidence table; they do not install or run any harness, touch host state, run live providers, record principal approval, or change production defaults.

## Check

```sh
TMPDIR="$PWD/.work/tmp" sh tools/xfx-adoption/tests/test.sh inventory
```

`inventory.xsh` verifies:

- `docs/xfx-xd-retirement-corpus.json` decodes as schema 1 with 105 unique required consumers and 9 unique gates.
- `docs/verification/xfx-xd-inventory-2026-12-26.md` maps every corpus id exactly once, with the corpus replacement, an owning slice from A0 through A4, an evidence cell, and notes.
- Every backticked `path:line` or `path:start-end` citation in the inventory resolves to a file in the repository and stays within that file's line count.

The test group runs the check against the real repository and against mutated scratch copies that must fail for schema, count, missing row, replacement, slice, missing path, out-of-bounds line, backwards range, duplicate row, non-required consumer or gate, unbalanced backticks, malformed citation, and dot-segment escape.

## Qualify

```sh
TMPDIR="$PWD/.work/tmp" sh tools/xfx-adoption/tests/test.sh qualify
TMPDIR="$PWD/.work/tmp" sh tools/xfx-adoption/tests/test.sh qualify --status
TMPDIR="$PWD/.work/tmp" sh tools/xfx-adoption/tests/test.sh qualify --verify
TMPDIR="$PWD/.work/tmp" sh tools/xfx-adoption/tests/test.sh qualify --lint
TMPDIR="$PWD/.work/tmp" sh tools/xfx-adoption/tests/test.sh qualify --evidence PATH
```

`qualify.xsh` reads `docs/xfx-xd-retirement-corpus.json` and the A4 evidence table [docs/verification/xfx-xd-retirement-2026-12-26.md](../../docs/verification/xfx-xd-retirement-2026-12-26.md). Each row has `ID`, `Status`, `Evidence`, `Date` and `Notes`. It:

- Requires one row for every required corpus consumer (`pass`, `verified`, `fail`, `pending`, `blocked` or `owner-decision`) and every gate `G1`-`G9` (also `deferred` for `G8`, never `verified`), rejects duplicate rows, unknown evidence row ids (unrecognized prefixes), unknown corpus row ids and unknown gate ids, and fails on missing rows.
- Prints one line per required corpus item (`PASS FX-01 ...`, `VERIFIED PI-14 ...`, `PENDING PI-13 ...`, `MISSING ...`, `INVALID ...`), then reports counts per status, the functional qualification total (`functional: Q of 105 required items verified by pass or verified rows; open: N`), the activation line naming the `verified` rows awaiting the principal's G6/G7 decision, and the exact open count (`pending: N of 105 required items not pass or verified`).
- Requires evidence in the form of a backticked `path:line` or `path:start-end` reference, a backticked `check:<id>` naming a check registered in `tools/checks/check_registry.xsh` (through `chk(` or `xsh_check(`, excluding commented lines), and a `YYYY-MM-DD` date on every `pass` and `verified` row; a `verified` row's notes must also name the activation gate `G7`; gate `G2` `pass` also requires a dated `live-check` record and gate `G6`/`G7` `pass` requires a recorded `approval` reference. The runner checks only that the id is registered; whether that check actually backs the row is a review question. Non-`pass` rows may leave the date empty or `-`; any other non-`pass` date must be `YYYY-MM-DD`. Backticked `path:line` citations anywhere in the evidence document must resolve within file bounds.
- A `verified` row separates functional qualification from authorized production activation: its replacement capability is functionally verified with the `pass` evidence bar while retiring the incumbent path or flipping a default awaits the principal's G6/G7 decision. `G1` counts `pass` and `verified` alike, so functional qualification never depends on G7; the principal's approval flips the verified rows to `pass`, and the runner records a failure when verified rows remain after a `G7` pass (exit 1, under `--lint` too).
- Without `--lint`, exits `0` only when all 105 required items are `pass`, gates `G1`-`G5` and `G9` pass, gates `G6` and `G7` pass with recorded principal approval, and gate `G8` is `deferred`.
- Without `--lint`, exits `3` with `pending principal decision` when every item is `pass` or `verified` and the other gates are satisfied but `G6` or `G7` is `owner-decision` (functional qualification complete, activation pending); exits `1` for incomplete, invalid or unverified evidence; exits `2` for usage errors. With `--lint`, exits `0` when every row, citation and check reference is valid and `1` on any evidence error, regardless of pending items.

`--status` prints counts per status, counts per slice group (`FX`, `PI`, `CX`, `CG`, `OB`, `XD`, `SY`) and the gate table instead of the per-item lines; it uses the same exit status. `--verify` runs each check named by a `pass` or `verified` row once through `sh ROOT/sync check --only <id>` and fails the pass and verified rows of any check that exits nonzero or is reported skipped on the host; evidence errors stop verification before any check runs. `--lint` is the evidence-integrity gate the registered `xfx-adoption-qualify` check runs: it exits `0` when every row, citation and check reference is valid and `1` on any evidence error, without requiring every item to pass. `--status`, `--verify` and `--lint` are mutually exclusive. `--evidence PATH` and `--corpus PATH` override the default repository-relative paths.

`test_qualify.xsh` runs synthetic fixtures (all-pass exits 0; missing row, invalid status, pass without evidence, without a backticked `path:line` reference, without a `check:<id>` reference or with an unknown `check:<id>`, missing gate row, `G2` without a live record, `G6` without an approval reference, `G8` not deferred, missing, out-of-bounds or misplaced citation, duplicate row or gate, unknown evidence row id, unknown gate id, invalid non-pass date and malformed stderr prefix fail; a placeholder date on a non-`pass` row is accepted; `G6`/`G7` owner-decision exits 3 with the pending-principal message; `--status` reports counts and gate table; `--verify` against a fake `sync` passes, fails on a nonzero check, fails on a skipped check and executes a shared check once; `--lint` passes with pending rows, accepts an `xsh_check`-registered id, rejects a commented-out id and fails on an evidence error; combined modes exit 2) and then runs the real evidence qualification, exiting with its status. `--tests-only` runs only the synthetic tests; `--evidence`, `--corpus`, `--status`, `--verify` and `--lint` are forwarded to the real evidence run. On the current evidence table the real qualification without `--lint` prints `items: 81 pass, 0 verified, 11 pending, 0 fail, 13 blocked` and `pending: 24 of 105 required items not pass or verified` and exits 1 until every item is `pass` or `verified` (then exit 3 while G6/G7 stay `owner-decision`), while `--lint` exits 0 once every row is valid; the runner is the acceptance harness for the future A4 qualification, not a pass today.

## Files

- [inventory.xsh](inventory.xsh): inventory checker, invoked directly as `inventory.xsh ROOT [CORPUS] [DOC]` on the pinned XSH runtime.
- [qualify.xsh](qualify.xsh): qualification runner, invoked directly as `qualify.xsh ROOT [--status|--verify|--lint] [--evidence PATH] [--corpus PATH]` on the pinned XSH runtime.
- [tests/test.sh](tests/test.sh): runner for the `inventory` and `qualify` test groups.
- [tests/test_inventory.xsh](tests/test_inventory.xsh): `inventory` test group.
- [tests/test_qualify.xsh](tests/test_qualify.xsh): `qualify` synthetic test group (including `--verify` and `--lint` cases) and real evidence check.
- [Inventory document](../../docs/verification/xfx-xd-inventory-2026-12-26.md): frozen consumer inventory and 105-row corpus mapping.
- [Retirement evidence table](../../docs/verification/xfx-xd-retirement-2026-12-26.md): 105 consumer rows and 9 gate rows.

The inventory check, the qualification runner's `--lint` evidence gate (`xfx-adoption-qualify`), and the D6 fixture (`xfx-adoption-d6`) are rows in `tools/checks/check_registry.xsh`.
