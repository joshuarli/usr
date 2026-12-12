# Standards reference corpus

The CLI at usr revision `a12914ec9a47b04aa0236191ebf562b29b19b017`, run with Python 3.15.1, produced
[the recorded observations](reference-corpus.jsonl). The cases cover every
subcommand and its help, the canonical standards and their examples, 20
first-parent bases against that revision, and a gate review of
`50cd9f82629ab3464ce9358784164257fbffc0f5` against its parent.

From the repository root, run:

```sh
sh tools/standards/reference-corpus.sh check
```

The runner uses the pinned XSH runtime. It copies the candidate CLI into
a scratch clone of the reference revision under `.work/tmp` and excludes
those files from Git selection. The installed launcher stays unchanged.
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

For a single command, run the pinned XSH binary with
`tools/standards/standards.xsh check` or another subcommand. The candidate
loads the standards relative to the script and examines the caller's Git
repository. Use `manifest --check` or an explicit scratch `--out` while the
installed launcher and native hook still use the Python reference.

The shipped native hook and the harness fallbacks both use
`python3 -I -S ~/.local/bin/standards hook`. The usr-hook release drift
check compares both that launcher and `standards.py` to the pinned release.
USR-189 tracks moving these consumers to an independent reference and
releasing the updated hook so the CLI can switch to XSH.
