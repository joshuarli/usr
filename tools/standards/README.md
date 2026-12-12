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

The runner uses the pinned XSH runtime and executes the reference from a
scratch clone under `.work/tmp`. Each observation records the exit status,
stdout, stderr, and contents of any manifest, hook state, and review artifacts
present after the invocation. It uses a fixed terminal width so argparse
does not wrap the scratch path before the runner replaces it with `$SCRATCH`.
Git's worktree bookkeeping and timestamps are outside the comparison.
Use `record` in place of `check` to regenerate from the pinned Python
revision, and `measure` to time 20 fresh CLI processes running a clean
`select --base` against that same revision.

The shipped native hook and the harness fallbacks both use
`python3 -I -S ~/.local/bin/standards hook`. The usr-hook release drift
check compares both that launcher and `standards.py` to the pinned release.
USR-189 tracks moving these consumers to an independent reference and
releasing the updated hook so the CLI can switch to XSH.
