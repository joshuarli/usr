# close-stale-prs

Find, and optionally delete, old remote branches associated with closed PRs. A branch is eligible only when its current tip is the final head of a merged pull request or an ancestor of the default branch; branches without that evidence are preserved. Branch deletion uses `git push --force-with-lease` with the tip OID observed during the snapshot, so GitHub's receive-pack refuses the delete when the branch has advanced; refused branches are reported and left for a later run. `gh` is used for all API reads; `git` is required only for `--delete`. The default behavior is a dry run. It is an XSH tool (`src/close_stale_prs.xsh`) run on the pinned XSH runtime, and is installed on `PATH` as `close-stale-prs` via the launcher `dotfiles/base/.local/bin/close-stale-prs`.

```sh
close-stale-prs
close-stale-prs --delete
```

Run the XSH test suite, which drives the launcher against a stub `gh` and local bare repositories, with:

```sh
sh dotfiles/xsh-test.sh close-stale-prs
```
