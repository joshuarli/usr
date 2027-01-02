+++
name = "slim-bookkeeping"
summary = "Keep only authoritative inputs, decisions, contracts and irreproducible evidence; derive metadata and views instead of committing them."

review_deletions = true

[[trigger]]
paths = ["closure.json","closure*.xsh","inventory.json","inventory.tsv","inventory*.xsh","source-tree.tsv","receipt.json","receipt*.xsh","receipts/","roadmap.md","handoff.md","/fleet/loc/","/fleet/dependencies/","!vendor/","!node_modules/","!fixtures/","!testdata/"]

[[trigger]]
paths = ["*.json","*.jsonl","*.toml","!vendor/","!node_modules/","!fixtures/","!testdata/"]
content = ['"(line_count|byte_count|file_count|total_lines|total_bytes|lines|bytes)"[ \t]*:']

[examples]
match = ["dev/n6/native-compile/closure.json", "dev/n6/native-compile/closure_lib.xsh", "compat/inventory/source-tree.tsv", "receipts/run-1/result.json", "docs/roadmap.md", "fleet/loc/v1/index.json", { path = "build/manifest.json", text = '"line_count": 42' }]
skip = ["src/math.rs", "vendor/closure.json", "fixtures/inventory.json", "testdata/receipt.json", { path = "config.json", text = '"sha256": "abc"' }]
+++

# Slim Bookkeeping

Git is for source, specifications and meaningful state, not a transcript of
what the software can already tell us.

## Code

- **Persist facts once.** Keep authoritative inputs, immutable pins, decisions,
  acceptance contracts and evidence that cannot be reconstructed. Do not store
  source line counts, byte counts, file counts, aggregate totals, repeated
  revision fields or progress percentages merely for bookkeeping. Measure or
  compute them when asked. Keep sizes and counts when a named resource budget,
  protocol, external format or acceptance criterion actually requires them.
- **Identify content by content.** Use the smallest sufficient immutable
  revision, tree identity or digest for the actual input scope. A count is not
  an identity. If one digest suffices, do not track a per-file manifest.
  Include paths, modes and other inputs in the identity when they affect
  behavior; retain stronger digests where a trust boundary requires them.
  A same-size semantic edit must change a content identity.
- **Derived views are disposable.** Generate inventories, reachability graphs,
  dashboards, status summaries and other projections on demand. Cache outside
  version control only when useful, keyed by all relevant input and generator
  identities. Do not require a refresh commit when the authoritative source
  changes. A checked-in derived artifact needs a concrete consumer or offline
  availability requirement that cannot be met more simply.
- **Reference evidence, do not copy it.** Keep the smallest sufficient
  qualification record and immutable references to its inputs and required raw
  evidence. Preserve independent oracles, exact protected test identities and
  outcomes, required historical measurements and security or compliance
  evidence. A digest authenticates bytes; it does not make them retrievable.
  Prove required data remains available to the verifier, including offline
  and historical replay where promised, before removing a copy.
- **One work ledger.** Keep decisions, prerequisites, acceptance and resolution
  in their authoritative records. Derive readiness and progress. Roadmaps and
  handoffs explain direction and consequential context; they are not parallel
  queues or append-only activity diaries. Git already records change history.
- **Delete the machinery too.** Remove redundant fields from generators,
  readers, schemas, validators, refresh workflows and documentation together.
  Do not introduce a new service, dashboard, schema or bookkeeping system to
  track the removal of bookkeeping. Prefer existing checks and ordinary Git
  plumbing.

**The test:** a same-size source edit changes the input identity; a real
contract or evidence change remains visible; derived state can be regenerated
from pinned inputs without a refresh commit; and the existing consumer still
works with the removed data absent. Apply the tests relevant to the change.
Do not weaken acceptance or delete an independent oracle to make a diff small.

## Adoption

Audit tracked manifests, generated inventories, receipts, roadmaps and work
records in scope. Inspect their actual readers and verification boundaries.
Remove unconsumed and reproducible fields or files first, then consolidate
duplicate representations. Keep historical evidence retrievable and migrate
consumers before retiring required formats. Prefer deletion over compression
or a new storage system. Report net simplification and any remaining required
exceptions; do not create a permanent audit ledger.
