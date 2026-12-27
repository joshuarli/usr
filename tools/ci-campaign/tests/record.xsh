use harness

const EXPERIMENT = "setup"

## Run set-branch for the usual branch with extra arguments.
proc set_branch(ctx: harness.Ctx, head: Str, extra: List[Str]) -> Result[harness.Cli, Error] {
  harness.invoke(ctx, ["set-branch", "--record", ctx.record.display(), "--experiment", EXPERIMENT, "--name", "exp/setup", "--base", harness.SHA_A, "--head", head] + extra)
}

## Run a command that takes only the record.
proc record_command(ctx: harness.Ctx, command: Str) -> Result[harness.Cli, Error] {
  harness.invoke(ctx, [command, "--record", ctx.record.display()])
}

## Record evidence against the usual branch.
proc record_on_branch(ctx: harness.Ctx, evidence_file: Path) -> Result[harness.Cli, Error] {
  harness.invoke(ctx, ["record-run", "--record", ctx.record.display(), "--experiment", EXPERIMENT, "--attempt", "1", "--run-id", "base-0", "--side", "baseline", "--evidence", evidence_file.display(), "--branch", "exp/setup"])
}

## Start a campaign with the usual experiment and a proposed first attempt.
proc proposed_campaign(ctx: harness.Ctx) -> Result[Unit, Error] {
  harness.init_campaign(ctx)?
  harness.add_experiment(ctx, EXPERIMENT, harness.SHA_A)?
  let _ = harness.propose(ctx, EXPERIMENT, harness.SHA_B, harness.SHA_A, [])?
  Ok()
}

## The status of the attempt with a one-based number.
proc attempt_status(ctx: harness.Ctx, number: Int) -> Result[Str, Error] {
  harness.at_str(harness.attempt_of(ctx, number, EXPERIMENT)?, ["status"])
}

proc test_reattach_does_not_duplicate(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "record-reattach")?
  proposed_campaign(ctx)?
  let target = fp"{ctx.tmp}/evidence-base-0.json"
  var spec = harness.evidence_spec(100.0)
  spec.run_number = 1
  harness.write_evidence(target, spec)?
  let first = harness.record_run(ctx, EXPERIMENT, 1, "base-0", "baseline", target)?
  harness.exited("first record", first, 0)?
  let second = harness.record_run(ctx, EXPERIMENT, 1, "base-0", "baseline", target)?
  harness.exited("second record", second, 0)?
  harness.has("unchanged", second.stdout, "unchanged")?
  harness.eq_int("runs", harness.at_list(harness.attempt_of(ctx, 1, EXPERIMENT)?, ["runs"])?.len(), 1)?
  harness.eq_int("spent_runs", harness.at_int(harness.load_record(ctx)?, ["experiments", "setup", "budget", "spent_runs"])?, 1)?
  harness.finish(ctx)
}

proc test_commands_at_the_same_moment_all_count(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "record-same-moment")?
  harness.init_campaign(ctx)?
  let script = f"{suite.root}/tools/ci-campaign/src/ci_campaign.xsh"
  let names = [f"experiment-{number}" for number in range(8)]
  env ({XSH_MODULE_PATH: f"{suite.root}/tools/sync:{suite.root}/tools/ci-campaign/src"}) {
    let writers = [spawn process.command_argv(suite.xsh, [
      suite.xsh, script, "add-experiment", "--record", ctx.record.display(), "--id", name, "--hypothesis", "h", "--mechanism", "m",
      "--scenario", "s", "--baseline", harness.SHA_A,
    ], stdout: p"/dev/null")? for name in names]
    for writer in writers { harness.eq_int("writer", (wait writer)?.exit_code()?, 0)? }
  }
  harness.eq_json("experiments", harness.at_map(harness.load_record(ctx)?, ["experiments"])?.keys() |> sort(), names)?
  harness.finish(ctx)
}

proc test_side_change_is_rejected(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "record-side-change")?
  proposed_campaign(ctx)?
  let target = fp"{ctx.tmp}/evidence.json"
  var spec = harness.evidence_spec(100.0)
  spec.run_number = 1
  harness.write_evidence(target, spec)?
  let _ = harness.record_run(ctx, EXPERIMENT, 1, "base-0", "baseline", target)?
  let switched = harness.record_run(ctx, EXPERIMENT, 1, "base-0", "candidate", target)?
  harness.exited("side switch " + switched.stdout, switched, 1)?
  harness.has("side change", switched.stdout, "side change")?
  harness.finish(ctx)
}

proc test_pending_run_is_retained_refreshed_and_kept_out_of_decisions(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "record-pending")?
  proposed_campaign(ctx)?
  var running_options = harness.provider_options()
  running_options.gate_status = "in_progress"
  let running = harness.provider_run(ctx, "slow", harness.SHA_A, 100.0, 4242, running_options)?
  let pending_path = fp"{ctx.tmp}/pending.json"
  let pending_collect = harness.collect_provider(ctx, running, pending_path, [], null, null)?
  harness.exited("collect pending", pending_collect, 0)?
  let recorded = harness.record_run(ctx, EXPERIMENT, 1, "slow", "baseline", pending_path)?
  harness.exited("record pending " + recorded.stdout, recorded, 0)?
  harness.has("pending recorded", recorded.stdout, "pending")?
  let _ = harness.collect_side(ctx, EXPERIMENT, 1, "baseline", harness.SHA_A, [100.0, 101.0])?
  let _ = harness.collect_side(ctx, EXPERIMENT, 1, "candidate", harness.SHA_B, [70.0, 71.0, 69.0])?
  let context = record_command(ctx, "context")?
  harness.has("context lists pending", context.stdout, "slow (baseline, screening, pending) provider " + harness.REPO + "/actions/runs/4242/attempts/1")?
  let waiting = harness.decide(ctx, EXPERIMENT, 1, "screening")?
  harness.eq_str("waiting result: " + waiting.stdout, harness.result_of(waiting)?, "pending")?
  harness.eq_str("attempt status", attempt_status(ctx, 1)?, "measured")?
  let finished = harness.provider_run(ctx, "slow-done", harness.SHA_A, 100.0, 4242, harness.provider_options())?
  let done_path = fp"{ctx.tmp}/done.json"
  let finished_collect = harness.collect_provider(ctx, finished, done_path, [], null, null)?
  harness.exited("collect finished", finished_collect, 0)?
  let refreshed = harness.record_run(ctx, EXPERIMENT, 1, "slow", "baseline", done_path)?
  harness.has("refreshed", refreshed.stdout, "refreshed (complete, screening)")?
  let changed = harness.provider_run(ctx, "slow-changed", harness.SHA_A, 10.0, 4242, harness.provider_options())?
  let changed_path = fp"{ctx.tmp}/changed.json"
  let changed_collect = harness.collect_provider(ctx, changed, changed_path, [], null, null)?
  harness.exited("collect changed", changed_collect, 0)?
  let refused = harness.record_run(ctx, EXPERIMENT, 1, "slow", "baseline", changed_path)?
  harness.exited("refused " + refused.stdout, refused, 1)?
  harness.has("fixed once settled", refused.stdout, "fixed once settled")?
  let decided = harness.decide(ctx, EXPERIMENT, 1, "screening")?
  harness.eq_str("decided result: " + decided.stdout, harness.result_of(decided)?, "better")?
  harness.finish(ctx)
}

proc test_frozen_branch_accepts_evidence_but_rejects_head_change(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "record-frozen-branch")?
  proposed_campaign(ctx)?
  let _ = set_branch(ctx, harness.SHA_B, ["--frozen", "true"])?
  let target = fp"{ctx.tmp}/evidence.json"
  var spec = harness.evidence_spec(100.0)
  spec.run_number = 1
  harness.write_evidence(target, spec)?
  let recorded = record_on_branch(ctx, target)?
  harness.exited("record on branch " + recorded.stderr, recorded, 0)?
  let moved = set_branch(ctx, harness.SHA_C, [])?
  harness.exited("move " + moved.stderr, moved, 1)?
  harness.has("frozen", moved.stderr, "frozen")?
  let branch = harness.at(harness.load_record(ctx)?, ["experiments", "setup", "branches", "exp/setup"])?
  harness.eq_str("branch head", harness.at_str(branch, ["head"])?, harness.SHA_B)?
  harness.eq_bool("branch frozen", harness.at_bool(branch, ["frozen"])?, true)?
  harness.finish(ctx)
}

proc test_freeze_preserves_pull_request_metadata(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "record-freeze-pr")?
  harness.init_campaign(ctx)?
  harness.add_experiment(ctx, EXPERIMENT, harness.SHA_A)?
  let created = set_branch(ctx, harness.SHA_B, ["--pr", "41", "--repo-url", "getsentry/sentry", "--parent", "main", "--stack-trunk", "main", "--stack-registered", "true"])?
  harness.exited("create branch " + created.stderr, created, 0)?
  let expected = harness.at(harness.load_record(ctx)?, ["experiments", "setup", "branches", "exp/setup", "pull_request"])?
  for frozen in ["true", "false"] {
    let _ = set_branch(ctx, harness.SHA_B, ["--frozen", frozen])?
    let branch = harness.at(harness.load_record(ctx)?, ["experiments", "setup", "branches", "exp/setup"])?
    harness.eq_json("pull_request after frozen " + frozen, harness.at(branch, ["pull_request"])?, expected)?
    harness.eq_bool("frozen " + frozen, harness.at_bool(branch, ["frozen"])?, frozen == "true")?
  }
  let _ = set_branch(ctx, harness.SHA_B, ["--pr", "42"])?
  harness.eq_int("pr number", harness.at_int(harness.load_record(ctx)?, ["experiments", "setup", "branches", "exp/setup", "pull_request", "number"])?, 42)?
  harness.eq_str("stack trunk", harness.at_str(harness.load_record(ctx)?, ["experiments", "setup", "branches", "exp/setup", "pull_request", "stack_trunk"])?, "main")?
  let _ = set_branch(ctx, harness.SHA_B, ["--clear-pull-request"])?
  let cleared = harness.at(harness.load_record(ctx)?, ["experiments", "setup", "branches", "exp/setup"])?
  harness.check("pull_request cleared", !harness.has_key(cleared, ["pull_request"]))?
  harness.finish(ctx)
}

proc test_branch_move_with_open_attempt_refuses(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "record-branch-move")?
  proposed_campaign(ctx)?
  let _ = set_branch(ctx, harness.SHA_B, [])?
  let target = fp"{ctx.tmp}/evidence.json"
  var spec = harness.evidence_spec(100.0)
  spec.run_number = 1
  harness.write_evidence(target, spec)?
  let _ = record_on_branch(ctx, target)?
  let moved = set_branch(ctx, harness.SHA_C, [])?
  harness.exited("move " + moved.stderr, moved, 1)?
  harness.has("open", moved.stderr, "open")?
  harness.finish(ctx)
}

proc test_status_and_context_resume_brief(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "record-status-context")?
  proposed_campaign(ctx)?
  let status = record_command(ctx, "status")?
  harness.exited("status " + status.stderr, status, 0)?
  let summary = harness.jparse(status.stdout)?
  let open_attempts = harness.at_list(summary, ["experiments", "setup", "open_attempts"])?
  var numbers: List[Any] = []
  for item in open_attempts { numbers = numbers.push(harness.at(item, ["attempt"])?) }
  harness.eq_json("open attempt numbers", numbers, [1])?
  harness.eq_str("lineage", harness.at_str(open_attempts[0], ["lineage"])?, "unverified")?
  let context = record_command(ctx, "context")?
  harness.has("refresh pending", context.stdout, "refresh pending runs")?
  harness.has("attempt proposed", context.stdout, "attempt 1 proposed")?
  harness.finish(ctx)
}

proc test_over_budget_is_flagged_not_enforced(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "record-over-budget")?
  proposed_campaign(ctx)?
  let record = harness.load_record(ctx)?
  let budget = harness.at_map(record, ["experiments", "setup", "budget"])?.set("spent_runs", 99)
  let setup = harness.at_map(record, ["experiments", "setup"])?.set("budget", budget)
  let experiments = harness.at_map(record, ["experiments"])?.set("setup", setup)
  harness.jwrite(ctx.record, harness.with_members(record, {experiments: experiments})?)?
  let status = record_command(ctx, "status")?
  harness.eq_bool("over_budget", harness.at_bool(harness.jparse(status.stdout)?, ["experiments", "setup", "over_budget"])?, true)?
  harness.finish(ctx)
}

proc test_schema_one_record_is_refused(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "record-schema-one")?
  harness.init_campaign(ctx)?
  harness.edit_json(ctx.record, {schema: 1})?
  let status = record_command(ctx, "status")?
  harness.eq_int("status exit", status.code, 2)?
  harness.has("schema 1", status.stderr, "schema 1")?
  harness.finish(ctx)
}

## A composed candidate over the setup and frontend experiments.
type Composed = {repo: Path, base: Str, composed: Str, revision_c: Str}

proc compose(ctx: harness.Ctx) -> Result[Composed, Error] {
  let campaign = harness.git_campaign(ctx, EXPERIMENT)?
  let repo = campaign.repo
  let revision_a = campaign.lineage.a
  let revision_b = campaign.lineage.b
  let revision_c = campaign.lineage.c
  harness.add_experiment(ctx, "frontend", revision_a)?
  harness.accept(ctx, "frontend", repo, revision_a, revision_c, 1)?
  let composed = harness.git_merge(repo, revision_b, revision_c)?
  harness.accept(ctx, EXPERIMENT, repo, revision_a, revision_b, 1)?
  let combined = harness.invoke(ctx, ["combine", "--record", ctx.record.display(), "--experiment", "setup", "--from-experiment", "setup", "--from-experiment", "frontend", "--base", revision_b, "--candidate-rev", composed, "--repo", repo.display()])?
  harness.exited("combine " + combined.stderr, combined, 0)?
  Ok(Composed(repo: repo, base: revision_b, composed: composed, revision_c: revision_c))
}

proc resolve(ctx: harness.Ctx, extra: List[Str]) -> Result[harness.Cli, Error] {
  harness.invoke(ctx, ["resolve-combination", "--record", ctx.record.display(), "--index", "0", "--verdict", "selected"] + extra)
}

proc first_combination(ctx: harness.Ctx) -> Result[Any, Error] {
  let combinations = harness.at_list(harness.load_record(ctx)?, ["combinations"])?
  Ok(combinations[0])
}

proc test_unmeasured_combination_cannot_be_selected(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "combination-unmeasured")?
  let _ = compose(ctx)?
  let bare = resolve(ctx, [])?
  harness.exited("bare resolve " + bare.stderr, bare, 1)?
  harness.has("requires attempt", bare.stderr, "requires --attempt")?
  let stale = resolve(ctx, ["--attempt", "1"])?
  harness.exited("stale resolve " + stale.stderr, stale, 1)?
  harness.has("not composed", stale.stderr, "not the composed candidate")?
  let combination = first_combination(ctx)?
  harness.eq_str("status", harness.at_str(combination, ["status"])?, "proposed")?
  harness.eq_bool("needs_remeasure", harness.at_bool(combination, ["needs_remeasure"])?, true)?
  harness.finish(ctx)
}

proc test_confirmed_composition_is_selected(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "combination-selected")?
  let composed = compose(ctx)?
  harness.accept(ctx, EXPERIMENT, composed.repo, composed.base, composed.composed, 2)?
  let selected = resolve(ctx, ["--attempt", "2"])?
  harness.exited("resolve " + selected.stderr, selected, 0)?
  let combination = first_combination(ctx)?
  harness.eq_str("status", harness.at_str(combination, ["status"])?, "selected")?
  harness.eq_bool("needs_remeasure", harness.at_bool(combination, ["needs_remeasure"])?, false)?
  let confirmed_by = harness.at_map(combination, ["confirmed_by"])?
  harness.eq_int("confirmed_by size", confirmed_by.len(), 2)?
  harness.eq_str("confirmed_by experiment", harness.at_str(combination, ["confirmed_by", "experiment"])?, "setup")?
  harness.eq_int("confirmed_by attempt", harness.at_int(combination, ["confirmed_by", "attempt"])?, 2)?
  harness.finish(ctx)
}

proc test_combination_with_moved_source_is_refused(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "combination-moved-source")?
  let composed = compose(ctx)?
  harness.accept(ctx, EXPERIMENT, composed.repo, composed.base, composed.composed, 2)?
  let moved = harness.git_merge(composed.repo, composed.revision_c, composed.composed)?
  harness.accept(ctx, "frontend", composed.repo, composed.revision_c, moved, 2)?
  let refused = resolve(ctx, ["--attempt", "2"])?
  harness.exited("resolve " + refused.stderr, refused, 1)?
  harness.has("re-verify", refused.stderr, "re-verify")?
  harness.finish(ctx)
}

proc test_rejected_verdict_needs_no_measurement(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "combination-rejected")?
  let _ = compose(ctx)?
  let rejected = harness.invoke(ctx, ["resolve-combination", "--record", ctx.record.display(), "--index", "0", "--verdict", "rejected", "--reason", "composition did not reproduce"])?
  harness.exited("reject " + rejected.stderr, rejected, 0)?
  harness.eq_str("status", harness.at_str(first_combination(ctx)?, ["status"])?, "rejected")?
  harness.finish(ctx)
}

proc test_full_screening_to_confirmation_campaign(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "full-campaign")?
  let campaign = harness.git_campaign(ctx, EXPERIMENT)?
  let revision_a = campaign.lineage.a
  let revision_b = campaign.lineage.b
  let proposed = harness.propose(ctx, EXPERIMENT, revision_b, revision_a, ["--repo", campaign.repo.display()])?
  harness.exited("propose " + proposed.stderr, proposed, 0)?
  let baselines = harness.collect_side(ctx, EXPERIMENT, 1, "baseline", revision_a, [100.0, 101.0, 99.0])?
  let candidates = harness.collect_side(ctx, EXPERIMENT, 1, "candidate", revision_b, [90.0, 91.0, 89.0])?
  let compared = harness.invoke(ctx, ["compare", "--baseline", baselines[0].file.display(), "--candidate", candidates[0].file.display()])?
  harness.exited("compare " + compared.stdout, compared, 0)?
  let screened = harness.decide(ctx, EXPERIMENT, 1, "screening")?
  harness.eq_str("screening result", harness.result_of(screened)?, "better")?
  harness.eq_str("accepted after screening", harness.accepted_of(ctx, EXPERIMENT)?, revision_a)?
  let registered = harness.register(ctx, EXPERIMENT, 1, [])?
  harness.exited("register", registered, 0)?
  let _ = harness.collect_side(ctx, EXPERIMENT, 1, "baseline", revision_a, [102.0, 98.0, 100.0])?
  let _ = harness.collect_side(ctx, EXPERIMENT, 1, "candidate", revision_b, [92.0, 88.0, 90.0])?
  let confirmed = harness.decide(ctx, EXPERIMENT, 1, "confirmation")?
  harness.eq_str("confirmation result: " + confirmed.stdout, harness.result_of(confirmed)?, "better")?
  harness.eq_str("accepted after confirmation", harness.accepted_of(ctx, EXPERIMENT)?, revision_b)?
  harness.eq_str("attempt status", attempt_status(ctx, 1)?, "accepted")?
  let status = record_command(ctx, "status")?
  harness.eq_json("open attempts", harness.at(harness.jparse(status.stdout)?, ["experiments", "setup", "open_attempts"])?, [])?
  harness.finish(ctx)
}

proc test_relabeled_raw_dump_is_refused_by_the_collector(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "full-relabeled")?
  let provider = harness.provider_run(ctx, "once", harness.SHA_A, 60.0, 100, harness.provider_options())?
  let first = harness.collect_provider(ctx, provider, fp"{ctx.tmp}/first.json", [], null, null)?
  harness.exited("first collect", first, 0)?
  for label in ["101", "102"] {
    let relabeled = harness.collect_provider(ctx, provider, fp"{ctx.tmp}/{label}.json", [], label, null)?
    harness.exited("relabeled " + label + " " + relabeled.stdout, relabeled, 2)?
    harness.has("names no run " + label, relabeled.stderr, "names no run")?
  }
  harness.finish(ctx)
}

proc test_skipped_tests_cannot_win_against_executed_tests(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "full-skipped-tests")?
  proposed_campaign(ctx)?
  for wall in [100.0, 101.0, 99.0] {
    let number = harness.next_run(ctx)?
    let provider = harness.provider_run(ctx, f"b{number}", harness.SHA_A, wall, number, harness.provider_options())?
    let out = fp"{ctx.tmp}/b{number}.json"
    let collected = harness.collect_provider(ctx, provider, out, [], null, null)?
    harness.exited(f"collect b{number}", collected, 0)?
    let recorded = harness.record_run(ctx, EXPERIMENT, 1, f"b{number}", "baseline", out)?
    harness.exited(f"record b{number}", recorded, 0)?
  }
  for wall in [30.0, 31.0, 29.0] {
    let number = harness.next_run(ctx)?
    var skipped = harness.provider_options()
    skipped.test_conclusion = "skipped"
    let provider = harness.provider_run(ctx, f"c{number}", harness.SHA_B, wall, number, skipped)?
    let out = fp"{ctx.tmp}/c{number}.json"
    let collected = harness.collect_provider(ctx, provider, out, [], null, null)?
    harness.exited(f"collect c{number}", collected, 0)?
    let recorded = harness.record_run(ctx, EXPERIMENT, 1, f"c{number}", "candidate", out)?
    harness.exited(f"record c{number}", recorded, 0)?
  }
  let decided = harness.decide(ctx, EXPERIMENT, 1, "screening")?
  harness.eq_str("decided result: " + decided.stdout, harness.result_of(decided)?, "invalid")?
  harness.has("work did not execute", decided.stdout, "expected work did not execute")?
  harness.finish(ctx)
}

proc main_tests(suite: harness.Suite) -> Int {
  var failures = 0
  failures += harness.report("reattach does not duplicate", test_reattach_does_not_duplicate(suite))
  failures += harness.report("commands at the same moment all count", test_commands_at_the_same_moment_all_count(suite))
  failures += harness.report("side change is rejected", test_side_change_is_rejected(suite))
  failures += harness.report("pending run is retained refreshed and kept out of decisions", test_pending_run_is_retained_refreshed_and_kept_out_of_decisions(suite))
  failures += harness.report("frozen branch accepts evidence but rejects head change", test_frozen_branch_accepts_evidence_but_rejects_head_change(suite))
  failures += harness.report("freeze preserves pull request metadata", test_freeze_preserves_pull_request_metadata(suite))
  failures += harness.report("branch move with open attempt refuses", test_branch_move_with_open_attempt_refuses(suite))
  failures += harness.report("status and context resume brief", test_status_and_context_resume_brief(suite))
  failures += harness.report("over budget is flagged not enforced", test_over_budget_is_flagged_not_enforced(suite))
  failures += harness.report("schema one record is refused", test_schema_one_record_is_refused(suite))
  failures += harness.report("unmeasured combination cannot be selected", test_unmeasured_combination_cannot_be_selected(suite))
  failures += harness.report("confirmed composition is selected", test_confirmed_composition_is_selected(suite))
  failures += harness.report("combination with moved source is refused", test_combination_with_moved_source_is_refused(suite))
  failures += harness.report("rejected verdict needs no measurement", test_rejected_verdict_needs_no_measurement(suite))
  failures += harness.report("full screening to confirmation campaign", test_full_screening_to_confirmation_campaign(suite))
  failures += harness.report("relabeled raw dump is refused by the collector", test_relabeled_raw_dump_is_refused_by_the_collector(suite))
  failures += harness.report("skipped tests cannot win against executed tests", test_skipped_tests_cannot_win_against_executed_tests(suite))
  failures
}

match harness.open_suite(args) {
  Ok(suite) => {
    let failures = main_tests(suite)
    exit if failures == 0 { 0 } else { 1 }
  }
  Err(failure) => {
    eprint f"FAIL: {failure.message}"
    exit 1
  }
}
