##! The orchestration procedures that generated skills carry while the bridge is on.

## What every worker may push, and what it must not.
export const LANE_PUSH_PERMISSION = "must push the reviewed lane branch before terminal handoff, including blocked work (a push is not acceptance), but never force-push or push another ref"

## How a bridge parent checks pins before it assigns a tier.
export pure pin_check() -> Str {
  r"""
On the bridge path, call `worker_model_check` for the tier you are about to assign: it returns the exact pins, efforts, fallback order and availability. The full table is in `tools/subagent-bridge/README.md`.
""".trim()
}

## How a parent scopes native lanes while the bridge is on.
export pure native_scope() -> Str {
  f"""
**Native lanes are scoped by the parent.** Every native writer needs a worktree, written scope and independent review:

- Create its worktree and branch following [Worktree lifecycle](#worktree-lifecycle). Put its assigned worktree, base revision, writable paths, acceptance proof and stop conditions in the brief.
- Put the worker contract in the brief: commit only on the lane branch and {LANE_PUSH_PERMISSION}; never amend pre-existing commits, merge, rebase, or switch branches; keep working until the acceptance proof is met or a listed stop condition applies; end with a proof record of exact commands, exit codes and decisive output, and a final `ACCEPTANCE: met` or `ACCEPTANCE: not met` line.

**Native-only parents:** Follow the permanent harness exceptions in [references/pins.md](references/pins.md); do not register bridge lanes or invoke its scope checker. The parent checks `git diff --check`, the complete diff against the base revision (including committed changes), untracked paths and the final branch, then verifies the acceptance proof before integrating. Native subagents have no bridge containment.

**Bridge-capable parents:** Native expert and capacity-fallback lanes retain bridge scope registration. With `USR_DELEGATION=native`, this local bookkeeping remains available but provider probes and bridge worker operations are blocked; use `inspect`, `watch` or `cancel` for existing work instead of `worker_status`, which can start a provider fallback. Write the scope as a bridge scope JSON (`base_revision`, `writable_paths`, `acceptance_proof`, `stop_on`). Register it with `subagent-bridge scope-check CWD SCOPE_JSON_FILE BRANCH --register TITLE` and name the returned lane ID and the worktree in the brief. When it finishes, from the repository run `subagent-bridge scope-check --lane ID`. It reports changed and out-of-scope paths since `base_revision` and whether HEAD stayed on the lane, and exits 1 when either fails. Then review the diff as for any worker.
""".trim()
}

## How a bridge parent runs workers.
export pure bridge_procedure() -> Str {
  f"""
## The bridge

**Bridge-path parents only.** Native-only parents skip this section.

Use the MCP tools `worker_model_check`, `worker_start`, `worker_status`, `worker_resume`, `worker_rollback`, `worker_steer`, `worker_reply`, `worker_handoff`, `worker_cancel`, or the `subagent-bridge` CLI shim where a harness has no MCP (see `tools/subagent-bridge/README.md`). A worker that asks a question appears in `worker_status.pending_questions` with an ID, reason and body; answer it with `worker_reply` using that ID. Do not cancel a worker to avoid a question, and do not grep its transcript. `worker_status.tool` names a live descendant command and its age; a long tool call is activity, not a stall. If the owning MCP client restarted, `worker_handoff` rebinds the persisted job only after verifying the recorded owner process is gone.

Create a clean worktree following [Worktree lifecycle](#worktree-lifecycle), call `worker_model_check`, then `worker_start`. The schema enforces the scope's shape; the judgment is yours: `acceptance_proof` is a named command with its expected result (or a source file:line for research), `attempt_limit` is 1 unless one same-scope correction is justified, and `stop_on` covers ambiguity, scope expansion, new dependencies, contract changes, and unavailable proof.

**Admission is not completion.** Bridge workers do not deliver native harness notifications. Run the `watch` command that `worker_start` returns as a background task, so the harness wakes you when the worker ends; never end a turn on an admitted worker without one. The default idle threshold is 45 minutes. A live descendant tool call is reported as `tool running` and keeps the watch waiting; treat a stall report as evidence only when `worker_status.tool` is null. Then read `worker_status`. Never restart a worker merely because the parent lost its notification. For a reviewed same-scope correction, `worker_resume` may add up to two lifetime attempts with `extend_attempts` and `extension_reason`. State `incomplete` means the worker exited without a final `ACCEPTANCE: met`; treat it as unaccepted work, not success. For unmet acceptance, check `stopped_on` and `stop_condition_valid` against the assigned stop conditions. It reports the actual backend, model, thinking/effort, changed paths, out-of-scope changes, and whether HEAD stayed pinned. Require exact commands, exit codes and decisive output; prose is only a claim.

The parent independently reviews `git diff --check`, the diff against `base_revision` (including commits) and untracked paths once. Verify requested behavior, permitted scope, imports and obvious regressions before integrating. An optional single `worker_resume` correction may touch only the same files, without increasing the attempt budget. Otherwise park or reject. Scouts never commit; other workers may commit on their lane branch and {LANE_PUSH_PERMISSION}. Workers never merge, switch branches, or clean worktrees.
""".trim()
}

## How a bridge parent treats provider fallback and unclear runs.
export pure bridge_fallback() -> Str {
  r"""
## Provider fallback and ambiguous runs

**The bridge owns provider fallback on bridge-path parents only.** `worker_status` switches only along the tier's admitted routes, only before edits and with unambiguous termination, and admitted sessions keep their recorded models. Never start a replacement worker yourself: a task failure, rejected acceptance check, or changed path is not a provider failure. A session whose `attention` is `needs_attention` (any `blocked_*` state) or `unknown` needs you to inspect the session and worktree before deciding anything; do not launch a second paid worker over it. Check `pending_steer` and `last_steer` before retrying steering. Cancellation acknowledgement is not proof of termination; wait until `watch` or `inspect` shows the run gone. The scope check is Git-based; ignored files and host writes are not contained.
""".trim()
}
