# Coding standards gate

Coding standards live in `~/.agents/standards/*.md`. Each declares the paths, shebangs, and added-line patterns that trigger it, so `standards select` chooses them from the change instead of from model judgment. Apply them once, at completion.

In Claude Code and Codex, a PostToolUse hook (`standards hook`) names each standard the first time an edit in the session triggers it, so you can follow its `## Code` rules while writing. Other harnesses rely on the gate alone. A standard name in backticks, such as `lifecycle-concurrency`, means `~/.agents/standards/<name>.md`.

1. **Select.** Before reporting code changes done, run `standards select --base BASE` in each repository you changed, where `BASE` is the revision before your work (`@{upstream}` when your commits are not pushed yet). It covers those commits plus staged, unstaged, and untracked work; without `--base` it compares against `HEAD` and misses work you already committed. The selector skips deleted files, except paths the repository declares in `.agents/standards.toml`, whose deletion selects their standard. If the change removes another contract document, specification, schema, conformance check or verification wiring, inspect the deleted path and its replacement (`git diff --no-renames --name-status BASE`); apply `executable-contracts` directly if the deletion is not already covered by the selected standards. No output and no such deletion means no standard applies: stop here.
2. **Check in a reviewer.** Commit the work locally and run `standards gate --base BASE`. It selects standards from the committed diff and reports uncommitted paths it excluded on stderr. No output means no committed change triggers a standard; complete any deletion review from step 1 directly. Otherwise it prints the path of a self-contained `brief.md` and the command to retire its detached worktree. Use `--json` for structured output.

   Give one scout-tier reviewer, routed by `orchestrate`, the assigned worktree, a one-line intent, and this instruction: flag unnecessary complexity in the changed scope only when you can show a simpler alternative meeting the same concrete requirements and guarantees. Treat unsupported design preferences as consider at most. If the scout has direct file-reading tools, point it to the brief. Otherwise send the full contents of the brief in the reviewer message, including the committed diff and the selected standards. If the evidence exceeds the message limit, use a scout with direct file-reading tools or review it directly and report the gap in independent review. A response without access to the actual diff is incomplete.

   Run the printed `worktree-retire` command as soon as the reviewer returns, before folding fixes into the reviewed commits. The reviewer returns findings with `file:line`, the rule it breaks, and a class.
   - **must-fix:** a clear violation in lines the change added or touched.
   - **consider:** a subjective improvement, or a violation in nearby code the change did not touch.
   - **skip:** the rule does not apply here, with the reason.

   A delegated worker, a review-only session, or a harness without delegation reads the listed standards and checks the diff directly instead, using the same complexity criterion. Do not select extra standards, commission another review, or run a separate simplification pass for this.
3. **Apply.** Fix must-fix findings that are low-risk and in scope, then rerun the narrowest check that covers the edit. Report consider findings and any must-fix you did not apply, with the reason; do not widen the task to fix code the change did not touch.

A standard binds only the code or contract a change touches. The `executable-contracts` standard also covers removal of a contract or its enforcement; ordinary editorial changes are a skip, not an adoption run. A repository's own instructions win where they are more specific.

Adding or changing a standard: [docs/standards.md](../../../../docs/standards.md).
