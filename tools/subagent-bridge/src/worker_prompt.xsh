##! What a worker is told: its scope, its proof and how to end.

use json_record as records
use orchestration
use session_record
use worker_record

const GOAL = "The brief's acceptance proof is the goal: keep working until it is met or a listed stop condition truly applies. Resolve ambiguity from the brief, code, or repository conventions; that ambiguity is not a stop condition. A needed commit, missing scratch directory, slow command, or recoverable tool error is not a blocker. Stopping early without a named stop condition from the brief counts as an incomplete run."

pure trailer(target: session_record.Target) -> Str {
  let provider = if target.executor == .Codex { "openai" } else { target.provider ?? "" }
  f"When committing, add a Co-Authored-By trailer naming exactly the admitted provider/model id from this record: \"Co-Authored-By: {provider}/{target.model}\". Never substitute a self-described model name."
}

pure commit_rule() -> Str {
  f"You may commit your work on the current branch of this worktree (Conventional Commits, explaining why) and {orchestration.LANE_PUSH_PERMISSION}; do not amend or rewrite commits that existed at admission, merge, rebase, switch branches, add dependencies, clean worktrees, or edit outside writable paths."
}

## The prompt of a worker's first turn, which a continuation repeats because its model may have lost it.
export pure text(job: worker_record.Job) -> Str {
  let session = job.session
  let scope = session.scope
  let saved = records.object(records.field(job.record, "scope")) ?? {}
  let scout = session.tier == "scout"
  let writable = if scope.writable_paths == [] { "NONE: READ ONLY" } else { scope.writable_paths.join(", ") }
  let delegation = match session.target.executor {
    session_record.Pi => [
      "You may delegate at most one generation to equal-or-weaker typed tiers within the assigned worktree and scope.",
      "A nested child may not delegate again; never launch a new subagent-bridge CLI/MCP session yourself.",
    ]
    session_record.Fx => []
    session_record.Xfx => []
    session_record.Codex => if scout {
      ["Use bridge_scout tools to inspect the actual files. Never claim a shell command ran; report only tool output you observed.",
       "You are a leaf worker: do not spawn subagents."]
    } else {
      ["You are a leaf worker: do not spawn subagents.",
       "Before other work, call create_goal with the required acceptance proof as its objective. Mark the goal complete only when that proof is met; a listed stop condition ends the run with the goal still active."]
    }
  }
  [
    "You execute a single scoped task using the pinned tier model. The parent harness coordinates.",
    f"Tier: {session.tier}. Task: {records.text(job.record, "task") ?? ""}",
    f"Use only worktree {session.cwd} at base revision {scope.base_revision}",
    f"Writable paths: {writable}",
    f"Required acceptance proof: {records.text(saved, "acceptance_proof") ?? ""}",
    f"Attempt limit: {records.integer(saved, "attempt_limit") ?? 1}. Stop on: {scope.stop_on}",
    @delegation,
    if scout { "Do not commit, switch branches, merge, push, add dependencies, or edit outside writable paths." } else { commit_rule() },
    trailer(session.target),
    GOAL,
    "Stop if blocked or if the requirements demand more scope. Do not broaden the task.",
    "A slow or still-running required command is not a blocker: run it detached, poll its log until it exits, and never end your turn while a required command is still running.",
    "Rerun a command once after an environmental failure such as a toolchain crash or interruption before reporting it as a blocker.",
    "Return a PROOF RECORD instead of a summary: changed paths; exact commands, exit codes and decisive output;",
    "file:line evidence for research; and explicit unverified cases and blockers. Never invent a passing check.",
    "End with exactly one final line: `ACCEPTANCE: met` only when every required acceptance command ran and passed, otherwise `ACCEPTANCE: not met`.",
    "When acceptance is not met, put `STOPPED_ON: <the stop condition, quoted verbatim from the scope's stop_on>` immediately before that final line.",
  ].join("\n")
}

## The same prompt for a new Pi session, whose own instructions describe interactive work.
export pure pi_text(job: worker_record.Job) -> Str {
  [
    "You are the normal implementation worker for usr/orchestrate, not the orchestrator.",
    "Work only inside this Git worktree and the assigned write boundary.",
    text(job),
  ].join("\n")
}
