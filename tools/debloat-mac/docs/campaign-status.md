# Campaign status — macOS userspace atlas and debloat (2026-12-20)

Build under study: macOS 27.2.1 / 26B131, Apple Silicon. All host
inspection read-only except one authorized, restored pilot.

## What is landed

| Phase | Status |
|---|---|
| MAC-0 Foundation | landed — zero-dependency Rust CLI, deterministic JSON |
| MAC-1 Static collectors | landed — bundles, Mach-O (cputype-accurate), dyld cache, XPC |
| MAC-2 Live collectors | landed — launchd, mach services, live state (parse-only) |
| MAC-3 Research catalog | landed — data-driven JSON shards, fail-closed validation |
| MAC-4 Capability graph | landed — typed edges, cycle-safe closure, reconciliation |
| MAC-5 Planner | landed — `plan_capabilities`, profiles, mandatory closure |
| MAC-6 Transaction engine | landed — journaled, incremental persistence, truthful restore |
| MAC-7 Qualification | judge landed; VM leg environment-blocked (see `docs/mac-7-environment.md`) |
| MAC-8 Build diffs/search | landed — diff, rename detection, camelCase search |
| MAC-9 Closeout | this document |

## Corpus (catalog/merged.json)

- 1,611 unique entries, all build-scoped to 27.2.1-26B131
- 216 protected, 135 necessity-optional, 0 suppressible (qualification
  is MAC-7 only), 1,490 with stated purpose
- Sources: 11 launchd shards (898 labels), XPC (458), frameworks (200),
  feature-flag domains (42), 7 vertical slices (Intelligence, iCloud,
  Telemetry, Spotlight, Media, Hardware, Networking, System)
- Slices record configuration semantics — preference keys, MDM
  restrictions, CLI, GUI — with scope and persistence, and state
  limitations honestly (e.g. no master switch for iCloud/Apple
  Intelligence; `mdutil -i off` + launchd for Spotlight; `tmutil`
  for Time Machine only)

## Surfaces

| Surface | Collector | Live denominator |
|---|---|---|
| LaunchAgents / LaunchDaemons | launchd | 487 / 425, 0 errors |
| Dyld shared cache | dyld_cache | 4,113 unique entries |
| Mach services | mach_services | 2,074 unique registrations |
| MobileAsset | mobile_assets | 106 families + 17 descriptors |
| Background tasks | background_tasks | BTM subsystem; per-app store inaccessible (in-process, no public dump API) |
| PrivateFrameworks / Frameworks | static_inventory | 2,496 / 340 |
| XPC | static_inventory | 464 `.xpc` dirs |
| Extensions/plugins | static_inventory | 722 |
| Entitlements | — | pending (no collector) |
| Localization | — | pending (no collector) |

`inventory-all --root <path>` unifies the offline-capable collectors
(launchd, mobile assets, background tasks, mach services) into one
atlas; `tests/offline_inventory.rs` proves it against a fake root.

## Known limitations (explicit)

- **MAC-7 VM leg**: macvm requires build 26C62, ≥16 GiB free, IPSW,
  built binary — this host has 26B131, 7 GiB free, no IPSW. The
  qualification judge is strict and test-proven; no suppression claim
  is made without VM evidence.
- **Absent→enabled restore**: `launchctl` has no public "unset
  override" API; restoring a prior-absent override writes an explicit
  `enabled` entry. Functional state restores; byte-exact absence is
  unachievable through the public API (documented, not bypassed).
- **Necessity-unknown**: ~65% of entries still lack a necessity
  classification; slice research deepens the optional set but the
  long tail of framework/XPC entries is research, not code.
- **Discovery denominators**: countable surfaces are self-referential
  (the walk defines the total). `coverage-report --strict` fails
  until every surface is measured and every record understood.
- **No broad apply**: `apply` acts only on capability-plan selections
  that are qualified for the exact build; currently none are.

## Verification

`cargo test`: 89 tests, 0 failures (release-mode check equivalent
passes via the registered `debloat-mac` suite check).
`inventory-all --root /`: 2,414 records, 0 collector errors.
