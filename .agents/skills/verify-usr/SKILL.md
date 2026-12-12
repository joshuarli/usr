---
name: verify-usr
description: "Verify repository-facing behavior in usr through its tracked CLI tools and safe scratch fixtures."
disable-model-invocation: true
metadata:
  opencode/slash: "true"
  opencode/autoinvoke: "false"
---

# Verify usr

Use this procedure for XSH link reconciliation and repository-level Markdown and skill checks. `dotfiles-health` owns agent setup policy and structural invariants.

## Scope and prerequisites

The link-reconciliation journey runs `sh sync links` in a disposable Git fixture with separate scratch `HOME` and `TARGET` directories under `.work/tmp`. It requires `sh`, `git`, `rg`, `jaq`, and the [XSH bootstrap prerequisites](../../../docs/sync.md#xsh-executor). A cold run fetches the pinned XSH runtime and buildlib modules into `.work/tmp/verify-usr-xsh`. The Markdown audit requires Python 3.

This procedure does not exercise `sync tools`, home sync, platform setup, installed system services, or applications outside this repository.

## Launch and readiness

Run from the repository root. Before creating scratch files, the helper checks that `.work` is ignored by `.git/info/exclude` and rejects `.work` or `.work/tmp` symlinks.

```sh
./.agents/skills/verify-usr/scripts/links-journey.sh
```

The helper creates no server or long-running process.

## Doctor

If the result looks wrong, confirm that the command runs at the `usr` Git root and that `.work` is ignored:

```sh
git rev-parse --show-toplevel
git check-ignore -v .work/tmp/verify-marker
git status --short --branch
```

Check only the `verify-usr.*` fixture directory from this run if the helper is interrupted. Do not remove unrelated scratch directories.

## Repository checks

Let the planner choose the checks for the current changes, then run them:

```sh
sh sync check --plan
sh sync check --changed
```

The plan names each selected check, the changed paths that selected it, checks this host cannot run, and changed paths no check covers. The results record each check's exit code against the tested HEAD and tree; they prove only what each check exercises. Use `python3 -I dotfiles/base/.local/bin/mdtool check --untracked` for a whole-repository Markdown audit.

## Evidence and cleanup

The helper prints the path to a text record under `.work/tmp/verify-usr.*.log`. Read it for the link creation, repeat run status, and preserved destination on conflict.

On success, failure, or interruption after the cleanup trap is installed, the helper removes only its own fixture directory and keeps the evidence file. If interrupted before its first observation, the evidence says no observation was recorded. Each run uses a unique name, so rerunning creates a fresh fixture and prior evidence cannot collide. Do not delete evidence as part of fixture cleanup.

Update this procedure if link planner semantics, its fixture assumptions, `.work` handling, or the repository check commands change.

**The test:** the helper demonstrates linking, repeat-run behavior, and preservation of a conflicting destination, removes its fixture after both outcomes, keeps evidence, and passes on a second run.

**Report:** the journey run, evidence path, observed outcomes, platform, and anything not covered.
