# Standards CLI

The installed `standards` launcher resolves its checkout and runs
`tools/standards/standards.xsh` with the pinned XSH runtime. Claude Code,
Codex and `usr-hook` invoke the launcher directly for fallback. The native
hook verifies the manifest against the Markdown files before selecting rules.

Trigger regexes in `content` and `shebang` must use syntax shared by XSH and
the Rust regex engine in `usr-hook`. Python-only constructs such as look-around
and backreferences are no longer supported. There is no Python fallback.
`standards manifest`, `standards manifest --check` and `standards hook` exit 2
and name the standard and pattern if compilation fails. Valid patterns outside
the native fast path still run through XSH.

Run `standards check` to test the current examples and, inside a repository,
its `.agents/standards.toml` declarations ([repository declarations](../../docs/standards.md#repository-declarations)),
then `standards manifest` after changing a standard. `sh tools/standards/declared-test.sh`
tests how declarations select standards. The registered `standards-manifest` check verifies
the checked-in manifest even on hosts without Cargo. Run
`sh dotfiles/xsh-test.sh standards-native` to compare the native binary with
the XSH CLI and test invalid patterns. The cases that need the native binary
are skipped, with the reason printed, when `USR_HOOK_BIN` is unset and
`cargo --version` fails because the host has no usable toolchain; a usable
cargo whose build fails still fails the suite.

## Deletion review

Standards may opt in with `review_deletions = true` in their frontmatter. `select` and `gate` match deleted paths against their path-only triggers, without reading removed blobs or treating deleted lines as added content. The edit hook and native manifest retain their existing-file semantics. The gate includes the committed deletion in its normal diff evidence. Other standards retain their historical selection behavior.

## Reference corpus

The CLI at usr revision `a12914ec9a47b04aa0236191ebf562b29b19b017`, run with Python 3.15.1, produced
[the recorded observations](reference-corpus.jsonl). The cases cover every
subcommand and its help, the canonical standards and their examples, 20
first-parent bases against that revision, and a gate review of
`50cd9f82629ab3464ce9358784164257fbffc0f5` against its parent.

From the repository root, run:

```sh
sh tools/standards/reference-corpus.sh check
```

`check` skips with a notice in a shallow clone, which lacks the recorded history.
The runner uses the pinned XSH runtime. It copies the candidate CLI into
a scratch clone of the reference revision under `.work/tmp` and excludes
those files from Git selection. It runs a copy of the current launcher outside the clone so the historical
launcher remains available for comparison.
Each of the 59 observations records the exit or signal status,
stdout, stderr, and contents of any manifest, hook state, and review artifacts
present after the invocation. It uses a fixed terminal width so argparse
does not wrap the scratch path before the runner replaces it with `$SCRATCH`.
The interrupt cases send SIGINT and SIGTERM when Git starts collecting
the review diff and require removal of the incomplete worktree.
Git's worktree bookkeeping and timestamps are outside the comparison.
Use `record` in place of `check` to regenerate from the pinned Python
revision. After `perf-gate-ready` succeeds, use `measure` for 20 interleaved
Python and XSH runs of a clean `select --base` against that revision.
Discard the medians if `perf-gate-ready -1` fails immediately afterward.
