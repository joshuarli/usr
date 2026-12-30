##! Experiment tests: the shipped launcher over scratch Git repositories, plus the state machine, decisions and process control.

use contract
use decision
use definition
use gitops
use mersenne
use measure
use records
use report
use snapshot
use state
use stdlib.git
use value

error TestError = Failed(message: Str)

type Run = {code: Int, out: Str, err: Str}

type Experiment = {code: Int, err: Str, report: Any}

const TICK = "\u{60}"
const USAGE_RECORD = r"""{"wall_ms": 12.5, "tokens": {"input_tokens": 3, "output_tokens": 4, "reasoning_tokens": null, "cache_read_tokens": null, "cache_write_tokens": null, "total_tokens": null}, "cost": {"usd": 0.01, "kind": "reported"}, "provenance": "reported", "native": {"input": 3, "output": 4}}"""
const BASIS_EVAL = r"""x=$(sed 's/.*"x": *\([0-9]*\).*/\1/' impl.json)
y=$(sed 's/.*"y": *\([0-9]*\).*/\1/' impl.json)
z=$(cat z.txt)
work=$((x + y + z))
if [ -e slow.txt ]; then work=$((work + 50)); fi
if [ ! -x tool.sh ]; then work=$((work + 50)); fi
printf '{"metrics": {"work": %s, "size": 10}, "cases": ["a", "b"]}\n' "$work"
"""

let source = Path(args[0])
let launcher = fp"{source}/dotfiles/base/.local/bin/experiment"
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?

proc expect(condition: Bool, detail: Str) -> Result[Unit, Error] {
  return Err(TestError.Failed(detail)) when !condition
  Ok()
}

proc eval_script(extra: Str) -> Str {
  "work=$(( $(cat impl.txt) * 10 ))\nprintf '{\"metrics\": {\"work\": %s, \"size\": %s}, \"cases\": [\"a\", \"b\"]" + extra +
    "}\\n' \"$work\" \"$(cat size.txt)\"\n"
}

proc toggled_eval(prologue: Str) -> Str {
  prologue + eval_script("")
}

proc tgit_do(cwd: Path, words: List[Str]) -> Result[Unit, Error] {
  let _ = tgit(cwd, words)?
  Ok()
}

proc tgit(cwd: Path, words: List[Str]) -> Result[Str, Error] {
  let email = "user.email=test@example.com"
  let ran = run.capture --text git -C $cwd -c user.name=Test -c $email @words
  expect(ran.status.success, "git " + words.join(separator: " ") + ": " + ran.stderr.trim())?
  Ok(ran.stdout.trim())
}

proc tgit_optional(cwd: Path, words: List[Str]) -> Result[Str?, Error] {
  let ran = run.capture --text git -C $cwd @words
  if ran.status.success { Ok(ran.stdout.trim()) } else { Ok(null) }
}

proc repository(name: Str, work: Int = 100, size: Int = 10) -> Result[Path, Error] {
  let root = fp"{temp}/{name}"
  root.mkdir(true)?
  tgit_do(root, ["init", "-q"])?
  fp"{root}/impl.txt".write(f"{work}")?
  fp"{root}/size.txt".write(f"{size}")?
  fp"{root}/eval.sh".write(eval_script(""))?
  tgit_do(root, ["add", "."])?
  tgit_do(root, ["commit", "-qm", "initial"])?
  Ok(root)
}

proc commit_all(root: Path, message: Str) -> Result[Unit, Error] {
  tgit_do(root, ["add", "."])?
  tgit_do(root, ["commit", "-qm", message])?
  Ok()
}

proc fixture(command: List[Str] = ["sh", "eval.sh"], samples: Int = 2, timeout: Int = 30, relative: Float = 0.1, variables: Map[Str] = {},
             kind: Str = "exact", origin: Str = "reported", metric: Str = "work", unit: Str = "points", equivalence: Any = {relative: 0.02},
             constrained: Bool = true, paths: List[Str] = ["eval.sh"]) -> Any {
  let found: Any = {schema: 1, id: "fixture", objective: "Reduce fixture work without growing output",
                    metric: {name: metric, unit: unit, direction: "min", kind: kind, source: origin}, improvement: {relative: relative},
                    equivalence: equivalence, samples: samples,
                    evaluate: {command: command, cwd: ".", timeout_seconds: timeout, env: variables},
                    constraints: if constrained { [{name: "size", max: 100}] } else { [] }, cases: {expected: ["a", "b"]},
                    contract: {paths: paths}}
  found
}

proc command(root: Path, words: List[Str]) -> Result[Run, Error] {
  let lock = fp"{temp}/{root.basename()}.measure.lock"
  let ran = cd (root) { run.capture --text env USR_EXPERIMENT_MEASURE_LOCK=$lock sh $launcher @words }?
  Ok(Run(code: ran.status.exit_code()?, out: ran.stdout, err: ran.stderr))
}

proc init(root: Path, doc: Any) -> Result[Path, Error] {
  let file = fp"{root}/experiment.json"
  file.write(json.encode(doc, pretty: true)? + "\n")?
  tgit_do(root, ["add", "experiment.json"])?
  tgit_do(root, ["commit", "-qm", "experiment definition"])?
  let ran = command(root, ["init", "experiment.json"])?
  expect(ran.code == 0, ran.err)?
  Ok(file)
}

proc run_experiment(root: Path, hypothesis: Str) -> Result[Experiment, Error] {
  let ran = command(root, ["run", "--hypothesis", hypothesis, "--json"])?
  expect(ran.out.trim().starts_with("{"), ran.err)?
  Ok(Experiment(code: ran.code, err: ran.err, report: json.decode(ran.out)?))
}

proc status_of(root: Path) -> Result[Any, Error] {
  let ran = command(root, ["status", "--json"])?
  expect(ran.code == 0, ran.err)?
  json.decode(ran.out)
}

proc state_dir_for(root: Path) -> Result[Path, Error] {
  Ok(fp"{gitops.common_dir(root)?}/usr-experiment/fixture")
}

proc text_at(found: Any, key: Str) -> Str {
  value.text_member(found, key) ?? ""
}

proc number_at(found: Any, key: Str) -> Float {
  value.number(value.member(found, key)) ?? -1.0
}

proc same_json(left: Any, right: Any) -> Result[Bool, Error] {
  Ok(value.canonical(left)? == value.canonical(right)?)
}

proc last_of(items: List[Any]) -> Any {
  if items.is_empty() { null } else { items[items.len() - 1] }
}

proc results_of(found: Any) -> List[Str] {
  [text_at(item, "result") for item in value.elements(value.member(found, "attempts"))]
}

proc basis_repository(name: Str) -> Result[Path, Error] {
  let root = repository(name)?
  fp"{root}/impl.json".write("{\"x\":100,\"y\":100}")?
  fp"{root}/z.txt".write("100")?
  fp"{root}/slow.txt".write("slow")?
  fp"{root}/tool.sh".write("#!/bin/sh\n", mode: 420)?
  fp"{root}/eval.sh".write(BASIS_EVAL)?
  commit_all(root, "basis fixture")?
  let _ = init(root, fixture(relative: 0.01))?
  Ok(root)
}

proc checkout(root: Path, name: Str, revision: Str) -> Result[Path, Error] {
  let target = fp"{temp}/{name}"
  tgit_do(root, ["worktree", "add", "--detach", target.display(), revision])?
  Ok(target)
}

proc accept(root: Path, hypothesis: Str) -> Result[Str, Error] {
  let ran = run_experiment(root, hypothesis)?
  expect(ran.code == 0, ran.err)?
  expect(text_at(ran.report, "result") == "better", "expected better: " + text_at(ran.report, "error"))?
  let accepted = text_at(ran.report, "accepted_after")
  expect(tgit(root, ["rev-parse", "refs/experiments/fixture/accepted"])? == accepted, "accepted ref follows the report")?
  Ok(accepted)
}

proc move_to_accepted(root: Path) -> Result[Unit, Error] {
  let ran = command(root, ["context"])?
  expect(ran.code == 0, ran.err)?
  let lines = [line for line in ran.out.lines() if "git checkout --detach" in line]
  expect(lines.len() == 1, "one checkout line")?
  for step in lines[0].split(TICK)[1].split("&&") {
    let words = step.words()
    tgit_do(root, words[1..words.len()])?
  }
  Ok()
}

proc assert_stale_rejected(worker: Path, basis: Str, accepted: Str, paths: List[Str], hypothesis: Str) -> Result[Any, Error] {
  let stale = run_experiment(worker, hypothesis)?
  expect(stale.code == 1, stale.err)?
  let found = stale.report
  expect(text_at(found, "result") == "invalid", "invalid result")?
  expect("does not contain the accepted revision" in text_at(found, "error"), text_at(found, "error"))?
  for item in paths { expect(item in text_at(found, "error"), f"{item} named in the error")? }
  expect(text_at(found, "accepted_after") == accepted, "accepted_after unchanged")?
  expect(tgit(worker, ["rev-parse", "refs/experiments/fixture/accepted"])? == accepted, "accepted ref unchanged")?
  let candidate = value.member(found, "candidate")
  expect(tgit(worker, ["rev-parse", text_at(candidate, "ref")])? == text_at(candidate, "commit"), "candidate ref names its commit")?
  expect(tgit(worker, ["rev-parse", text_at(candidate, "commit") + "^"])? == basis, "candidate sits on its basis")?
  let expected_patch = git.output(worker, ["diff", "--binary", basis, text_at(candidate, "commit")])?
  expect(Path(text_at(candidate, "patch")).read_bytes()? == expected_patch, "retained patch is the basis diff")?
  let recorded = last_of(value.elements(value.member(status_of(worker)?, "attempts")))
  expect(text_at(recorded, "result") == "invalid" and text_at(recorded, "error") == text_at(found, "error"), "attempt recorded invalid")?
  expect(text_at(recorded, "candidate_ref") == text_at(candidate, "ref") and text_at(recorded, "patch") == text_at(candidate, "patch"), "attempt names its candidate")?
  Ok(candidate)
}

proc shipped_definition_is_a_valid_contract() -> Result[Unit, Error] {
  let loaded = definition.from_json(json.decode(fp"{source}/experiments/usr-todo-list.json".read_text()?)?)?
  expect(loaded.metric.kind == "wall_time" and loaded.metric.source == "reported", "metric")?
  expect(loaded.expected == ["todo-list"], "cases")?
  expect(loaded.paths == ["experiments/usr-todo-list.json", "tools/bench/bench.sh", "tools/bench/bench.xsh", "tools/bench/fixtures/backlog.txt",
                          "tools/bench/oracle.xsh", "tools/bench/workload.xsh"], "contract paths " + loaded.paths.join(separator: ","))
}

proc stale_same_file_edit_is_rejected_until_rebuilt_on_accepted() -> Result[Unit, Error] {
  let root = basis_repository("stale-same")?
  let original = tgit(root, ["rev-parse", "HEAD"])?
  let worker = checkout(root, "stale-same-worker", original)?
  fp"{root}/impl.json".write("{\"x\":50,\"y\":100}")?
  let accepted = accept(root, "lower x")?
  fp"{worker}/impl.json".write("{\"x\":100,\"y\":1}")?
  let candidate = assert_stale_rejected(worker, original, accepted, ["impl.json"], "lower y")?
  expect(tgit(worker, ["cat-file", "-p", text_at(candidate, "ref") + ":impl.json"])? == "{\"x\":100,\"y\":1}", "stale candidate content retained")?
  tgit_do(worker, ["checkout", "--", "impl.json"])?
  tgit_do(worker, ["checkout", "--detach", "refs/experiments/fixture/accepted"])?
  fp"{worker}/impl.json".write("{\"x\":50,\"y\":1}")?
  tgit_do(worker, ["commit", "-qam", "lower y on the accepted revision"])?
  let rebuilt = accept(worker, "lower y on accepted")?
  expect(tgit(worker, ["rev-parse", rebuilt + "^"])? == accepted, "rebuilt candidate sits on accepted")?
  expect(tgit(worker, ["cat-file", "-p", rebuilt + ":impl.json"])? == "{\"x\":50,\"y\":1}", "rebuilt content")
}

proc worker_two_accepted_revisions_behind_is_rejected() -> Result[Unit, Error] {
  let root = basis_repository("stale-two")?
  let original = tgit(root, ["rev-parse", "HEAD"])?
  let worker = checkout(root, "stale-two-worker", original)?
  fp"{root}/impl.json".write("{\"x\":50,\"y\":100}")?
  let _ = accept(root, "lower x")?
  move_to_accepted(root)?
  fp"{root}/impl.json".write("{\"x\":40,\"y\":100}")?
  let accepted = accept(root, "lower x again")?
  fp"{worker}/z.txt".write("1")?
  let candidate = assert_stale_rejected(worker, original, accepted, ["impl.json"], "lower z")?
  expect(tgit(worker, ["cat-file", "-p", text_at(candidate, "ref") + ":z.txt"])? == "1", "candidate z")?
  expect(tgit(worker, ["cat-file", "-p", accepted + ":impl.json"])? == "{\"x\":40,\"y\":100}", "accepted impl")
}

proc stale_worker_cannot_restore_a_file_accepted_deleted() -> Result[Unit, Error] {
  let root = basis_repository("stale-delete")?
  let original = tgit(root, ["rev-parse", "HEAD"])?
  let worker = checkout(root, "stale-delete-worker", original)?
  fp"{root}/slow.txt".remove()?
  let accepted = accept(root, "drop the slow path")?
  fp"{worker}/impl.json".write("{\"x\":100,\"y\":1}")?
  let _ = assert_stale_rejected(worker, original, accepted, ["slow.txt"], "lower y")?
  expect(tgit_optional(root, ["rev-parse", "--verify", accepted + ":slow.txt"])? == null, "slow.txt stays deleted")
}

proc stale_worker_cannot_revert_an_accepted_mode_change() -> Result[Unit, Error] {
  let root = basis_repository("stale-mode")?
  let original = tgit(root, ["rev-parse", "HEAD"])?
  let worker = checkout(root, "stale-mode-worker", original)?
  fp"{root}/tool.sh".chmod(493)?
  let accepted = accept(root, "make the tool executable")?
  fp"{worker}/impl.json".write("{\"x\":100,\"y\":1}")?
  let _ = assert_stale_rejected(worker, original, accepted, ["tool.sh"], "lower y")?
  expect(tgit(root, ["ls-tree", accepted, "tool.sh"])?.starts_with("100755 "), "tool.sh stays executable")
}

proc successive_runs_in_one_checkout_follow_the_accepted_revision() -> Result[Unit, Error] {
  let root = basis_repository("successive")?
  fp"{root}/impl.json".write("{\"x\":50,\"y\":100}")?
  fp"{root}/slow.txt".remove()?
  fp"{root}/tool.sh".chmod(493)?
  fp"{root}/notes.txt".write("untracked")?
  let first = accept(root, "lower x, drop the slow path, make the tool executable")?
  move_to_accepted(root)?
  expect(tgit(root, ["rev-parse", "HEAD"])? == first, "HEAD follows accepted")?
  expect(tgit(root, ["status", "--porcelain"])? == "", "clean after moving")?
  fp"{root}/impl.json".write("{\"x\":40,\"y\":100}")?
  let second = accept(root, "lower x again")?
  expect(tgit(root, ["rev-parse", second + "^"])? == first, "second sits on first")?
  expect(tgit(root, ["cat-file", "-p", second + ":impl.json"])? == "{\"x\":40,\"y\":100}", "second impl")?
  expect(tgit(root, ["cat-file", "-p", second + ":notes.txt"])? == "untracked", "untracked file travels")?
  move_to_accepted(root)?
  expect(tgit(root, ["rev-parse", "HEAD"])? == second, "HEAD follows accepted again")?
  expect(tgit(root, ["status", "--porcelain"])? == "", "clean again")
}

proc better_candidate_advances_the_experiment_ref() -> Result[Unit, Error] {
  let root = repository("better")?
  let _ = init(root, fixture())?
  let before = tgit(root, ["rev-parse", "HEAD"])?
  fp"{root}/impl.txt".write("50")?
  let ran = run_experiment(root, "halve the work")?
  expect(ran.code == 0, ran.err)?
  expect(text_at(ran.report, "result") == "better", "better")?
  let metric = value.member(ran.report, "metric")
  expect(number_at(metric, "accepted_median") == 1000.0 and number_at(metric, "candidate_median") == 500.0, "medians")?
  let after = text_at(ran.report, "accepted_after")
  expect(after != before, "accepted moved")?
  expect(tgit(root, ["rev-parse", "refs/experiments/fixture/accepted"])? == after, "ref moved")?
  let candidate = value.member(ran.report, "candidate")
  expect(tgit(root, ["cat-file", "-p", text_at(candidate, "ref") + ":impl.txt"])? == "50", "candidate content")?
  expect(state.kind_of(fp"{text_at(ran.report, "evidence")}/result.json") == "file", "result.json written")?
  let status = status_of(root)?
  expect(text_at(value.member(status, "accepted"), "revision") == after, "status accepted")?
  expect(value.elements(value.member(status, "attempts")).len() == 1, "one attempt")?
  let dir = state_dir_for(root)?
  expect(dir.display().starts_with(root.display() + "/.git/"), "state lives in the Git directory")?
  expect([item for item in fs.children(fp"{dir}/wt", ordered: true)?].is_empty(), "worktrees removed")
}

proc recorded_locked_missing_worktree_is_recovered() -> Result[Unit, Error] {
  let root = repository("locked")?
  let _ = init(root, fixture())?
  let dir = state_dir_for(root)?
  let current = state.load_state(dir)?
  let stale = fp"{dir}/wt/run_stale-candidate"
  tgit_do(root, ["worktree", "add", "--detach", stale.display(), "HEAD"])?
  tgit_do(root, ["worktree", "lock", stale.display()])?
  stale.remove()?
  let _ = state.save_state(dir, {...current, worktrees: current.worktrees + [stale.display()]})?
  fp"{root}/impl.txt".write("50")?
  let ran = run_experiment(root, "recover a recorded worktree")?
  expect(ran.code == 0, ran.err)?
  expect(text_at(ran.report, "result") == "better", "better")?
  expect(!(stale.display() in tgit(root, ["worktree", "list", "--porcelain"])?), "stale worktree pruned")
}

proc usage_record_is_preserved_per_sample_and_attempt() -> Result[Unit, Error] {
  let root = repository("usage")?
  fp"{root}/eval.sh".write(eval_script(", \"usage\": " + USAGE_RECORD))?
  commit_all(root, "usage fixture")?
  let _ = init(root, fixture())?
  fp"{root}/impl.txt".write("50")?
  let ran = run_experiment(root, "preserve usage")?
  expect(ran.code == 0, ran.err + text_at(ran.report, "error"))?
  let expected = json.decode(USAGE_RECORD)?
  let usage = value.member(ran.report, "usage")
  expect(same_json(value.elements(value.member(usage, "candidate"))[0], expected)?, "candidate usage preserved")?
  expect(value.elements(value.member(usage, "accepted")).len() == 2, "one usage per accepted sample")?
  let attempt = value.elements(value.member(status_of(root)?, "attempts"))[0]
  expect(same_json(value.elements(value.member(value.member(attempt, "usage"), "candidate"))[0], expected)?, "attempt usage preserved")
}

proc invalid_usage_marks_the_attempt_invalid() -> Result[Unit, Error] {
  let root = repository("bad-usage")?
  fp"{root}/eval.sh".write(eval_script(", \"usage\": {\"provenance\": \"guess\"}"))?
  commit_all(root, "invalid usage fixture")?
  let _ = init(root, fixture())?
  fp"{root}/impl.txt".write("50")?
  let ran = run_experiment(root, "bad usage")?
  expect(ran.code == 1, ran.err)?
  expect(text_at(ran.report, "result") == "invalid" and "usage.provenance" in text_at(ran.report, "error"), text_at(ran.report, "error"))
}

proc worse_candidate_stays_reachable_and_is_not_accepted() -> Result[Unit, Error] {
  let root = repository("worse")?
  let _ = init(root, fixture())?
  let accepted = tgit(root, ["rev-parse", "HEAD"])?
  fp"{root}/impl.txt".write("150")?
  let ran = run_experiment(root, "try a slower parser")?
  expect(ran.code == 0, ran.err)?
  expect(text_at(ran.report, "result") == "worse" and text_at(ran.report, "accepted_after") == accepted, "worse and unaccepted")?
  expect(tgit(root, ["rev-parse", "refs/experiments/fixture/accepted"])? == accepted, "ref unchanged")?
  let candidate = value.member(ran.report, "candidate")
  expect(tgit(root, ["cat-file", "-p", text_at(candidate, "ref") + ":impl.txt"])? == "150", "worse candidate reachable")?
  expect(state.kind_of(fp"{text_at(ran.report, "evidence")}/result.json") == "file", "result.json written")?
  let context = command(root, ["context"])?
  expect(context.code == 0, context.err)?
  expect("try a slower parser" in context.out and text_at(candidate, "commit") in context.out, "context names the attempt")
}

proc constraint_violation_is_worse() -> Result[Unit, Error] {
  let root = repository("constraint")?
  let _ = init(root, fixture())?
  fp"{root}/impl.txt".write("50")?
  fp"{root}/size.txt".write("200")?
  let ran = run_experiment(root, "trade size for speed")?
  expect(ran.code == 0, ran.err)?
  expect(text_at(ran.report, "result") == "worse", "worse")?
  let violation = value.elements(value.member(ran.report, "constraint_violations"))[0]
  expect(text_at(violation, "name") == "size" and text_at(violation, "reason") == "max", "size max violated")
}

proc evaluator_output_is_invalid(name: Str, line: Str, expected_error: Str?) -> Result[Unit, Error] {
  let root = repository(name)?
  let _ = init(root, fixture(command: ["sh", "-c", f"echo '{line}'"]))?
  let accepted = tgit(root, ["rev-parse", "HEAD"])?
  fp"{root}/impl.txt".write("50")?
  let ran = run_experiment(root, "broken evaluator")?
  expect(ran.code == 1, ran.err)?
  expect(text_at(ran.report, "result") == "invalid", "invalid")?
  if let wanted = expected_error { expect(wanted in text_at(ran.report, "error"), text_at(ran.report, "error"))? }
  expect(tgit(root, ["rev-parse", "refs/experiments/fixture/accepted"])? == accepted, "not accepted")
}

proc missing_metrics_object_is_invalid_and_not_accepted() -> Result[Unit, Error] {
  evaluator_output_is_invalid("no-metrics", r"""{"other": 1}""", null)
}

proc missing_primary_metric_in_an_existing_metrics_object_is_invalid() -> Result[Unit, Error] {
  evaluator_output_is_invalid("no-primary", r"""{"metrics": {"other": 1}, "cases": ["a", "b"]}""", "missing the required primary metric work")
}

proc missing_constraint_metric_is_invalid() -> Result[Unit, Error] {
  evaluator_output_is_invalid("no-constraint", r"""{"metrics": {"work": 500}, "cases": ["a", "b"]}""", "constraint size is missing")
}

proc uncommitted_definition_change_is_rejected() -> Result[Unit, Error] {
  let root = repository("uncommitted")?
  let _ = init(root, fixture())?
  let accepted = tgit(root, ["rev-parse", "HEAD"])?
  fp"{root}/impl.txt".write("80")?
  fp"{root}/experiment.json".write(json.encode(fixture(relative: 0.9), pretty: true)? + "\n")?
  let ran = command(root, ["run", "--hypothesis", "modest improvement", "--json"])?
  expect(ran.code == 2, ran.err)?
  expect("definition differs from the accepted revision" in ran.err, ran.err)?
  expect(tgit(root, ["rev-parse", "refs/experiments/fixture/accepted"])? == accepted, "not accepted")?
  expect(value.elements(value.member(status_of(root)?, "attempts")).is_empty(), "no attempt recorded")
}

proc candidate_change_to_a_frozen_input_is_invalid() -> Result[Unit, Error] {
  let root = repository("frozen")?
  let _ = init(root, fixture())?
  let accepted = tgit(root, ["rev-parse", "HEAD"])?
  let changed = eval_script("").replace("* 10", with: "* 1")
  fp"{root}/eval.sh".write(changed)?
  fp"{root}/impl.txt".write("50")?
  let ran = run_experiment(root, "quietly change the evaluator")?
  expect(ran.code == 1, ran.err)?
  expect(text_at(ran.report, "result") == "invalid", "invalid")?
  expect("frozen evaluation inputs" in text_at(ran.report, "error") and "eval.sh" in text_at(ran.report, "error"), text_at(ran.report, "error"))?
  expect(tgit(root, ["rev-parse", "refs/experiments/fixture/accepted"])? == accepted, "not accepted")?
  expect(tgit(root, ["cat-file", "-p", text_at(value.member(ran.report, "candidate"), "ref") + ":eval.sh"])? == changed.trim(), "candidate keeps the edit")
}

proc baseline_moves_the_contract_and_records_the_change() -> Result[Unit, Error] {
  let root = repository("baseline")?
  let _ = init(root, fixture())?
  let old = status_of(root)?
  fp"{root}/eval.sh".write(eval_script("") + "# a deliberate evaluator change\n")?
  fp"{root}/experiment.json".write(json.encode(fixture(relative: 0.2), pretty: true)? + "\n")?
  tgit_do(root, ["add", "eval.sh", "experiment.json"])?
  tgit_do(root, ["commit", "-qm", "evaluator and policy"])?
  let head = tgit(root, ["rev-parse", "HEAD"])?
  let ran = command(root, ["baseline", "--revision", "HEAD"])?
  expect(ran.code == 0, ran.err)?
  let status = status_of(root)?
  expect(text_at(value.member(status, "accepted"), "revision") == head, "accepted moved")?
  expect(text_at(status, "contract_digest") != text_at(old, "contract_digest"), "digest changed")?
  expect(text_at(last_of(value.elements(value.member(status, "contract_changes"))), "reason") == "baseline", "change recorded")
}

proc fixed_pending(root: Path, spec: definition.Definition, dir: Path, current: state.State, hypothesis: Str, run_id: Str,
                   snapshot: state.Snapshot?, stage: Str?) -> Result[state.State, Error] {
  let attempt = current.next_attempt
  let started: Str = value.now()
  let pending: state.Pending? = state.Pending(run: run_id, attempt: attempt, hypothesis: hypothesis, accepted_before: current.accepted.revision,
                                              candidate: snapshot, contract_digest: current.contract_digest, started_at: started, stage: stage)
  state.save_state(dir, {...current, pending: pending, next_attempt: attempt + 1})
}

proc better_detail() -> decision.Detail {
  decision.Detail(name: "work", unit: "points", direction: "min", kind: "exact", source: "reported", accepted_median: 1000.0,
                  candidate_median: 500.0, change: -500.0, relative_change: -0.5, improvement: 500.0, threshold: 100.0,
                  improvement_interval: [500.0, 500.0], equivalent_within: 20.0)
}

type Staged = {root: Path, spec: definition.Definition, dir: Path, current: state.State, snapshot: state.Snapshot, run_dir: Path}

proc staged_better(name: Str, hypothesis: Str, run_id: Str) -> Result[Staged, Error] {
  let root = repository(name)?
  let _ = init(root, fixture())?
  let spec = definition.load(fp"{root}/experiment.json")?
  let dir = state_dir_for(root)?
  let current = state.load_state(dir)?
  let accepted = current.accepted.revision
  fp"{root}/impl.txt".write("50")?
  let attempt = current.next_attempt
  let snapshot = snapshot.candidate(root, dir, spec.id, accepted, attempt, hypothesis)?
  let run_dir = fp"{dir}/runs/{run_id}"
  run_dir.mkdir(true)?
  let result = records.result_record(spec.id, current.contract_digest, run_id, attempt, hypothesis, accepted, snapshot, "better",
                                     better_detail(), [], null, measure.Samples(accepted: [], candidate: []), run_dir)
  value.write_json(fp"{run_dir}/result.json", result)?
  let pending = fixed_pending(root, spec, dir, current, hypothesis, run_id, snapshot, null)?
  Ok(Staged(root: root, spec: spec, dir: dir, current: pending, snapshot: snapshot, run_dir: run_dir))
}

proc attempts_numbered(current: state.State, attempt: Int) -> List[state.Attempt] {
  [item for item in current.attempts if item.attempt == attempt]
}

proc pending_acceptance_is_finished_exactly_once() -> Result[Unit, Error] {
  let staged = staged_better("pending", "pending acceptance", "run_pending")?
  let root = staged.root
  let snapshot = staged.snapshot
  let attempt = snapshot.ref.split("/")[3].parse_int() ?? 0
  let first = records.reconcile(root, staged.spec, staged.current, staged.dir)?
  expect(first.accepted.revision == snapshot.commit, "accepted follows the recorded better result")?
  expect(tgit(root, ["rev-parse", "refs/experiments/fixture/accepted"])? == snapshot.commit, "ref moved")?
  let recorded = attempts_numbered(first, attempt)
  expect(recorded.len() == 1 and recorded[0].result == "better", "one better attempt")?
  let second = records.reconcile(root, staged.spec, first, staged.dir)?
  expect(attempts_numbered(second, attempt).len() == 1, "reconcile twice records once")
}

proc recovery_acceptance_conflict_is_invalid() -> Result[Unit, Error] {
  let staged = staged_better("conflict", "conflicted acceptance", "run_conflict")?
  let root = staged.root
  let run_dir = staged.run_dir
  let attempt = staged.snapshot.ref.split("/")[3].parse_int() ?? 0
  let accepted = staged.current.accepted.revision
  let tree = tgit(root, ["rev-parse", "HEAD^{tree}"])?
  let other = tgit(root, ["commit-tree", tree, "-p", accepted, "-m", "external accepted move"])?
  tgit_do(root, ["update-ref", "refs/experiments/fixture/accepted", other, accepted])?
  let after = records.reconcile(root, staged.spec, staged.current, staged.dir)?
  let recovered = json.decode(fp"{run_dir}/result.json".read_text()?)?
  expect(text_at(recovered, "result") == "invalid" and "acceptance conflict" in text_at(recovered, "error"), "conflict recorded invalid")?
  expect(after.accepted.revision == accepted, "state keeps the old accepted revision")?
  expect(tgit(root, ["rev-parse", "refs/experiments/fixture/accepted"])? == other, "the external move is untouched")?
  let recorded = attempts_numbered(after, attempt)
  expect(recorded.len() == 1 and recorded[0].result == "invalid", "attempt invalid")?
  expect(after.pending == null, "pending cleared")
}

proc pending_before_candidate_is_recovered_from_its_ref() -> Result[Unit, Error] {
  let root = repository("early")?
  let _ = init(root, fixture())?
  let spec = definition.load(fp"{root}/experiment.json")?
  let dir = state_dir_for(root)?
  let current = state.load_state(dir)?
  fp"{root}/impl.txt".write("50")?
  let attempt = current.next_attempt
  let published = snapshot.candidate(root, dir, spec.id, current.accepted.revision, attempt, "early crash")?
  let run_dir = fp"{dir}/runs/run_early"
  run_dir.mkdir(true)?
  let pending = fixed_pending(root, spec, dir, current, "early crash", "run_early", null, "snapshot")?
  let after = records.reconcile(root, spec, pending, dir)?
  let recovered = json.decode(fp"{run_dir}/result.json".read_text()?)?
  expect(text_at(recovered, "result") == "interrupted", "interrupted")?
  expect(text_at(value.member(recovered, "candidate"), "commit") == published.commit, "result names the candidate")?
  let recorded = attempts_numbered(after, attempt)
  expect(recorded.len() == 1 and recorded[0].candidate_commit == published.commit and recorded[0].candidate_ref == published.ref, "attempt names the candidate")?
  expect(after.pending == null, "pending cleared")
}

proc recovered_stale_candidate_patch_is_its_own_change() -> Result[Unit, Error] {
  let root = repository("stale-patch")?
  let _ = init(root, fixture())?
  let original = tgit(root, ["rev-parse", "HEAD"])?
  let worker = checkout(root, "stale-patch-worker", original)?
  fp"{root}/impl.txt".write("50")?
  let accepted = accept(root, "halve the work")?
  let spec = definition.load(fp"{root}/experiment.json")?
  let dir = state_dir_for(root)?
  let current = state.load_state(dir)?
  let attempt = current.next_attempt
  fp"{worker}/size.txt".write("1")?
  let refused = snapshot.candidate(worker, dir, spec.id, accepted, attempt, "crash after the ref")
  expect(match refused { Ok(_) => false, Err(_) => true }, "stale basis refused")?
  let retained = fp"{dir}/candidates/{pad4(attempt)}.patch"
  retained.remove()?
  fp"{dir}/runs/run_stale".mkdir(true)?
  let pending = fixed_pending(worker, spec, dir, current, "crash after the ref", "run_stale", null, "snapshot")?
  let _ = records.reconcile(worker, spec, pending, dir)?
  let commit = tgit(root, ["rev-parse", f"refs/experiments/fixture/{attempt}"])?
  let expected = git.output(root, ["diff", "--binary", original, commit])?
  expect(retained.read_bytes()? == expected, "patch is the diff from the original basis")?
  expect(!(b"impl.txt" in expected), "the accepted change is not in the patch")?
  expect(tgit(root, ["rev-parse", "refs/experiments/fixture/accepted"])? == accepted, "accepted unchanged")
}

proc pad4(number: Int) -> Str {
  let text = f"{number}"
  if number < 10 { "000" + text } else if number < 100 { "00" + text } else if number < 1000 { "0" + text } else { text }
}

proc second_worktree_joins_without_rewinding_and_refuses_a_stale_tree() -> Result[Unit, Error] {
  let root = repository("second")?
  let _ = init(root, fixture())?
  let before = tgit(root, ["rev-parse", "HEAD"])?
  fp"{root}/impl.txt".write("50")?
  let ran = run_experiment(root, "halve the work")?
  expect(ran.code == 0, ran.err)?
  let accepted = text_at(ran.report, "accepted_after")
  expect(accepted != before, "accepted moved")?
  let second = checkout(root, "second-tree", before)?
  let joined = command(second, ["init", "experiment.json"])?
  expect(joined.code == 0, joined.err)?
  expect(tgit(root, ["rev-parse", "refs/experiments/fixture/accepted"])? == accepted, "join does not rewind")?
  expect(text_at(value.member(status_of(second)?, "accepted"), "revision") == accepted, "status sees accepted")?
  let stale = run_experiment(second, "stale checkout")?
  expect(stale.code == 1, stale.err)?
  expect(text_at(stale.report, "result") == "invalid" and "does not contain the accepted revision" in text_at(stale.report, "error"), "stale refused")?
  expect(tgit(root, ["rev-parse", "refs/experiments/fixture/accepted"])? == accepted, "accepted unchanged")
}

proc stale_edited_worktree_is_rejected_and_retains_its_candidate() -> Result[Unit, Error] {
  let root = repository("edited")?
  let _ = init(root, fixture())?
  let before = tgit(root, ["rev-parse", "HEAD"])?
  fp"{root}/impl.txt".write("50")?
  let ran = run_experiment(root, "improve x")?
  expect(ran.code == 0, ran.err)?
  let accepted = text_at(ran.report, "accepted_after")
  expect(accepted != before, "accepted moved")?
  let second = checkout(root, "edited-tree", before)?
  fp"{second}/size.txt".write("1")?
  let stale = run_experiment(second, "improve y")?
  expect(stale.code == 1, stale.err)?
  expect(text_at(stale.report, "result") == "invalid", "invalid")?
  expect("impl.txt" in text_at(stale.report, "error") and "does not contain the accepted revision" in text_at(stale.report, "error"), text_at(stale.report, "error"))?
  expect(tgit(root, ["rev-parse", "refs/experiments/fixture/accepted"])? == accepted, "accepted unchanged")?
  expect(tgit(root, ["cat-file", "-p", accepted + ":impl.txt"])? == "50", "accepted content")?
  let candidate = value.member(stale.report, "candidate")
  expect(tgit(root, ["cat-file", "-p", text_at(candidate, "ref") + ":size.txt"])? == "1", "candidate content retained")?
  expect(state.kind_of(Path(text_at(candidate, "patch"))) == "file", "patch retained")?
  move_to_accepted(root)?
  fp"{root}/impl.txt".write("40")?
  let continued = run_experiment(root, "improve x further")?
  expect(continued.code == 0, continued.err)?
  expect(text_at(continued.report, "result") == "better", "continues from accepted")?
  expect(tgit(root, ["rev-parse", "refs/experiments/fixture/accepted"])? == text_at(continued.report, "accepted_after"), "accepted follows")
}

proc cleanup_refuses_a_symlinked_root() -> Result[Unit, Error] {
  let root = repository("symlinked")?
  let _ = init(root, fixture())?
  let dir = state_dir_for(root)?
  let current = state.load_state(dir)?
  let outside = fp"{temp}/outside-symlinked"
  fp"{outside}/valuable".mkdir(true)?
  let sentinel = fp"{outside}/valuable/sentinel"
  sentinel.write("keep")?
  let runtime = fp"{dir}/wt"
  if state.kind_of(runtime) != null { runtime.remove()? }
  runtime.symlink(to: outside)?
  let refused = state.cleanup_worktrees(root, current, dir)
  expect(match refused { Ok(_) => false, Err(_) => true }, "symlinked root refused")?
  expect(state.kind_of(sentinel) == "file", "outside content kept")?
  runtime.remove()?
  expect(state.kind_of(sentinel) == "file", "removing the link keeps its target")
}

proc cleanup_removes_only_recorded_worktrees() -> Result[Unit, Error] {
  let root = repository("only-recorded")?
  let _ = init(root, fixture())?
  let dir = state_dir_for(root)?
  let current = state.load_state(dir)?
  let runtime = state.ensure_runtime_dir(dir)?
  fp"{runtime}/valuable".mkdir(true)?
  let sentinel = fp"{runtime}/valuable/sentinel"
  sentinel.write("keep")?
  let _ = state.cleanup_worktrees(root, current, dir)?
  expect(state.kind_of(sentinel) == "file", "unrecorded content kept")
}

proc timeout_terminates_the_whole_process_group() -> Result[Unit, Error] {
  let root = repository("timeout")?
  let pidfile = fp"{root}/child.pid"
  fp"{root}/eval.sh".write("sleep 60 &\necho $! > \"$CHILD_PID_FILE\"\nsleep 60\n")?
  commit_all(root, "timeout fixture")?
  let _ = init(root, fixture(samples: 1, timeout: 1, variables: {CHILD_PID_FILE: pidfile.display()}))?
  fp"{root}/impl.txt".write("50")?
  let ran = run_experiment(root, "timeout with a child")?
  expect(ran.code == 1, ran.err)?
  expect(text_at(ran.report, "result") == "interrupted" and "timed out" in text_at(ran.report, "error"), text_at(ran.report, "error"))?
  let pid = pidfile.read_text()?.trim()
  var alive = true
  let began = time.monotonic()?
  while alive and time.monotonic()? - began < 10000000000 {
    let probe = run.capture --text sh -c "kill -0 $1" sh $pid
    alive = probe.status.success
    if alive { time.sleep(50ms) }
  }
  let _ = run.capture --text sh -c "kill -9 $1" sh $pid
  expect(!alive, "the evaluation child survived the timeout")
}

proc retained_patch_preserves_trailing_blank_line() -> Result[Unit, Error] {
  let root = repository("blank-line")?
  fp"{root}/impl.txt".write("100\n\n")?
  commit_all(root, "blank trailing line")?
  let _ = init(root, fixture())?
  let accepted = tgit(root, ["rev-parse", "HEAD"])?
  fp"{root}/impl.txt".write("50\n\n")?
  let ran = run_experiment(root, "patch a trailing blank line")?
  expect(ran.code == 0, ran.err)?
  expect(text_at(ran.report, "result") == "better", "better: " + text_at(ran.report, "error"))?
  let target = checkout(root, "blank-line-apply", accepted)?
  let applied = run.capture --text git -C $target apply --check (text_at(value.member(ran.report, "candidate"), "patch"))
  expect(applied.status.success, applied.stderr)
}

proc samples_of(work: Float, size: Float, count: Int) -> List[decision.Sample] {
  [decision.Sample(metrics: {work: work, size: size}, cases: null, outputs: null, wall_ms: 0.0, metric_source: "reported", usage: null,
                   stdout: "", stderr: "") for _ in range(0, count)]
}

proc equivalence_requires_the_interval_inside_the_bounds() -> Result[Unit, Error] {
  let spec = definition.from_json(fixture(samples: 3, kind: "wall_time", equivalence: {absolute: 1}))?
  let decided = decision.classify(spec, samples_of(100.0, 10.0, 3), samples_of(100.0, 10.0, 3), [-199.0, 199.0])?
  expect(decided.result == "inconclusive", decided.result)?
  expect(decided.violations.is_empty() and decided.error == null, "no violations or error")?
  expect((decided.detail?.equivalent_within ?? -1.0) == 1.0, "equivalent_within")?
  let inside = decision.classify(spec, samples_of(100.0, 10.0, 3), samples_of(100.0, 10.0, 3), [-0.5, 0.5])?
  expect(inside.result == "equivalent", inside.result)
}

proc runner_metric_converts_the_declared_unit() -> Result[Unit, Error] {
  let seconds = definition.from_json(fixture(samples: 3, metric: "elapsed", unit: "s", kind: "wall_time", origin: "runner", constrained: false))?
  let report: Any = {metrics: {}, cases: ["a", "b"]}
  let measured = measure.measurement(report, seconds, 1500.0)?
  expect((measured.metrics.get("elapsed") ?? -1.0) == 1.5 and measured.metric_source == "runner", "seconds")?
  let milliseconds = definition.from_json(fixture(samples: 3, metric: "elapsed", unit: "ms", kind: "wall_time", origin: "runner", constrained: false))?
  expect((measure.measurement(report, milliseconds, 1500.0)?.metrics.get("elapsed") ?? -1.0) == 1500.0, "milliseconds")
}

proc definition_defaults_are_normalized_once() -> Result[Unit, Error] {
  let reduced: Any = {schema: 1, id: "fixture", objective: "Reduce fixture work without growing output", metric: {name: "work", unit: "points",
                     direction: "min", source: "reported"}, improvement: {relative: 0.1}, equivalence: {relative: 0.02}, evaluate: {command: ["sh", "eval.sh"]},
                     constraints: [{name: "size", max: 100}], cases: {expected: ["a", "b"]}, contract: {paths: ["eval.sh"]}}
  let dir = fp"{temp}/definition-defaults"
  dir.mkdir(true)?
  fp"{dir}/experiment.json".write(json.encode(reduced)?)?
  let loaded = definition.load(fp"{dir}/experiment.json")?
  expect(loaded.metric.kind == "exact" and loaded.samples == 5 and loaded.cwd == "." and loaded.timeout_seconds == 600.0, "defaults filled")?
  let decided = decision.decide(loaded, samples_of(100.0, 10.0, 3), samples_of(100.0, 10.0, 3), "run_defaults")?
  expect(decided.result == "equivalent", decided.result)
}

proc context_command_includes_the_persisted_definition_and_runs() -> Result[Unit, Error] {
  let root = repository("context")?
  let _ = init(root, fixture())?
  fp"{root}/impl.txt".write("150")?
  let first = run_experiment(root, "first attempt")?
  expect(first.code == 0, first.err)?
  let context = command(root, ["context"])?
  expect(context.code == 0, context.err)?
  let lines = [line for line in context.out.lines() if "experiment run --definition" in line]
  expect(lines.len() == 1, "one run line")?
  let line = lines[0].split(TICK)[1]
  expect("experiment.json" in line, line)?
  let bin = fp"{temp}/context-bin"
  bin.mkdir(true)?
  fp"{bin}/experiment".write("#!/bin/sh\nexec sh " + report.quoted(launcher.display()) + " \"$@\"\n", mode: 493)?
  fp"{root}/impl.txt".write("50")?
  let lock = fp"{temp}/{root.basename()}.measure.lock"
  let search = bin.display() + ":" + (env.get("PATH") ?? "")
  let resumed = cd (root) { run.capture --text env PATH=$search USR_EXPERIMENT_MEASURE_LOCK=$lock sh -c (line.replace("\"...\"", with: "\"resume from context\"")) }?
  expect(resumed.status.success, resumed.stderr)?
  expect(text_at(json.decode(resumed.stdout)?, "result") == "better", resumed.stdout)
}

proc new_template_waits_for_a_committed_evaluator() -> Result[Unit, Error] {
  let root = repository("template")?
  let created = command(root, ["init", "experiment.json"])?
  expect(created.code == 0, created.err)?
  expect(state.kind_of(fp"{root}/experiment.json") == "file", "template written")?
  expect(tgit_optional(root, ["rev-parse", "--verify", "refs/experiments/experiment/accepted"])? == null, "no ref yet")?
  expect(state.kind_of(fp"{gitops.common_dir(root)?}/usr-experiment/experiment") == null, "no state yet")?
  fp"{root}/experiment_eval.sh".write("printf '{\"metrics\": {}, \"cases\": []}\\n'\n")?
  tgit_do(root, ["add", "experiment.json", "experiment_eval.sh"])?
  tgit_do(root, ["commit", "-qm", "experiment evaluator"])?
  let initialized = command(root, ["init", "experiment.json"])?
  expect(initialized.code == 0, initialized.err)?
  expect(tgit(root, ["rev-parse", "refs/experiments/experiment/accepted"])? == tgit(root, ["rev-parse", "HEAD"])?, "accepted is HEAD")
}

proc interrupted_attempt_is_reconciled_before_the_next_run() -> Result[Unit, Error] {
  let root = repository("failing")?
  fp"{root}/eval.sh".write(toggled_eval("if [ -e fail.txt ]; then exit 7; fi\n"))?
  commit_all(root, "failure toggle fixture")?
  let _ = init(root, fixture())?
  fp"{root}/fail.txt".write("fail")?
  fp"{root}/impl.txt".write("50")?
  let failed = run_experiment(root, "first attempt fails")?
  expect(failed.code == 1, failed.err)?
  expect(text_at(failed.report, "result") == "interrupted", "interrupted")?
  expect(value.elements(value.member(status_of(root)?, "attempts")).len() == 1, "one attempt")?
  fp"{root}/fail.txt".remove()?
  let second = run_experiment(root, "second attempt succeeds")?
  expect(second.code == 0, second.err)?
  expect(text_at(second.report, "result") == "better", "better")?
  let status = status_of(root)?
  expect(results_of(status) == ["interrupted", "better"], "attempts")?
  expect(value.member(status, "pending") == null, "pending cleared")
}

proc measurement_lock_refuses_a_second_timer() -> Result[Unit, Error] {
  let root = repository("measure-lock")?
  let _ = init(root, fixture())?
  fp"{root}/impl.txt".write("50")?
  let lock = fp"{temp}/{root.basename()}.measure.lock"
  let held = fs.lock(lock)?
  let blocked = command(root, ["run", "--hypothesis", "blocked by another timer"])?
  fs.unlock(held)?
  expect(blocked.code == 2, f"exit {blocked.code}: {blocked.err}")?
  expect("holds" in blocked.err, blocked.err)?
  expect(value.elements(value.member(status_of(root)?, "attempts")).is_empty(), "no attempt recorded")
}

proc sigint_dies_by_signal_and_the_next_run_reconciles() -> Result[Unit, Error] {
  let root = repository("sigint")?
  fp"{root}/eval.sh".write(toggled_eval("if [ -e slow.txt ]; then sleep 30; fi\n"))?
  commit_all(root, "slow toggle fixture")?
  let _ = init(root, fixture(samples: 1, timeout: 60))?
  fp"{root}/slow.txt".write("slow")?
  fp"{root}/impl.txt".write("50")?
  let lock = fp"{temp}/{root.basename()}.measure.lock"
  var overlay: Map[Bytes] = {}
  overlay = overlay.set("USR_EXPERIMENT_MEASURE_LOCK", bytes.from_text(lock.display()))
  let out_file = fp"{temp}/sigint.out"
  let err_file = fp"{temp}/sigint.err"
  let plan = process.command_argv("sh", ["sh", launcher.display(), "run", "--hypothesis", "slow attempt"], cwd: root, env: overlay,
                                  stdout: out_file, stderr: err_file)
  let handle = spawn plan?
  let dir = state_dir_for(root)?
  var recorded = false
  let began = time.monotonic()?
  while !recorded and time.monotonic()? - began < 10000000000 {
    if state.kind_of(state.state_file(dir)) == "file" {
      match state.load_state(dir) {
        Ok(current) => { recorded = current.pending != null }
        Err(_) => {}
      }
    }
    if !recorded { time.sleep(50ms) }
  }
  process.kill(handle.pid, signal: "INT")?
  let finished = process.wait_timeout([handle], 10s)?
  expect(recorded, "run never recorded a pending operation")?
  if let child = finished {
    expect(child.status.signaled() and (child.status.signal_number() ?? 0) == 2, "the process died by SIGINT")?
  } else {
    return Err(TestError.Failed("the interrupted run did not exit"))
  }
  expect("durable state is retained" in out_file.read_text()? + err_file.read_text()?, "interruption reported")?
  fp"{root}/slow.txt".remove()?
  let again = run_experiment(root, "retry after interruption")?
  expect(again.code == 0, again.err)?
  expect(text_at(again.report, "result") == "better", "better")?
  let after = status_of(root)?
  expect(results_of(after) == ["interrupted", "better"], "attempts")?
  expect(value.member(after, "pending") == null, "pending cleared")
}

proc shown(items: List[Int]) -> Str {
  [f"{item}" for item in items].join(separator: ",")
}

proc shown_floats(items: List[Float]) -> Str {
  [f"{item}" for item in items].join(separator: ",")
}

proc mersenne_draws_match_python_random_choice() -> Result[Unit, Error] {
  var generator = mersenne.seeded(0, 42)
  var drawn: List[Int] = []
  var total = 0
  for step in range(0, 1500) {
    let picked = mersenne.below(generator, 1000)
    generator = picked.generator
    total += picked.index
    if step < 10 { drawn = drawn + [picked.index] }
  }
  expect(drawn == [654, 114, 25, 759, 281, 250, 228, 142, 754, 104], "first draws " + shown(drawn))?
  expect(total == 748645, f"checksum {total}")?
  var second = mersenne.seeded(3735928559, 305419896)
  var small: List[Int] = []
  for _ in range(0, 12) {
    let picked = mersenne.below(second, 5)
    second = picked.generator
    small = small + [picked.index]
  }
  expect(small == [2, 2, 4, 4, 3, 1, 3, 3, 3, 0, 4, 4], "seeded draws " + shown(small))?
  var third = mersenne.seeded(123, 4294967295)
  var sum = 0
  var last: List[Int] = []
  for step in range(0, 3000) {
    let picked = mersenne.below(third, 7)
    third = picked.generator
    sum += picked.index
    if step >= 2995 { last = last + [picked.index] }
  }
  expect(sum == 8941 and last == [4, 2, 3, 4, 4], f"long run {sum} " + shown(last))
}

proc bootstrap_interval_matches_the_python_oracle() -> Result[Unit, Error] {
  let small = decision.difference_interval([1.5, 2.5, 3.5, 4.0, 10.0], [1.0, 1.2, 1.1, 0.9, 1.3, 1.25, 0.8], 3735928559, 305419896)
  expect(small == [-3.2, -0.5], "interval " + shown_floats(small))?
  let wide = decision.difference_interval([1.0 + 0.01 * x.float() for x in range(0, 100)], [0.9 + 0.013 * x.float() for x in range(0, 100)], 1, 2)
  expect(wide == [-0.08949999999999991, 0.18100000000000005], "wide interval " + shown_floats(wide))
}

proc contract_digest_matches_the_python_oracle() -> Result[Unit, Error] {
  let root = fp"{temp}/golden"
  fp"{root}/sub".mkdir(true)?
  tgit_do(root, ["init", "-q"])?
  fp"{root}/eval.sh".write("echo hi\n", mode: 493)?
  fp"{root}/sub/a.txt".write("A")?
  fp"{root}/sub/ln".symlink(to: Path("a.txt"))?
  commit_all(root, "golden")?
  let spec = definition.from_json(fixture(paths: ["eval.sh", "sub"]))?
  let frozen = contract.at_revision(root, tgit(root, ["rev-parse", "HEAD"])?, spec)?
  expect(frozen.digest == "bd9ea23725090b50912e75c0d2e62cff11e2861a258ece206fe0e0c058b0983b", frozen.digest)?
  expect([item.path for item in frozen.manifest] == ["eval.sh", "sub/a.txt", "sub/ln"], "manifest paths")?
  expect([item.mode for item in frozen.manifest] == ["100755", "100644", "120000"], "manifest modes")
}

proc canonical_json_escapes_non_ascii_like_python() -> Result[Unit, Error] {
  let sample = json.decode(r"""{"a":"é€😀\"\\\n","b":[1,2.5,null,true]}""")?
  expect(value.canonical(sample)? == r"""{"a":"\u00e9\u20ac\ud83d\ude00\"\\\n","b":[1,2.5,null,true]}""", value.canonical(sample)?)?
  expect(value.digest(json.decode(r"""{"a":"é€😀","b":[1,2.5,null,true]}""")?)? == "0045c795df3a69c1fecff06c3f3cf1bf870070f0915e07cf27a142c546e450cc", "digest")
}

type Formatted = {number: Float, wanted: Str}

proc general_format_matches_percent_g() -> Result[Unit, Error] {
  let cases = [Formatted(number: 1234567.891, wanted: "1.23457e+06"), Formatted(number: 0.5, wanted: "0.5"), Formatted(number: 1000.0, wanted: "1000"),
               Formatted(number: 0.000012345678, wanted: "1.23457e-05"), Formatted(number: -199.0, wanted: "-199"),
               Formatted(number: 99999.95, wanted: "99999.9"), Formatted(number: 999999.7, wanted: "1e+06"), Formatted(number: 1e22, wanted: "1e+22"),
               Formatted(number: 0.1, wanted: "0.1"), Formatted(number: 123.456789, wanted: "123.457")]
  for item in cases {
    expect(report.general(item.number) == item.wanted, f"{item.number}: {report.general(item.number)} != {item.wanted}")?
  }
}

proc usage_errors_help_and_version() -> Result[Unit, Error] {
  let root = repository("usage-errors")?
  let bare = command(root, [])?
  let long = command(root, ["--help"])?
  expect(long.code == 0 and "usage: experiment" in long.out, "--help")?
  expect("Maintained by Joshua Li: https://github.com/joshuarli/usr\n" in long.out, "maintainer footer")?
  expect(bare.code == 0 and bare.out == long.out, f"bare invocation prints the help text, exit {bare.code}")?
  let version = command(root, ["--version"])?
  expect(version.code == 0 and "experiment" in version.out, "--version")?
  let unknown = command(root, ["bogus"])?
  expect(unknown.code == 2, f"unknown command exits {unknown.code}")?
  let missing = command(root, ["run"])?
  expect(missing.code == 2 and "--hypothesis" in missing.err, missing.err)?
  let uninitialized = command(root, ["status"])?
  expect(uninitialized.code == 2, f"status without definition exits {uninitialized.code}")
}

proc announce(name: Str, outcome: Result[Unit, Error]) -> Bool {
  match outcome {
    Ok(_) => {
      print f"ok: {name}"
      true
    }
    Err(error) => {
      print f"FAIL: {name}: {error.message}"
      false
    }
  }
}

let results = [
  announce("shipped definition is a valid contract", shipped_definition_is_a_valid_contract()),
  announce("stale same-file edit is rejected until rebuilt on accepted", stale_same_file_edit_is_rejected_until_rebuilt_on_accepted()),
  announce("worker two accepted revisions behind is rejected", worker_two_accepted_revisions_behind_is_rejected()),
  announce("stale worker cannot restore a file accepted deleted", stale_worker_cannot_restore_a_file_accepted_deleted()),
  announce("stale worker cannot revert an accepted mode change", stale_worker_cannot_revert_an_accepted_mode_change()),
  announce("successive runs in one checkout follow the accepted revision", successive_runs_in_one_checkout_follow_the_accepted_revision()),
  announce("better candidate advances the experiment ref", better_candidate_advances_the_experiment_ref()),
  announce("recorded locked missing worktree is recovered", recorded_locked_missing_worktree_is_recovered()),
  announce("usage record is preserved per sample and attempt", usage_record_is_preserved_per_sample_and_attempt()),
  announce("invalid usage marks the attempt invalid", invalid_usage_marks_the_attempt_invalid()),
  announce("worse candidate stays reachable and is not accepted", worse_candidate_stays_reachable_and_is_not_accepted()),
  announce("constraint violation is worse", constraint_violation_is_worse()),
  announce("missing metrics object is invalid and not accepted", missing_metrics_object_is_invalid_and_not_accepted()),
  announce("missing primary metric in an existing metrics object is invalid", missing_primary_metric_in_an_existing_metrics_object_is_invalid()),
  announce("missing constraint metric is invalid", missing_constraint_metric_is_invalid()),
  announce("uncommitted definition change is rejected", uncommitted_definition_change_is_rejected()),
  announce("candidate change to a frozen input is invalid", candidate_change_to_a_frozen_input_is_invalid()),
  announce("baseline moves the contract and records the change", baseline_moves_the_contract_and_records_the_change()),
  announce("measurement lock refuses a second timer", measurement_lock_refuses_a_second_timer()),
  announce("sigint dies by signal and the next run reconciles", sigint_dies_by_signal_and_the_next_run_reconciles()),
  announce("pending acceptance is finished exactly once", pending_acceptance_is_finished_exactly_once()),
  announce("recovery acceptance conflict is invalid", recovery_acceptance_conflict_is_invalid()),
  announce("pending before candidate is recovered from its ref", pending_before_candidate_is_recovered_from_its_ref()),
  announce("recovered stale candidate patch is its own change", recovered_stale_candidate_patch_is_its_own_change()),
  announce("second worktree joins without rewinding and refuses a stale tree", second_worktree_joins_without_rewinding_and_refuses_a_stale_tree()),
  announce("stale edited worktree is rejected and retains its candidate", stale_edited_worktree_is_rejected_and_retains_its_candidate()),
  announce("cleanup refuses a symlinked root", cleanup_refuses_a_symlinked_root()),
  announce("cleanup removes only recorded worktrees", cleanup_removes_only_recorded_worktrees()),
  announce("timeout terminates the whole process group", timeout_terminates_the_whole_process_group()),
  announce("retained patch preserves trailing blank line", retained_patch_preserves_trailing_blank_line()),
  announce("equivalence requires the interval inside the bounds", equivalence_requires_the_interval_inside_the_bounds()),
  announce("runner metric converts the declared unit", runner_metric_converts_the_declared_unit()),
  announce("definition defaults are normalized once", definition_defaults_are_normalized_once()),
  announce("context command includes the persisted definition and runs", context_command_includes_the_persisted_definition_and_runs()),
  announce("new template waits for a committed evaluator", new_template_waits_for_a_committed_evaluator()),
  announce("interrupted attempt is reconciled before the next run", interrupted_attempt_is_reconciled_before_the_next_run()),
  announce("mersenne draws match python random choice", mersenne_draws_match_python_random_choice()),
  announce("bootstrap interval matches the python oracle", bootstrap_interval_matches_the_python_oracle()),
  announce("contract digest matches the python oracle", contract_digest_matches_the_python_oracle()),
  announce("canonical json escapes non-ascii like python", canonical_json_escapes_non_ascii_like_python()),
  announce("general format matches percent g", general_format_matches_percent_g()),
  announce("usage errors help and version", usage_errors_help_and_version())
]
let failed = [passed for passed in results if !passed]
exit 1 unless failed.is_empty()
