# xfx-adopt

Explicit, opt-in copy-on-first-use adoption of legacy FX sessions from
`$FX_HOME/sessions/v2/<id>/` into the canonical XFX state home
`$XFX_STATE_HOME/sessions/v2/<id>/`. It is never run by `sync`, any default
path, `session-inspect` or `cleanup-sessions`, and it never overwrites, moves or
deletes the legacy store.

```sh
TMPDIR="$PWD/.work/tmp" sh tools/xfx-adopt/run.sh
TMPDIR="$PWD/.work/tmp" sh tools/xfx-adopt/run.sh --json
```

`XFX_STATE_HOME` defaults to `$HOME/.local/state/xfx`; `FX_HOME` defaults to
`$HOME/.fx`. Overrides must be absolute paths without `.` or `..` segments,
must not be the filesystem root, and the two homes may not overlap. A missing
legacy store is a no-op and creates no state home. Relative, overlapping,
symlinked or non-directory roots are refused. Each legacy session directory
must have a safe ID (`[A-Za-z0-9_-]{1,128}`) — other directory names are ignored, not copied — a non-truncated JSON-lines
`log.jsonl` starting with `session_created` for that same ID, and only regular
files or directories; symlinks, active writer locks (`lock` or
`writer-<id>.lock` in either home) and malformed, foreign or truncated logs are
refused.

Every regular file in the session directory except the top-level `lock` is
copied, including `blobs/` and any side files, with mode 0600 in mode 0700
directories. Each copy is verified by SHA-256 against its source before and
after, the source must not change during the copy, files and directories are
fsynced, and the copy is staged in a hidden `.ID.RANDOM.tmp` sibling under the
canonical `sessions/v2` parent before `rename_noreplace` publishes it
atomically. Session IDs are preserved exactly.

Canonical state always wins: an existing canonical directory is never
overwritten. A canonical compact session (`checkpoint.json`, `outcome.json` or
`transcript/`) is reported `already`; an existing canonical `log.jsonl` with
the same digest is `already`, and one with a different digest is `refused`.
An interrupted or failed copy leaves only an unpublished hidden temporary
directory, which the tool removes on failure; a killed activation leaves no
canonical session and a rerun publishes the verified copy.

The output lists per-session `copied`, `already` or `refused` with a reason and
prints a summary. `--json` prints one object with `schema: 1`, `state_home`,
`legacy_home`, `sessions`, `copied`, `already` and `refused`. Exit status is 0
when every legacy session is copied or already present, 1 when any session is
refused or the environment is invalid, and 2 for a usage error.

The legacy store is read-only in place: `$FX_HOME`, `~/.pi`, `~/.codex` and the
XD stores (`XD_STATE_HOME` or `$XDG_STATE_HOME/xd`) are never written, moved or
deleted. XD's own canonical state adoption is xd-owned (`xd/state.xsh`,
`xd docs/design.md#state-home`); usr does not perform it. The boundary and
retention policy are in [XFX and XD state](../../docs/xfx-xd-state.md).

## Tests

```sh
TMPDIR="$PWD/.work/tmp" sh tools/xfx-adopt/tests/test.sh
XFX_REAL_ARTIFACT=/path/to/xfx-darwin-arm64.tar.xz TMPDIR="$PWD/.work/tmp" sh tools/xfx-adopt/tests/test.sh
```

The fixture proves fresh copies with matching digests and private modes while
legacy FX bytes, modes and mtimes stay unchanged; reruns and canonical compact
or identical logs are no-ops; differing canonical logs, corrupt or truncated
logs, symlinks, active locks, read-only targets and invalid paths are refused
with no canonical entry; a stale or interrupted staging directory plus a failed
copy leaves no canonical session and a rerun publishes; default-path adoption
keeps Pi, Codex and XD files untouched; and `session-inspect inspect fx`/
`latest`/`handoff fx`/`scan pi`/`scan codex` plus `cleanup-sessions` keep the
historical stores readable and intact. With `XFX_REAL_ARTIFACT` naming the
pinned archive from `tools/sync/xfx.pin.json`, the test checks its size and
SHA-256, extracts it, adopts a legacy session, and runs the real
`xfx observe --json --session ID` against the canonical state home with an
empty legacy home, asserting `provenance: "legacy"`, `store_root` at the state
home and the migrated messages.

The check is `xfx-adopt` in
[`tools/checks/check_registry.xsh`](../checks/check_registry.xsh).
