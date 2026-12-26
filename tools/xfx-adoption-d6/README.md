# XFX/XD D6 isolated fixture

Offline namespace fixture and test for the D6 controlled pilot inputs frozen in
[the usr D6 evidence doc](../../docs/verification/xd-d6-usr-evidence-2026-12-26.md).

`run.sh [--scenario end-turn|cancel] [NAMESPACE]` builds a disposable namespace
under `<repo>/.work/tmp/` and drives one bounded worker through the real usr
bridge admission path. It uses a scratch HOME, a copied checkout, a scratch Git
repository with one lane worktree, and a fake `xfx acp` stand-in behind the
scratch `$HOME/.local/bin/fx` wrapper. The wrapper answers the current bridge's
`--version` and `hook trust --json` probes and maps `fx acp` to `xfx acp`; the
copied checkout's policy binary digest is pointed at that wrapper only inside
the namespace. The fixture seeds the pinned XSH runtime from the caller's cache
and does not use the network or provider credentials.

`run.sh` prints one JSON summary and writes `summary.json` in the namespace
(by default a fresh directory under `.work/tmp`; the test passes one scratch
directory per case, removed at exit). `test.sh` runs the XSH test under
`.work/tmp`, reading a warm caller XSH cache and sharing
`XSH_PREPARED_CACHE` under `.work/tmp`: it checks the documented session-record
fields, the full admission/settings/receipt record, lease release, candidate
state layout, the cancel path, refusal of namespaces outside `.work/tmp`, and
that the outer scratch HOME, the source policy and harnesses hashes, and the
repository's production bridge state directory (from
`git rev-parse --git-common-dir`) are unchanged.

Requirements: run from the usr repository with `TMPDIR="$PWD/.work/tmp"` (the
test wrapper sets it). The fixture requires `fx`, `fx-worker`, `opencode-go`
and `subagent-bridge` enabled in `harnesses.json`; it never edits the source
checkout or changes usr defaults.
