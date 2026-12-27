# session.observe/v1 golden fixtures

Frozen from the XFX session observation contract (`docs/session-observation.md`
at `64387399298d65823769bf1555e1fda228242666`) and the landed emitter at XFX
`main` `e81fe44705354581b728f1200842a11e1a6f1c9b` (`src/session/observe.xsh`,
emitter commit `e0bd7a74a9c47f8b09932e274bedf9f984c3db5c`). The contract is the
consumer boundary: these documents are the structured records `session-inspect`
consumes through `xfx observe --json`; the tests never scrape XFX checkpoint or
log files. The embedded xd element fixture follows xd `e9fcb1e`
(`xd.xsh observe STORE --jsonl`).

| Fixture | Covers |
| --- | --- |
| `positive.json` | ordered entries, tool call and result, usage/cache fields, skills, lifecycle, allow permission, redactable token |
| `truncated.json` | `truncated: true`, bounded text, digest-only text, worktree workspace |
| `unknown-values.json` | null unknown tokens/fields listed in `unknown`, missing workspace/timestamps, pending ask, retry |
| `aborted.json` | committed vs uncommitted entries, resumed_from lineage, primary/auxiliary/compaction/aborted/interrupted usage, retry/abandoned/interrupted/error/cancelled/stop lifecycle |
| `permissions.json` | allow, deny, ask with allow resolution, pending ask with timeout, guard_reject, stop |
| `code-mode.json` | skill load/invoke, code_mode cell with waits, script origin calls and results |
| `xd-waiting-unknown-effect.json` | embedded xd task identity, waiting signals/deadline/parked, recovery, pending/applied/doubt/unknown/resolved effects |
| `legacy-provenance.json` | read-only legacy FX-compatible session provenance |
| `version-mismatch.json` | unknown major version refused by the consumer |

`CONTRACT.json` records the frozen contract revision, landed emitter revision
and xd revision. The xd task view fixture lives in `../xd/observe.jsonl` because
it is the `xd.xsh observe STORE --jsonl` JSON-line shape, not part of
`session.observe/v1`.
