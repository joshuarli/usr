use harness
use pyjson

type Compared = {code: Int, report: Any}

type Pair = {baseline: Path, candidate: Path}

type Verdict = {compare_ok: Bool, campaign_ok: Bool, output: Str}

proc pyjson_text(value: Any) -> Str {
  pyjson.dumps_compact(value) ?? "?"
}

proc pair_setup(ctx: harness.Ctx) -> Result[Pair, Error] {
  let baseline = fp"{ctx.tmp}/baseline.json"
  let candidate = fp"{ctx.tmp}/candidate.json"
  var first = harness.evidence_spec(600.0)
  first.head = harness.SHA_A
  first.run_number = 1
  harness.write_evidence(baseline, first)?
  var second = harness.evidence_spec(540.0)
  second.head = harness.SHA_B
  second.run_number = 2
  harness.write_evidence(candidate, second)?
  Ok(Pair(baseline: baseline, candidate: candidate))
}

proc compare(ctx: harness.Ctx, files: Pair, extra: List[Str]) -> Result[Compared, Error] {
  let res = harness.invoke(ctx, ["compare", "--baseline", files.baseline.display(), "--candidate", files.candidate.display()] + extra)?
  let report = harness.jparse(res.stdout)?
  let _ = harness.at_map(report, [])?
  Ok(Compared(code: res.code, report: report))
}

proc test_identical_shape_compares(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "compare-identical-shape")?
  let files = pair_setup(ctx)?
  let cmp = compare(ctx, files, [])?
  harness.eq_int("compare exit: " + pyjson_text(cmp.report), cmp.code, 0)?
  harness.eq_bool("comparable", harness.at_bool(cmp.report, ["comparable"])?, true)?
  harness.eq_json("delta_s", harness.at_float(cmp.report, ["delta_s"])?, -60.0)?
  harness.finish(ctx)
}

proc test_bare_numbers_are_not_comparable(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "compare-bare-numbers")?
  let files = pair_setup(ctx)?
  harness.jwrite(files.baseline, {wall_s: 100})?
  harness.jwrite(files.candidate, {wall_s: 70})?
  let cmp = compare(ctx, files, [])?
  harness.eq_int("compare exit", cmp.code, 1)?
  harness.eq_bool("comparable", harness.at_bool(cmp.report, ["comparable"])?, false)?
  var found = false
  for item in harness.at_list(cmp.report, ["incomplete"])? {
    match item.require(Str) {
      Ok(text) => {
        if "schema 3" in text { found = true }
      }
      Err(_) => {}
    }
  }
  harness.check("incomplete mentions schema 3", found)?
  harness.finish(ctx)
}

proc test_same_provider_execution_is_not_a_comparison(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "compare-same-provider")?
  let files = pair_setup(ctx)?
  var spec = harness.evidence_spec(540.0)
  spec.head = harness.SHA_B
  spec.run_number = 1
  harness.write_evidence(files.candidate, spec)?
  let cmp = compare(ctx, files, [])?
  harness.eq_int("compare exit", cmp.code, 1)?
  harness.check("differing holds observation", "observation" in harness.at_strs(cmp.report, ["differing"])?)?
  harness.finish(ctx)
}

proc with_work(target: Path, changes: Map[Any]) -> Result[Unit, Error] {
  let value = harness.jread(target)?
  let work = harness.with_members(harness.at(value, ["work"])?, changes)?
  harness.edit_json(target, {work: work})
}

proc test_shards_treatment_requires_identical_executed_tests(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "compare-shards")?
  let files = pair_setup(ctx)?
  harness.edit_json(files.candidate, {shards: "7"})?
  var cmp = compare(ctx, files, ["--allow-differing", "shards"])?
  harness.eq_int("first compare exit", cmp.code, 1)?
  harness.check("differing holds shards", "shards" in harness.at_strs(cmp.report, ["differing"])?)?
  let tests: Map[Any] = {count: 3, digest: "tests-1"}
  for target in [files.baseline, files.candidate] {
    with_work(target, {tests: tests})?
  }
  cmp = compare(ctx, files, ["--allow-differing", "shards"])?
  harness.eq_int("second compare exit: " + pyjson_text(cmp.report), cmp.code, 0)?
  harness.finish(ctx)
}

proc test_selection_treatment_requires_correctness_oracle(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "compare-selection")?
  let files = pair_setup(ctx)?
  harness.edit_json(files.candidate, {selection: "sel-2"})?
  var cmp = compare(ctx, files, ["--allow-differing", "selection"])?
  harness.eq_int("first compare exit", cmp.code, 1)?
  harness.check("differing holds selection", "selection" in harness.at_strs(cmp.report, ["differing"])?)?
  let oracle: Map[Any] = {oracle: "full-suite-diff", passed: true}
  with_work(files.candidate, {correctness: oracle})?
  cmp = compare(ctx, files, ["--allow-differing", "selection"])?
  harness.eq_int("second compare exit: " + pyjson_text(cmp.report), cmp.code, 0)?
  harness.finish(ctx)
}

## Whether compare and the campaign accept the same pair; the campaign admits three candidate runs and decides.
proc verdicts(ctx: harness.Ctx, change: Map[Any], treatments: List[Str], repo: Str) -> Result[Verdict, Error] {
  harness.init_campaign(ctx)?
  harness.add_experiment(ctx, "setup", harness.SHA_A)?
  var declared: List[Str] = []
  var allowed: List[Str] = []
  for treatment in treatments {
    declared = declared + ["--treatment", treatment]
    allowed = allowed + ["--allow-differing", treatment]
  }
  let proposed = harness.propose(ctx, "setup", harness.SHA_B, harness.SHA_A, declared)?
  harness.exited("propose", proposed, 0)?
  let baselines = harness.record_side(ctx, "setup", 1, "baseline", [100.0, 101.0, 99.0], harness.SHA_A, harness.REPO)?
  var admitted = true
  var candidates: List[Path] = []
  for wall in [70.0, 71.0, 69.0] {
    let number = harness.next_run(ctx)?
    let target = fp"{ctx.tmp}/candidate-{number}.json"
    var spec = harness.evidence_spec(wall)
    spec.head = harness.SHA_B
    spec.run_number = number
    spec.repo = repo
    harness.write_evidence(target, spec)?
    harness.edit_json(target, change)?
    candidates = candidates.push(target)
    let recorded = harness.record_run(ctx, "setup", 1, f"candidate-{number}", "candidate", target)?
    admitted = recorded.code == 0 and admitted
  }
  let compared = harness.invoke(ctx, ["compare", "--baseline", baselines[0].file.display(), "--candidate", candidates[0].display()] + allowed)?
  let decided = harness.decide(ctx, "setup", 1, "screening")?
  var campaign_ok = false
  if admitted { campaign_ok = harness.result_of(decided)? == "better" }
  Ok(Verdict(compare_ok: compared.code == 0, campaign_ok: campaign_ok, output: compared.stdout + decided.stdout + decided.stderr))
}

proc assert_parity(ctx: harness.Ctx, comparable: Bool, change: Map[Any], treatments: List[Str], repo: Str) -> Result[Unit, Error] {
  let verdict = verdicts(ctx, change, treatments, repo)?
  harness.eq_bool("compare verdict: " + verdict.output, verdict.compare_ok, comparable)?
  harness.eq_bool("campaign verdict: " + verdict.output, verdict.campaign_ok, comparable)
}

proc test_repository(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "compare-parity-repository")?
  assert_parity(ctx, false, {}, [], "other/repo")?
  harness.finish(ctx)
}

proc test_scenario(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "compare-parity-scenario")?
  assert_parity(ctx, false, {scenario: "frontend"}, [], harness.REPO)?
  harness.finish(ctx)
}

proc test_contract(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "compare-parity-contract")?
  assert_parity(ctx, false, {contract_digest: "contract-2"}, [], harness.REPO)?
  harness.finish(ctx)
}

proc test_environment(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "compare-parity-environment")?
  assert_parity(ctx, false, {runner_class: "ubuntu-24.04-x64"}, [], harness.REPO)?
  harness.finish(ctx)
}

proc test_completeness(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "compare-parity-completeness")?
  let change: Map[Any] = {collections: [{endpoint: "jobs", scope: "x", total: 2, rows: 1, complete: false}]}
  assert_parity(ctx, false, change, [], harness.REPO)?
  harness.finish(ctx)
}

proc test_undeclared_treatment(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "compare-parity-undeclared")?
  assert_parity(ctx, false, {cache: "cache-2"}, [], harness.REPO)?
  harness.finish(ctx)
}

proc test_declared_treatment(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "compare-parity-declared")?
  assert_parity(ctx, true, {cache: "cache-2"}, ["cache"], harness.REPO)?
  harness.finish(ctx)
}

proc test_identical(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "compare-parity-identical")?
  assert_parity(ctx, true, {}, [], harness.REPO)?
  harness.finish(ctx)
}

proc main_tests(suite: harness.Suite) -> Int {
  var failures = 0
  failures += harness.report("compare identical shape compares", test_identical_shape_compares(suite))
  failures += harness.report("compare bare numbers are not comparable", test_bare_numbers_are_not_comparable(suite))
  failures += harness.report("compare same provider execution is not a comparison", test_same_provider_execution_is_not_a_comparison(suite))
  failures += harness.report("compare shards treatment requires identical executed tests", test_shards_treatment_requires_identical_executed_tests(suite))
  failures += harness.report("compare selection treatment requires correctness oracle", test_selection_treatment_requires_correctness_oracle(suite))
  failures += harness.report("parity repository", test_repository(suite))
  failures += harness.report("parity scenario", test_scenario(suite))
  failures += harness.report("parity contract", test_contract(suite))
  failures += harness.report("parity environment", test_environment(suite))
  failures += harness.report("parity completeness", test_completeness(suite))
  failures += harness.report("parity undeclared treatment", test_undeclared_treatment(suite))
  failures += harness.report("parity declared treatment", test_declared_treatment(suite))
  failures += harness.report("parity identical", test_identical(suite))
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
