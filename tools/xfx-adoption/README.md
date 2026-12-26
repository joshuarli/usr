# xfx-adoption

A0 inventory checks for the XFX + XD adoption and harness retirement campaign. The checker validates the frozen corpus and its inventory document; it does not install or run any harness, touch host state, or change production defaults.

## Check

```sh
TMPDIR="$PWD/.work/tmp" sh tools/xfx-adoption/tests/test.sh inventory
```

`inventory.xsh` verifies:

- `docs/xfx-xd-retirement-corpus.json` decodes as schema 1 with 105 unique required consumers and 9 unique gates.
- `docs/verification/xfx-xd-inventory-2026-12-26.md` maps every corpus id exactly once, with the corpus replacement, an owning slice from A0 through A4, an evidence cell, and notes.
- Every backticked `path:line` or `path:start-end` citation in the inventory resolves to a file in the repository and stays within that file's line count.

The test group runs the check against the real repository and against mutated scratch copies that must fail for schema, count, missing row, replacement, slice, missing path, out-of-bounds line, backwards range, duplicate row, non-required consumer or gate, unbalanced backticks, malformed citation, and dot-segment escape.

## Files

- [inventory.xsh](inventory.xsh): checker, invoked directly as `inventory.xsh ROOT [CORPUS] [DOC]` on the pinned XSH runtime.
- [tests/test.sh](tests/test.sh) and [tests/test_inventory.xsh](tests/test_inventory.xsh): `inventory` test group.
- [Inventory document](../../docs/verification/xfx-xd-inventory-2026-12-26.md): frozen consumer inventory and 105-row corpus mapping.

The check is registered as the `xfx-adoption` row in `tools/checks/check_registry.xsh`.
