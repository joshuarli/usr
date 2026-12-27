# Classification shard contract (coordinator-owned)

Research agents produce **JSON data files** at
`tools/debloat-mac/catalog/<shard>.json`. They do not edit Rust.

## Schema

Top-level array. Each entry:

```json
{
  "id": "com.apple.<label>",
  "disposition": "unknown",
  "mechanism": null,
  "builds": [],
  "qualified": false,
  "provenance": "shard:<name> 2026-12-19",
  "evidence": {
    "kind": "documented",
    "source": "lean.xsh DISABLE_SECTIONS <section> | plist:<key>",
    "detail": "one sentence: what it does, from what you actually saw"
  },
  "capabilities": ["telemetry"],
  "purpose": "one sentence, or null if genuinely unknown"
}
```

## Rules (fail-closed)

- Default `disposition: "unknown"`. **Never** `suppressible` or
  `experimental` — qualification is MAC-7 only.
- `protected` ONLY for security/auth/update/recovery invariants
  (update, keychain, xprotect, gatekeeper, tcc, auth, crash, diagnostics
  retention). Everything else stays `unknown`.
- `evidence.kind`: `documented` only for facts from a plist, the seed,
  or well-known macOS behavior. `inferred` for naming-based guesses.
  `observed` only for facts you verified on the host this session.
- `purpose` must be a fact, not a guess. If unknown, use `null` and say
  so in `detail`. A wrong purpose is worse than an honest `null`.
- `capabilities`: only from the controlled list:
  `telemetry, intelligence, cloud, networking, desktop, hardware,
  media, security, authentication, security-updates, diagnostics,
  filesystem, audio, input, login, spotlight, kernel`.
- Do not invent dependencies. Dependency research is a later pass.
- Every label in your shard file must appear exactly once. Labels not
  in your shard file: leave out (another shard owns them).

## Evidence you may use (read-only, no host changes)

- `grep` the plist for `Program`, `ProgramArguments`, `Label`,
  `MachServices`, `KeepAlive`, `RunAtLoad`, `XPCEnvironment`.
- `usr/host/macos/lean.xsh` sections (DISABLE_SECTIONS / PRESERVE).
- `plutil -p <plist>` for values.
- `launchctl list` / `launchctl print` for running state (read-only).
- General macOS knowledge, marked `inferred` when not plist-verified.

## Output

Write `tools/debloat-mac/catalog/<shard>.json` (array, sorted by id).
Report: entry count, how many protected, how many purpose-null, and any
labels whose plist contradicted your expectation.
