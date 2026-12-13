use harness
use jv

## A revision no repository holds: forty letters d.
pure missing_revision() -> Str {
  var text = ""
  for step in range(40) { text += "d" }
  text
}

## The usual campaign: an initialised record and the experiment setup baselined at A.
proc setup_campaign(ctx: harness.Ctx) -> Result[Unit, Error] {
  harness.init_campaign(ctx)?
  harness.add_experiment(ctx, "setup", harness.SHA_A)
}

## The status of the one-based attempt of an experiment.
proc status_of(ctx: harness.Ctx, number: Int, experiment: Str) -> Result[Str, Error] {
  harness.at_str(harness.attempt_of(ctx, number, experiment)?, ["status"])
}

## The lineage status of the one-based attempt of an experiment.
proc lineage_status_of(ctx: harness.Ctx, number: Int, experiment: Str) -> Result[Str, Error] {
  harness.at_str(harness.attempt_of(ctx, number, experiment)?, ["lineage", "status"])
}

## A decoded number as a float.
proc number_value(label: Str, value: Any) -> Result[Float, Error] {
  match jv.number_of(value) {
    null => Err(harness.failure(f"{label}: expected a number"))
    found => Ok(found ?? 0.0)
  }
}

proc test_screening_win_selects_without_advancing(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "decide-screening-win")?
  setup_campaign(ctx)?
  let proposed = harness.propose(ctx, "setup", harness.SHA_B, harness.SHA_A, [])?
  harness.exited("propose", proposed, 0)?
  let _ = harness.screen(ctx, "setup", 1, harness.SHA_A, harness.SHA_B, 100.0, 70.0)?
  harness.eq_str("accepted", harness.accepted_of(ctx, "setup")?, harness.SHA_A)?
  harness.eq_str("attempt status", status_of(ctx, 1, "setup")?, "selected")?
  harness.eq_str("lineage status", lineage_status_of(ctx, 1, "setup")?, "unverified")?
  harness.finish(ctx)
}

proc test_unverified_lineage_cannot_enter_confirmation(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "decide-unverified-lineage")?
  setup_campaign(ctx)?
  let _ = harness.propose(ctx, "setup", harness.SHA_B, harness.SHA_A, [])?
  let _ = harness.screen(ctx, "setup", 1, harness.SHA_A, harness.SHA_B, 100.0, 70.0)?
  let refused = harness.register(ctx, "setup", 1, [])?
  harness.exited("register", refused, 1)?
  harness.has("refusal message", refused.stderr, "lineage is unverified")?
  harness.eq_str("attempt status", status_of(ctx, 1, "setup")?, "selected")?
  harness.finish(ctx)
}

proc test_confirmation_flow_accepts(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "decide-confirmation-flow")?
  let git = harness.git_campaign(ctx, "setup")?
  harness.accept(ctx, "setup", git.repo, git.lineage.a, git.lineage.b, 1)?
  let attempt = harness.attempt_of(ctx, 1, "setup")?
  harness.eq_str("attempt status", harness.at_str(attempt, ["status"])?, "accepted")?
  harness.eq_int("samples_per_side", harness.at_int(attempt, ["confirmation", "samples_per_side"])?, 3)?
  let runs = harness.at_list(attempt, ["runs"])?
  harness.eq_int("run count", runs.len(), 12)?
  for index in range(runs.len()) {
    let phase = if index < 6 { "screening" } else { "confirmation" }
    harness.eq_str(f"phase of run {index}", harness.at_str(runs[index], ["phase"])?, phase)?
    harness.eq_str(f"state of run {index}", harness.at_str(runs[index], ["state"])?, "complete")?
  }
  harness.finish(ctx)
}

proc test_confirmation_without_fresh_runs_is_pending(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "decide-without-fresh-runs")?
  let git = harness.git_campaign(ctx, "setup")?
  let a = git.lineage.a
  let b = git.lineage.b
  let _ = harness.propose(ctx, "setup", b, a, ["--repo", git.repo.display()])?
  let _ = harness.screen(ctx, "setup", 1, a, b, 100.0, 70.0)?
  let registered = harness.register(ctx, "setup", 1, [])?
  harness.exited("register", registered, 0)?
  let result = harness.decide(ctx, "setup", 1, "confirmation")?
  harness.exited("decide", result, 0)?
  harness.eq_str("decision", harness.result_of(result)?, "pending")?
  harness.eq_str("accepted", harness.accepted_of(ctx, "setup")?, a)?
  harness.finish(ctx)
}

proc test_reattached_screening_runs_cannot_confirm(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "decide-reattached-screening")?
  let git = harness.git_campaign(ctx, "setup")?
  let a = git.lineage.a
  let b = git.lineage.b
  let _ = harness.propose(ctx, "setup", b, a, ["--repo", git.repo.display()])?
  let screening = harness.screen(ctx, "setup", 1, a, b, 100.0, 70.0)?
  let registered = harness.register(ctx, "setup", 1, [])?
  harness.exited("register", registered, 0)?
  for recorded in screening {
    let side = recorded.label.split("-")[0]
    let again = harness.record_run(ctx, "setup", 1, recorded.label, side, recorded.file)?
    harness.exited("reattach " + recorded.label + ": " + again.stdout, again, 0)?
    harness.has("reattach unchanged", again.stdout, "unchanged")?
    harness.has("reattach phase", again.stdout, "screening")?
  }
  harness.eq_int("run count", harness.at_list(harness.attempt_of(ctx, 1, "setup")?, ["runs"])?.len(), 6)?
  let result = harness.decide(ctx, "setup", 1, "confirmation")?
  harness.eq_str("decision: " + result.stdout, harness.result_of(result)?, "pending")?
  harness.eq_str("accepted", harness.accepted_of(ctx, "setup")?, a)?
  harness.finish(ctx)
}

proc test_screening_execution_under_a_new_label_is_rejected(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "decide-new-label")?
  let git = harness.git_campaign(ctx, "setup")?
  let a = git.lineage.a
  let b = git.lineage.b
  let _ = harness.propose(ctx, "setup", b, a, ["--repo", git.repo.display()])?
  let screening = harness.screen(ctx, "setup", 1, a, b, 100.0, 70.0)?
  let registered = harness.register(ctx, "setup", 1, [])?
  harness.exited("register", registered, 0)?
  let first = screening[0]
  let replay = harness.record_run(ctx, "setup", 1, "fresh-" + first.label, "baseline", first.file)?
  harness.exited("replay: " + replay.stdout, replay, 1)?
  harness.has("replay message", replay.stdout, "already recorded as " + first.label)?
  harness.finish(ctx)
}

proc test_confirmation_rejects_executions_before_registration(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "decide-before-registration")?
  let git = harness.git_campaign(ctx, "setup")?
  let a = git.lineage.a
  let b = git.lineage.b
  let _ = harness.propose(ctx, "setup", b, a, ["--repo", git.repo.display()])?
  let _ = harness.screen(ctx, "setup", 1, a, b, 100.0, 70.0)?
  let early = fp"{ctx.tmp}/early.json"
  var spec = harness.evidence_spec(70.0)
  spec.head = b
  spec.run_number = 9000
  spec.created = harness.now_iso()?
  harness.write_evidence(early, spec)?
  let registered = harness.register(ctx, "setup", 1, [])?
  harness.exited("register", registered, 0)?
  let refused = harness.record_run(ctx, "setup", 1, "early", "candidate", early)?
  harness.exited("early run: " + refused.stdout, refused, 1)?
  harness.has("early message", refused.stdout, "before confirmation was registered")?
  harness.finish(ctx)
}

proc test_confirmation_uses_the_registered_sample_count(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "decide-registered-sample-count")?
  let git = harness.git_campaign(ctx, "setup")?
  let a = git.lineage.a
  let b = git.lineage.b
  let _ = harness.propose(ctx, "setup", b, a, ["--repo", git.repo.display()])?
  let _ = harness.screen(ctx, "setup", 1, a, b, 100.0, 70.0)?
  let registered = harness.register(ctx, "setup", 1, [])?
  harness.exited("register", registered, 0)?
  let _ = harness.record_side(ctx, "setup", 1, "baseline", [100.0, 101.0, 99.0], a, harness.REPO)?
  let _ = harness.record_side(ctx, "setup", 1, "candidate", [100.0, 99.0, 101.0, 50.0, 50.0, 50.0], b, harness.REPO)?
  let result = harness.decide(ctx, "setup", 1, "confirmation")?
  harness.check("decision is not better: " + result.stdout, harness.result_of(result)? != "better")?
  harness.eq_str("attempt status", status_of(ctx, 1, "setup")?, "not-selected")?
  harness.eq_str("accepted", harness.accepted_of(ctx, "setup")?, a)?
  harness.finish(ctx)
}

proc test_idempotent_repeat_returns_stored_decision(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "decide-idempotent-repeat")?
  let git = harness.git_campaign(ctx, "setup")?
  harness.accept(ctx, "setup", git.repo, git.lineage.a, git.lineage.b, 1)?
  let second = harness.decide(ctx, "setup", 1, "confirmation")?
  harness.exited("second decide", second, 0)?
  harness.eq_str("decision", harness.result_of(second)?, "better")?
  harness.eq_str("accepted", harness.accepted_of(ctx, "setup")?, git.lineage.b)?
  harness.finish(ctx)
}

proc test_finalized_attempt_accepts_no_runs(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "decide-finalized-attempt")?
  let git = harness.git_campaign(ctx, "setup")?
  harness.accept(ctx, "setup", git.repo, git.lineage.a, git.lineage.b, 1)?
  let extra = fp"{ctx.tmp}/evidence-sneaky.json"
  var spec = harness.evidence_spec(300.0)
  spec.head = git.lineage.b
  spec.run_number = 9001
  harness.write_evidence(extra, spec)?
  let refused = harness.record_run(ctx, "setup", 1, "sneaky-0", "candidate", extra)?
  harness.exited("sneaky run: " + refused.stdout, refused, 1)?
  harness.has("refusal message", refused.stderr, "accepted")?
  harness.eq_str("attempt status", status_of(ctx, 1, "setup")?, "accepted")?
  harness.finish(ctx)
}

proc test_candidate_evidence_cannot_certify_another_revision(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "decide-cannot-certify")?
  setup_campaign(ctx)?
  let _ = harness.propose(ctx, "setup", harness.SHA_B, harness.SHA_A, [])?
  let wrong = fp"{ctx.tmp}/evidence-wrong.json"
  var spec = harness.evidence_spec(70.0)
  spec.head = harness.SHA_A
  spec.run_number = 5
  harness.write_evidence(wrong, spec)?
  let result = harness.record_run(ctx, "setup", 1, "cand-0", "candidate", wrong)?
  harness.exited("record: " + result.stdout, result, 1)?
  harness.has("message", result.stdout, "cannot certify")?
  harness.finish(ctx)
}

proc test_relabeled_provider_execution_is_one_sample(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "decide-relabeled-execution")?
  setup_campaign(ctx)?
  let _ = harness.propose(ctx, "setup", harness.SHA_B, harness.SHA_A, [])?
  let target = fp"{ctx.tmp}/evidence-base-0.json"
  var spec = harness.evidence_spec(100.0)
  spec.run_number = 9
  harness.write_evidence(target, spec)?
  let first = harness.record_run(ctx, "setup", 1, "base-0", "baseline", target)?
  harness.exited("first record", first, 0)?
  for label in ["base-1", "base-2"] {
    let replay = harness.record_run(ctx, "setup", 1, label, "baseline", target)?
    harness.exited("replay " + label + ": " + replay.stdout, replay, 1)?
    harness.has("replay message " + label, replay.stdout, "already recorded as base-0")?
  }
  harness.finish(ctx)
}

proc test_evidence_with_relabeled_identity_is_rejected(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "decide-relabeled-identity")?
  setup_campaign(ctx)?
  let _ = harness.propose(ctx, "setup", harness.SHA_B, harness.SHA_A, [])?
  let target = fp"{ctx.tmp}/evidence-forged.json"
  var spec = harness.evidence_spec(100.0)
  spec.run_number = 9
  harness.write_evidence(target, spec)?
  let provider = harness.at_map(harness.jread(target)?, ["provider"])?
  harness.edit_json(target, {provider: provider.set("run_id", "999")})?
  let result = harness.record_run(ctx, "setup", 1, "base-0", "baseline", target)?
  harness.exited("record: " + result.stdout, result, 1)?
  harness.has("message", result.stdout, "does not match its receipts")?
  harness.finish(ctx)
}

proc test_interval_inside_threshold_is_not_a_win(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "decide-interval-threshold")?
  setup_campaign(ctx)?
  let _ = harness.propose(ctx, "setup", harness.SHA_B, harness.SHA_A, [])?
  let _ = harness.record_side(ctx, "setup", 1, "baseline", [100.0, 100.0, 100.0, 102.0, 98.0], harness.SHA_A, harness.REPO)?
  let _ = harness.record_side(ctx, "setup", 1, "candidate", [94.0, 94.0, 94.0, 78.0, 110.0], harness.SHA_B, harness.REPO)?
  let result = harness.decide(ctx, "setup", 1, "screening")?
  let report = harness.jparse(result.stdout)?
  harness.eq_str("result", harness.at_str(report, ["result"])?, "inconclusive")?
  let detail = harness.at(report, ["detail"])?
  let improvement = harness.at_float(detail, ["improvement"])?
  let threshold = harness.at_float(detail, ["threshold"])?
  harness.check(f"improvement {improvement} is at least the threshold {threshold}", improvement >= threshold)?
  let first = harness.at_list(detail, ["improvement_interval"])?[0]
  let low = number_value("interval low", first)?
  harness.check(f"interval low {low} is below the threshold {threshold}", low < threshold)?
  harness.eq_str("accepted", harness.accepted_of(ctx, "setup")?, harness.SHA_A)?
  harness.finish(ctx)
}

proc test_exact_kind_with_an_empty_side_is_invalid(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "decide-exact-empty-side")?
  setup_campaign(ctx)?
  let _ = harness.propose(ctx, "setup", harness.SHA_B, harness.SHA_A, [])?
  let _ = harness.record_side(ctx, "setup", 1, "candidate", [70.0], harness.SHA_B, harness.REPO)?
  let result = harness.invoke(ctx, ["decide", "--record", ctx.record.display(), "--experiment", "setup", "--attempt", "1", "--kind", "exact"])?
  harness.exited("decide: " + result.stdout + result.stderr, result, 1)?
  harness.has("message", result.stdout, "at least one complete sample")?
  harness.finish(ctx)
}

proc test_refused_confirmation_writes_nothing(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "decide-refused-writes-nothing")?
  setup_campaign(ctx)?
  let _ = harness.propose(ctx, "setup", harness.SHA_B, harness.SHA_A, [])?
  let before = ctx.record.read_text()?
  let refused = harness.decide(ctx, "setup", 1, "confirmation")?
  harness.exited("decide: " + refused.stdout, refused, 1)?
  harness.eq_str("record text", ctx.record.read_text()?, before)?
  harness.finish(ctx)
}

proc test_kind_typo_is_rejected(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "decide-kind-typo")?
  setup_campaign(ctx)?
  let result = harness.invoke(ctx, ["decide", "--record", ctx.record.display(), "--experiment", "setup", "--attempt", "1", "--kind", "wall-time"])?
  harness.exited("decide: " + result.stdout, result, 2)?
  harness.finish(ctx)
}

## One side of the late evidence of a rejected attempt.
type LateSide = {side: Str, head: Str, number: Int}

proc test_stale_base_is_rejected_and_retained(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "stale-base-retained")?
  let git = harness.git_campaign(ctx, "setup")?
  let a = git.lineage.a
  let b = git.lineage.b
  let c = git.lineage.c
  harness.accept(ctx, "setup", git.repo, a, b, 1)?
  let stale = harness.propose(ctx, "setup", c, a, ["--repo", git.repo.display(), "--hypothesis", "improve y"])?
  harness.exited("stale propose: " + stale.stdout, stale, 1)?
  harness.has("stale message", stale.stderr, "is not the accepted revision")?
  let rejected = harness.attempt_of(ctx, 2, "setup")?
  harness.eq_str("rejected status", harness.at_str(rejected, ["status"])?, "rejected-stale")?
  harness.eq_str("base_revision", harness.at_str(rejected, ["base_revision"])?, a)?
  harness.eq_str("candidate_revision", harness.at_str(rejected, ["candidate_revision"])?, c)?
  harness.eq_str("accepted", harness.accepted_of(ctx, "setup")?, b)?
  harness.finish(ctx)
}

proc test_rejected_lineage_cannot_be_promoted_by_later_commands(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "stale-rejected-lineage")?
  let git = harness.git_campaign(ctx, "setup")?
  let a = git.lineage.a
  let b = git.lineage.b
  let c = git.lineage.c
  harness.accept(ctx, "setup", git.repo, a, b, 1)?
  let stale = harness.propose(ctx, "setup", c, b, ["--repo", git.repo.display()])?
  harness.exited("stale propose: " + stale.stdout, stale, 1)?
  harness.has("stale message", stale.stderr, "not a descendant")?
  let lineage = harness.at_map(harness.attempt_of(ctx, 2, "setup")?, ["lineage"])?
  harness.eq_int("lineage member count", lineage.len(), 5)?
  harness.eq_str("lineage status", harness.at_str(lineage, ["status"])?, "rejected")?
  harness.eq_str("lineage base", harness.at_str(lineage, ["base"])?, b)?
  harness.eq_str("lineage candidate", harness.at_str(lineage, ["candidate"])?, c)?
  harness.eq_str("lineage repo", harness.at_str(lineage, ["repo"])?, git.repo.display())?
  let wanted = "candidate " + c + " is not a descendant of base " + b + " in " + git.repo.display()
  harness.eq_str("lineage detail", harness.at_str(lineage, ["detail"])?, wanted)?
  let evidence = fp"{ctx.tmp}/late.json"
  let sides = [LateSide(side: "baseline", head: b, number: 7000), LateSide(side: "candidate", head: c, number: 7001)]
  for late in sides {
    var spec = harness.evidence_spec(50.0)
    spec.head = late.head
    spec.run_number = late.number
    harness.write_evidence(evidence, spec)?
    let attached = harness.record_run(ctx, "setup", 2, late.side + "-late", late.side, evidence)?
    harness.exited("attach " + late.side + ": " + attached.stdout, attached, 1)?
    harness.has("attach message " + late.side, attached.stderr, "rejected-stale")?
  }
  let commands = [
    harness.decide(ctx, "setup", 2, "screening")?,
    harness.register(ctx, "setup", 2, [])?,
    harness.decide(ctx, "setup", 2, "confirmation")?,
  ]
  for command in commands {
    harness.exited("later command: " + command.stdout + command.stderr, command, 1)?
    harness.has("later command message", command.stderr, "rejected-stale")?
  }
  harness.eq_str("attempt status", status_of(ctx, 2, "setup")?, "rejected-stale")?
  harness.eq_json("attempt runs", harness.at(harness.attempt_of(ctx, 2, "setup")?, ["runs"])?, [])?
  harness.eq_str("accepted", harness.accepted_of(ctx, "setup")?, b)?
  harness.finish(ctx)
}

proc test_rebuilt_candidate_gets_a_new_attempt(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "stale-rebuilt-candidate")?
  let git = harness.git_campaign(ctx, "setup")?
  let a = git.lineage.a
  let b = git.lineage.b
  let c = git.lineage.c
  harness.accept(ctx, "setup", git.repo, a, b, 1)?
  let _ = harness.propose(ctx, "setup", c, b, ["--repo", git.repo.display()])?
  let rebuilt = harness.git_merge(git.repo, b, c)?
  harness.accept(ctx, "setup", git.repo, b, rebuilt, 3)?
  harness.eq_str("attempt 2 status", status_of(ctx, 2, "setup")?, "rejected-stale")?
  harness.eq_str("vals.txt", fp"{git.repo}/vals.txt".read_text()?, "50 1\n")?
  harness.finish(ctx)
}

proc test_unresolvable_revision_stays_unverified(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "stale-unresolvable-revision")?
  let git = harness.git_campaign(ctx, "setup")?
  let result = harness.propose(ctx, "setup", missing_revision(), git.lineage.a, ["--repo", git.repo.display()])?
  harness.exited("propose: " + result.stderr, result, 0)?
  let lineage = harness.at(harness.attempt_of(ctx, 1, "setup")?, ["lineage"])?
  harness.eq_str("lineage status", harness.at_str(lineage, ["status"])?, "unverified")?
  harness.has("lineage detail", harness.at_str(lineage, ["detail"])?, "could not be checked")?
  harness.eq_str("attempt status", status_of(ctx, 1, "setup")?, "proposed")?
  harness.finish(ctx)
}

proc test_rebase_flag_is_removed(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "stale-rebase-flag")?
  setup_campaign(ctx)?
  let result = harness.propose(ctx, "setup", harness.SHA_C, harness.SHA_A, ["--rebase"])?
  harness.exited("propose: " + result.stderr, result, 2)?
  harness.has("message", result.stderr, "rebase")?
  harness.finish(ctx)
}

proc test_branch_evaluates_stale_work_as_independent_family(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "stale-branch-family")?
  let git = harness.git_campaign(ctx, "setup")?
  let a = git.lineage.a
  let b = git.lineage.b
  let c = git.lineage.c
  harness.accept(ctx, "setup", git.repo, a, b, 1)?
  let result = harness.propose(ctx, "setup", c, a, ["--repo", git.repo.display(), "--as-branch", "setup-y"])?
  harness.exited("propose: " + result.stderr, result, 0)?
  harness.eq_str("branch accepted", harness.accepted_of(ctx, "setup-y")?, a)?
  harness.eq_str("branch lineage status", lineage_status_of(ctx, 1, "setup-y")?, "verified")?
  harness.eq_str("accepted", harness.accepted_of(ctx, "setup")?, b)?
  harness.finish(ctx)
}

proc main_tests(suite: harness.Suite) -> Int {
  var failures = 0
  failures += harness.report("screening win selects without advancing", test_screening_win_selects_without_advancing(suite))
  failures += harness.report("unverified lineage cannot enter confirmation", test_unverified_lineage_cannot_enter_confirmation(suite))
  failures += harness.report("confirmation flow accepts", test_confirmation_flow_accepts(suite))
  failures += harness.report("confirmation without fresh runs is pending", test_confirmation_without_fresh_runs_is_pending(suite))
  failures += harness.report("reattached screening runs cannot confirm", test_reattached_screening_runs_cannot_confirm(suite))
  failures += harness.report("screening execution under a new label is rejected", test_screening_execution_under_a_new_label_is_rejected(suite))
  failures += harness.report("confirmation rejects executions before registration", test_confirmation_rejects_executions_before_registration(suite))
  failures += harness.report("confirmation uses the registered sample count", test_confirmation_uses_the_registered_sample_count(suite))
  failures += harness.report("idempotent repeat returns stored decision", test_idempotent_repeat_returns_stored_decision(suite))
  failures += harness.report("finalized attempt accepts no runs", test_finalized_attempt_accepts_no_runs(suite))
  failures += harness.report("candidate evidence cannot certify another revision", test_candidate_evidence_cannot_certify_another_revision(suite))
  failures += harness.report("relabeled provider execution is one sample", test_relabeled_provider_execution_is_one_sample(suite))
  failures += harness.report("evidence with relabeled identity is rejected", test_evidence_with_relabeled_identity_is_rejected(suite))
  failures += harness.report("interval inside threshold is not a win", test_interval_inside_threshold_is_not_a_win(suite))
  failures += harness.report("exact kind with an empty side is invalid", test_exact_kind_with_an_empty_side_is_invalid(suite))
  failures += harness.report("refused confirmation writes nothing", test_refused_confirmation_writes_nothing(suite))
  failures += harness.report("kind typo is rejected", test_kind_typo_is_rejected(suite))
  failures += harness.report("stale base is rejected and retained", test_stale_base_is_rejected_and_retained(suite))
  failures += harness.report("rejected lineage cannot be promoted by later commands", test_rejected_lineage_cannot_be_promoted_by_later_commands(suite))
  failures += harness.report("rebuilt candidate gets a new attempt", test_rebuilt_candidate_gets_a_new_attempt(suite))
  failures += harness.report("unresolvable revision stays unverified", test_unresolvable_revision_stays_unverified(suite))
  failures += harness.report("rebase flag is removed", test_rebase_flag_is_removed(suite))
  failures += harness.report("branch evaluates stale work as independent family", test_branch_evaluates_stale_work_as_independent_family(suite))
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
