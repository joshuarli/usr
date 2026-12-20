# debloat-mac

Standalone, read-only macOS userspace atlas and capability-driven
configuration tool. No dependency on usr, kache, ish, mactop, or any
personal dotfiles. No Homebrew, no daemon, no host changes by default.

Status: **MAC-0..6, MAC-8 landed; MAC-7 judge implemented, VM leg gated**
(see `docs/mac-7-environment.md`). Classification is data, not code:
`catalog/*.json` shards (981 entries -> 898 unique launchd labels on
27.2.1-26B131; 148 protected, 750 unknown, 0 suppressible — qualification
is MAC-7 only). `cargo test`: 83 tests. `apply` is journaled and
reversible but gated: the capability plan selects, `build_plan`
re-checks disposition/mechanism/qualification, and the journal persists
after every mutation. No broad apply is authorized.

## Invariants

- Read-only by default; `apply` is journaled, verified, and rollback-capable, but only acts on capability-plan selections that are qualified for the exact build.
- SIP, authenticated root, Gatekeeper, XProtect, TCC and security
  updates are never weakened. Protected components are excluded from
  plans by construction (`planner::plan`).
- Unknown is explicit. Collectors never invent purpose, disposition, or
  qualification; unclassified records fail closed.
- Build-scoped: every record carries `27.2.1-26B131`-style build id.
  Qualification never transfers across builds.
- Zero dependencies. Deterministic, sorted, byte-stable JSON output.

## Commands

```sh
cargo run -- inventory --root /System/Library/LaunchAgents --domain user --build 27.2.1-26B131
cargo run -- inventory --root /System/Library/LaunchDaemons --domain system --build 27.2.1-26B131
cargo run -- explain <atlas.json> <id>
cargo run -- plan <atlas.json> minimal-desktop   # read-only proposal only
cargo run -- coverage <atlas.json>
cargo run -- unknown <atlas.json>
cargo run -- catalog-check
cargo test                                        # 83 tests
python3 catalog/merge.py                          # regenerate catalog/merged.json from shards
```

## Live baseline (read-only, this host, 2026-12-19)

macOS 27.2.1 (26B131), arm64:

| Surface | Records | Errors |
| --- | ---: | ---: |
| `/System/Library/LaunchAgents` | 487 | 0 |
| `/System/Library/LaunchDaemons` | 425 | 0 |
| `launchctl list` (user domain) | 527 lines | — |
| `/Library/LaunchDaemons` | 3 | — |
| `~/Library/LaunchAgents` | 9 | — |

Binary `bplist00` parsing (pure Rust, `src/collectors/bplist.rs`) covers
the 116 binary plists in LaunchAgents that XML-only parsing missed.

## Layout

- `src/model.rs` — schema: Record, Atlas, Disposition, Kind, Evidence.
- `src/json.rs` — deterministic JSON write + parse (roundtrip-tested).
- `src/collectors/launchd.rs` — XML + binary plist launchd collector.
- `src/collectors/bplist.rs` — `bplist00` reader.
- `src/collectors/static_inventory.rs` (MAC-1) — bundles, Mach-O magic,
  frameworks, `.xpc`, dyld shared cache; symlink-cycle-safe.
- `src/collectors/live.rs` (MAC-2) — parse-only `launchctl` / login-item /
  MobileAsset parsers (no subprocesses).
- `src/catalog.rs` (MAC-3) — provenance-bearing catalog, fail-closed
  validation, protected floor.
- `src/planner.rs` (MAC-5, read-only form) — profiles, dependency
  closure, protected exclusion.

## Next

MAC-4: reconcile every discovered identity into the capability graph
(`cargo test --test coverage`, `debloat-mac unknown`). MAC-5 full planner
profiles, MAC-6 transaction engine (disposable fixtures only), MAC-7
VM qualification. No profile is ever applied on a working Mac without
separate explicit authorization.
