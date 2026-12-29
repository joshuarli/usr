##! Tests for tools/xfx-adoption/qualify.xsh: synthetic all-pass and failure fixtures, then real evidence.

error TestError = Failed(message: Str)

type Ran = {code: Int, out: Str, err: Str}
type VerifyCase = {name: Str, script: Str, code: Int, needle: Str}
type Consumer = {id: Str, capability: Str, incumbent: Str, replacement: Str, required: Bool, check: Str, acceptance: Str}
type Gate = {id: Str, name: Str, required: Bool, acceptance: Str}
type Corpus = {schema: Int, gates: List[Gate], consumers: List[Consumer]}

const CITE = "`tools/xfx-adoption/README.md:1`"
const CHECK = "`check:xfx-adoption`"
const PASS_CELL = "`tools/xfx-adoption/README.md:1`, `check:xfx-adoption`"
const FAKE_PASS = "#!/bin/sh\nprintf '%s\\n' \"$3\" >> \"$0.ran\"\nprintf '== %s\\nok\\n' \"$3\"\nprintf 'suite summary:\\n  %s: exit 0 (0.01s)\\n' \"$3\" >&2\nexit 0\n"
const FAKE_FAIL = "#!/bin/sh\nexit 1\n"
const FAKE_SKIP = "#!/bin/sh\nprintf 'skipped %s: no pinned xsh\\n' \"$3\"\nexit 0\n"
const FAKE_FAIL_ONE = "#!/bin/sh\nif [ \"$3\" = xfx-adoption ]; then exit 1; fi\nprintf 'ok\\n'\nexit 0\n"
const FAKE_SKIP_ONE = "#!/bin/sh\nif [ \"$3\" = xfx-adoption ]; then printf 'skipped %s: no pinned xsh\\n' \"$3\"\nexit 0; fi\nprintf 'ok\\n'\nexit 0\n"

let source = Path(args[0])
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?

proc expect(label: Str, condition: Bool, detail: Str = "") -> Result[Unit, Error] {
  return Err(TestError.Failed(f"{label}: {detail}")) when !condition
  Ok()
}

proc host_triple() -> Result[Str, Error] {
  let host = run.capture --text uname -sm
  match host.stdout.trim() {
    "Darwin arm64" => Ok("aarch64-apple-darwin")
    "Linux x86_64" => Ok("x86_64-unknown-linux-musl")
    "Linux aarch64" => Ok("aarch64-unknown-linux-musl")
    "Linux arm64" => Ok("aarch64-unknown-linux-musl")
    else => Err(TestError.Failed(f"unsupported XSH host: {host.stdout.trim()}"))
  }
}

proc run_qualify_at(root: Path, extra: List[Str]) -> Result[Ran, Error] {
  let triple = host_triple()?
  var argv: List[Str] = ["sh", f"{source}/bootstrap/xsh-run", triple, f"{source}/bootstrap/xsh-runtime.lock",
                         f"{source}/tools/xfx-adoption/qualify.xsh", root.display()]
  argv += extra
  let ran = run.capture --text @argv
  let code = ran.status.exit_code()?
  Ok(Ran(code: code, out: ran.stdout, err: ran.stderr))
}

proc run_qualify(extra: List[Str]) -> Result[Ran, Error] {
  run_qualify_at(source, extra)
}

proc fake_root(name: Str, sync_script: Str) -> Result[Path, Error] {
  let root = temp / name
  (root / "tools/checks").mkdir(parents: true)?
  (root / "tools/checks/check_registry.xsh").write("export const CHECKS = [\n    chk(\"xfx-adoption\", [], [], []),\n    # chk(\"dead-check\", [], [], []),\n    xsh_check(\"xsh-links\", \"test_xsh_links.xsh\", []),\n]\n")?
  (root / "tools/xfx-adoption").mkdir(parents: true)?
  (root / "tools/xfx-adoption/README.md").write("# stub\n")?
  let script = root / "sync"
  script.write(sync_script)?
  script.chmod(0o755)?
  Ok(root)
}

proc all_pass(corpus: Corpus) -> Str {
  var lines: List[Str] = [
    "# Synthetic qualification evidence",
    "",
    "| ID | Status | Evidence | Date | Notes |",
    "| --- | --- | --- | --- | --- |",
  ]
  for consumer in corpus.consumers {
    lines += [f"| {consumer.id} | pass | {PASS_CELL} | 2026-12-26 | synthetic pass |"]
  }
  for gate in corpus.gates {
    let status = if gate.id == "G8" { "deferred" } else { "pass" }
    let evidence = if gate.id == "G2" {
      f"live-check recorded 2026-12-26 at {PASS_CELL}"
    } else if gate.id == "G8" {
      f"performance deferred at {CITE}"
    } else if gate.id == "G6" or gate.id == "G7" {
      f"principal approval recorded at {PASS_CELL}"
    } else {
      PASS_CELL
    }
    lines += [f"| {gate.id} | {status} | {evidence} | 2026-12-26 | synthetic {gate.name} |"]
  }
  lines.join(separator: "\n") + "\n"
}

proc verified_row() -> Str {
  f"| PI-14 | verified | {PASS_CELL} | 2026-12-26 | capability verified on the isolated branch; activation awaits the principal's G7 approval |"
}

proc run_case(label: Str, text: Str, expected_code: Int, needles: List[Str], absent: List[Str] = []) -> Result[Unit, Error] {
  let file = temp / f"evidence-{label}.md"
  file.write(text)?
  let ran = run_qualify(["--evidence", file.display()])?
  expect(label, ran.code == expected_code, f"expected exit {expected_code}, got {ran.code}; out={ran.out.trim()}; err={ran.err.trim()}")?
  let combined = ran.out + ran.err
  for needle in needles {
    expect(label, needle in combined, f"missing '{needle}' in: {combined.trim()}")?
  }
  for needle in absent {
    expect(label, needle not in combined, f"unexpected '{needle}' in: {combined.trim()}")?
  }
  print f"ok: {label}"
  Ok()
}

proc stderr_prefix_case(corpus: Corpus) -> Result[Unit, Error] {
  let base = all_pass(corpus)
  let broken = base.replace("| FX-01 | pass |", with: "| FX-01 | wibble |").replace("| FX-02 | pass |", with: "| FX-02 | wibble |")
  let file = temp / "evidence-stderr-prefix.md"
  file.write(broken)?
  let ran = run_qualify(["--evidence", file.display()])?
  expect("stderr-prefix", ran.code == 1, f"expected exit 1, got {ran.code}")?
  expect("stderr-prefix", ran.err.starts_with("qualify: "), f"unexpected stderr: {ran.err.trim()}")?
  expect("stderr-prefix", "evidence error(s): FX-01: invalid status wibble" in ran.err, f"missing joined detail in: {ran.err.trim()}")?
  expect("stderr-prefix", "evidence error(s):  +" not in ran.err, f"literal plus in: {ran.err.trim()}")?
  print "ok: stderr-prefix"
  Ok()
}

proc synthetic_tests(corpus: Corpus) -> Result[Unit, Error] {
  let base = all_pass(corpus)
  run_case("all-pass", base, 0, ["PASS FX-01", "PASS CG-13", "105 pass", "ok: 105 required items pass"])?
  let missing = [line for line in base.split("\n") if !line.starts_with("| FX-01 |")].join(separator: "\n") + "\n"
  run_case("missing-row", missing, 1, ["missing evidence row for FX-01", "MISSING FX-01"])?
  let invalid = base.replace("| FX-01 | pass |", with: "| FX-01 | wibble |")
  run_case("invalid-status", invalid, 1, ["invalid status wibble", "INVALID FX-01"])?
  let no_evidence = base.replace(f"| FX-01 | pass | {PASS_CELL} |", with: "| FX-01 | pass | - |")
  run_case("pass-without-evidence", no_evidence, 1, ["FX-01: pass requires evidence"])?
  let no_reference = base.replace(f"| FX-01 | pass | {PASS_CELL} |", with: "| FX-01 | pass | done |")
  run_case("pass-without-reference", no_reference, 1, ["FX-01: pass evidence requires a backticked path:line reference"], ["ok: 105 required items pass"])?
  let no_check = base.replace(f"| FX-01 | pass | {PASS_CELL} |", with: f"| FX-01 | pass | {CITE} |")
  run_case("pass-without-check", no_check, 1, ["FX-01: pass requires a backticked check:<check-id> reference"])?
  let unknown_check = base.replace(f"| FX-01 | pass | {PASS_CELL} |", with: f"| FX-01 | pass | {CITE}, `check:nope` |")
  run_case("unknown-check-id", unknown_check, 1, ["FX-01: unknown check id nope"])?
  let missing_gate = [line for line in base.split("\n") if !line.starts_with("| G9 |")].join(separator: "\n") + "\n"
  run_case("missing-gate", missing_gate, 1, ["missing gate row for G9"])?
  let owner = base.replace("| G6 | pass |", with: "| G6 | owner-decision |").replace("| G7 | pass |", with: "| G7 | owner-decision |")
  run_case("principal-decision", owner, 3, ["pending principal decision", "G6 principal-production-default", "G7 principal-retirement"])?
  let verified_activation = owner.replace(f"| PI-14 | pass | {PASS_CELL} | 2026-12-26 | synthetic pass |", with: verified_row())
  run_case("verified-awaiting-activation", verified_activation, 3, ["VERIFIED PI-14", "items: 104 pass, 1 verified, 0 pending", "functional: 105 of 105 required items verified by pass or verified rows; open: 0", "activation: 1 verified rows await the principal's G6/G7 decision (PI-14)", "pending principal decision: G6 principal-production-default, G7 principal-retirement"])?
  let verified_open = verified_activation.replace(f"| FX-01 | pass | {PASS_CELL} | 2026-12-26 | synthetic pass |", with: "| FX-01 | pending | - | 2026-12-26 | synthetic open |")
  run_case("verified-with-open-items", verified_open, 1, ["PENDING FX-01", "functional: 104 of 105 required items verified by pass or verified rows; open: 1", "pending: 1 of 105 required items not pass or verified"])?
  let verified_no_check = verified_activation.replace(f"| PI-14 | verified | {PASS_CELL} |", with: f"| PI-14 | verified | {CITE} |")
  run_case("verified-without-check", verified_no_check, 1, ["PI-14: verified requires a backticked check:<check-id> reference"])?
  let verified_no_date = verified_activation.replace(f"{PASS_CELL} | 2026-12-26 | capability verified", with: f"{PASS_CELL} | - | capability verified")
  run_case("verified-without-date", verified_no_date, 1, ["PI-14: verified requires a YYYY-MM-DD date"])?
  let verified_no_gate = verified_activation.replace("activation awaits the principal's G7 approval", with: "synthetic verified capability")
  run_case("verified-without-gate-note", verified_no_gate, 1, ["PI-14: verified requires the activation gate G7 in its notes"])?
  let verified_gate = base.replace("| G1 | pass |", with: "| G1 | verified |")
  run_case("verified-not-a-gate-status", verified_gate, 1, ["G1: verified is a consumer status, not a gate status"])?
  let verified_after_g7 = base.replace(f"| PI-14 | pass | {PASS_CELL} | 2026-12-26 | synthetic pass |", with: verified_row())
  run_case("verified-after-g7-pass", verified_after_g7, 1, ["qualify: 1 evidence error(s): 1 verified rows remain after G7 pass; flip them to pass"])?
  let no_approval = base.replace(f"| G6 | pass | principal approval recorded at {PASS_CELL} |", with: f"| G6 | pass | {PASS_CELL} |")
  run_case("approval-reference", no_approval, 1, ["G6: pass requires a recorded approval reference"])?
  let g2 = base.replace(f"| G2 | pass | live-check recorded 2026-12-26 at {PASS_CELL} |", with: f"| G2 | pass | {PASS_CELL} |")
  run_case("g2-live-record", g2, 1, ["G2: pass requires a dated live-check record"])?
  let g8_pass = base.replace("| G8 | deferred |", with: "| G8 | pass |")
  run_case("g8-not-deferred", g8_pass, 1, ["G8 performance-deferred must be deferred"])?
  let missing_ref = base.replace(f"| FX-01 | pass | {PASS_CELL} |", with: f"| FX-01 | pass | `tools/xfx-adoption/does-not-exist.xsh:1`, {CHECK} |")
  run_case("missing-reference", missing_ref, 1, ["missing cited path"])?
  let out_of_bounds = base.replace(f"| FX-01 | pass | {PASS_CELL} |", with: f"| FX-01 | pass | `harnesses.json:999999`, {CHECK} |")
  run_case("out-of-bounds-reference", out_of_bounds, 1, ["outside 1.."])?
  let duplicate = base + f"| FX-01 | pass | {CITE} | 2026-12-26 | synthetic duplicate |\n"
  run_case("duplicate-row", duplicate, 1, ["duplicate evidence row for FX-01"])?
  let duplicate_gate = base + f"| G1 | pending | - | 2026-12-26 | synthetic duplicate |\n"
  run_case("duplicate-gate", duplicate_gate, 1, ["duplicate evidence row for G1"])?
  let unknown_gate = base + "| G10 | pending | - | 2026-12-26 | synthetic unknown gate |\n"
  run_case("unknown-gate-id", unknown_gate, 1, ["unknown gate id G10"])?
  let unknown_row = base + f"| ZZ-01 | pass | {CITE} | 2026-12-26 | synthetic unknown row |\n"
  run_case("unknown-row", unknown_row, 1, ["ZZ-01: unknown evidence row id"])?
  let pending_marker_date = base.replace("| FX-01 | pass |", with: "| FX-01 | pending |").replace(f"| FX-01 | pending | {PASS_CELL} | 2026-12-26 |", with: f"| FX-01 | pending | {PASS_CELL} | - |")
  run_case("pending-placeholder-date", pending_marker_date, 1, ["PENDING FX-01"], ["FX-01: invalid date"])?
  let pending_bad_date = base.replace("| FX-01 | pass |", with: "| FX-01 | pending |").replace(f"| FX-01 | pending | {PASS_CELL} | 2026-12-26 |", with: f"| FX-01 | pending | {PASS_CELL} | 2026-13-99 |")
  run_case("pending-invalid-date", pending_bad_date, 1, ["FX-01: invalid date 2026-13-99"])?
  stderr_prefix_case(corpus)?
  Ok()
}

proc verify_cases(corpus: Corpus) -> Result[Unit, Error] {
  let evidence = temp / "evidence-verify.md"
  evidence.write(all_pass(corpus))?
  let corpus_arg = (source / "docs/xfx-xd-retirement-corpus.json").display()
  let cases: List[VerifyCase] = [
    VerifyCase(name: "verify-pass", script: FAKE_PASS, code: 0, needle: "verify xfx-adoption: pass"),
    VerifyCase(name: "verify-fail", script: FAKE_FAIL, code: 1, needle: "FX-01: check xfx-adoption failed (exit 1)"),
    VerifyCase(name: "verify-skip", script: FAKE_SKIP, code: 1, needle: "FX-01: check xfx-adoption failed (skipped on this host)"),
  ]
  for item in cases {
    let root = fake_root(item.name, item.script)?
    let ran = run_qualify_at(root, ["--verify", "--evidence", evidence.display(), "--corpus", corpus_arg])?
    expect(item.name, ran.code == item.code, f"expected exit {item.code}, got {ran.code}; out={ran.out.trim()}; err={ran.err.trim()}")?
    expect(item.name, item.needle in (ran.out + ran.err), f"missing '{item.needle}' in: {(ran.out + ran.err).trim()}")?
    if item.code == 0 {
      let executions = (root / "sync.ran").read_text()?.trim().split("\n")
      let shown = executions.join(separator: ",")
      expect(item.name, executions.len() == 1 and executions[0] == "xfx-adoption", f"expected one execution, got {shown}")?
    }
    print f"ok: {item.name}"
  }
  let verified_evidence = temp / "evidence-verify-verified.md"
  verified_evidence.write(all_pass(corpus)
    .replace(f"| PI-14 | pass | {PASS_CELL} | 2026-12-26 | synthetic pass |", with: verified_row())
    .replace("| G6 | pass |", with: "| G6 | owner-decision |")
    .replace("| G7 | pass |", with: "| G7 | owner-decision |"))?
  let verified_root = fake_root("verify-verified", FAKE_PASS)?
  let verified_ran = run_qualify_at(verified_root, ["--verify", "--evidence", verified_evidence.display(), "--corpus", corpus_arg])?
  expect("verify-verified", verified_ran.code == 3, f"expected exit 3, got {verified_ran.code}; out={verified_ran.out.trim()}; err={verified_ran.err.trim()}")?
  expect("verify-verified", "verify xfx-adoption: pass" in verified_ran.out, f"missing verify line in: {verified_ran.out.trim()}")?
  expect("verify-verified", (verified_root / "sync.ran").exists() ?? false, "the verified row's check was not run")?
  let verified_evidence2 = temp / "evidence-verify-verified2.md"
  verified_evidence2.write(all_pass(corpus)
    .replace(f"`check:xfx-adoption`", with: "`check:xsh-links`")
    .replace(f"| PI-14 | pass | `tools/xfx-adoption/README.md:1`, `check:xsh-links` | 2026-12-26 | synthetic pass |", with: f"| PI-14 | verified | {CITE}, `check:xfx-adoption` | 2026-12-26 | capability verified on the isolated branch; activation awaits the principal's G7 approval |")
    .replace("| G6 | pass |", with: "| G6 | owner-decision |")
    .replace("| G7 | pass |", with: "| G7 | owner-decision |"))?
  let verified_fail_root = fake_root("verify-fail-verified", FAKE_FAIL_ONE)?
  let verified_fail_ran = run_qualify_at(verified_fail_root, ["--verify", "--evidence", verified_evidence2.display(), "--corpus", corpus_arg])?
  expect("verify-fail-verified", verified_fail_ran.code == 1, f"expected exit 1, got {verified_fail_ran.code}; err={verified_fail_ran.err.trim()}")?
  expect("verify-fail-verified", "PI-14: check xfx-adoption failed (exit 1)" in verified_fail_ran.err, f"missing detail in: {verified_fail_ran.err.trim()}")?
  let verified_skip_root = fake_root("verify-skip-verified", FAKE_SKIP_ONE)?
  let verified_skip_ran = run_qualify_at(verified_skip_root, ["--verify", "--evidence", verified_evidence2.display(), "--corpus", corpus_arg])?
  expect("verify-skip-verified", verified_skip_ran.code == 1, f"expected exit 1, got {verified_skip_ran.code}; err={verified_skip_ran.err.trim()}")?
  expect("verify-skip-verified", "PI-14: check xfx-adoption failed (skipped on this host)" in verified_skip_ran.err, f"missing detail in: {verified_skip_ran.err.trim()}")?
  print "ok: verify-verified"
  let helper = temp / "evidence-helper-check.md"
  helper.write(all_pass(corpus).replace(f"`check:xfx-adoption`", with: "`check:xsh-links`"))?
  let helper_root = fake_root("verify-helper", FAKE_PASS)?
  let helper_ran = run_qualify_at(helper_root, ["--lint", "--evidence", helper.display(), "--corpus", corpus_arg])?
  expect("helper-registered-check", helper_ran.code == 0, f"expected exit 0, got {helper_ran.code}; err={helper_ran.err.trim()}")?
  let dead = temp / "evidence-dead-check.md"
  dead.write(all_pass(corpus).replace(f"`check:xfx-adoption`", with: "`check:dead-check`"))?
  let dead_ran = run_qualify_at(helper_root, ["--lint", "--evidence", dead.display(), "--corpus", corpus_arg])?
  expect("commented-out-check", dead_ran.code == 1, f"expected exit 1, got {dead_ran.code}")?
  expect("commented-out-check", "unknown check id dead-check" in dead_ran.err, f"missing detail in: {dead_ran.err.trim()}")?
  print "ok: helper-registered-check"
  let modes = run_qualify(["--verify", "--lint"])?
  expect("mode-exclusive", modes.code == 2, f"expected exit 2, got {modes.code}")?
  expect("mode-exclusive", "mutually exclusive" in modes.err, f"missing detail in: {modes.err.trim()}")?
  print "ok: mode-exclusive"
  Ok()
}

proc lint_mode_case(corpus: Corpus) -> Result[Unit, Error] {
  let clean = temp / "evidence-lint-clean.md"
  clean.write(all_pass(corpus))?
  let ran = run_qualify(["--lint", "--evidence", clean.display()])?
  expect("lint-clean", ran.code == 0, f"expected exit 0, got {ran.code}; err={ran.err.trim()}")?
  expect("lint-clean", "ok: evidence valid (105 pass, 0 verified of 105 items" in ran.out, f"missing summary in: {ran.out.trim()}")?
  let partial = clean.read_text()?.replace(f"| FX-01 | pass | {PASS_CELL} |", with: "| FX-01 | pending | - |")
  let pending_file = temp / "evidence-lint-pending.md"
  pending_file.write(partial)?
  let pending = run_qualify(["--lint", "--evidence", pending_file.display()])?
  expect("lint-pending", pending.code == 0, f"expected exit 0, got {pending.code}; err={pending.err.trim()}")?
  expect("lint-pending", "ok: evidence valid (104 pass, 0 verified of 105 items" in pending.out, f"missing summary in: {pending.out.trim()}")?
  let broken = clean.read_text()?.replace(f"| FX-01 | pass | {PASS_CELL} |", with: f"| FX-01 | pass | {CITE} |")
  let broken_file = temp / "evidence-lint-broken.md"
  broken_file.write(broken)?
  let bad = run_qualify(["--lint", "--evidence", broken_file.display()])?
  expect("lint-broken", bad.code == 1, f"expected exit 1, got {bad.code}")?
  expect("lint-broken", "FX-01: pass requires a backticked check:<check-id> reference" in bad.err, f"missing detail in: {bad.err.trim()}")?
  let verified_file = temp / "evidence-lint-verified.md"
  verified_file.write(clean.read_text()?.replace(f"| PI-14 | pass | {PASS_CELL} | 2026-12-26 | synthetic pass |", with: verified_row()).replace("| G6 | pass |", with: "| G6 | owner-decision |").replace("| G7 | pass |", with: "| G7 | owner-decision |"))?
  let verified_ran = run_qualify(["--lint", "--evidence", verified_file.display()])?
  expect("lint-verified", verified_ran.code == 0, f"expected exit 0, got {verified_ran.code}; err={verified_ran.err.trim()}")?
  expect("lint-verified", "ok: evidence valid (104 pass, 1 verified of 105 items" in verified_ran.out, f"missing summary in: {verified_ran.out.trim()}")?
  print "ok: lint-mode"
  Ok()
}

proc status_mode_case(corpus: Corpus) -> Result[Unit, Error] {
  let file = temp / "evidence-status.md"
  file.write(all_pass(corpus))?
  let ran = run_qualify(["--status", "--evidence", file.display()])?
  expect("status-mode", ran.code == 0, f"expected exit 0, got {ran.code}; err={ran.err.trim()}")?
  for needle in ["counts by status: pass=105 verified=0", "group FX: 23 total, 23 pass", "group SY: 6 total, 6 pass", "gate table:", "G1 corpus-complete: pass", "G8 performance-deferred: deferred"] {
    expect("status-mode", needle in ran.out, f"missing '{needle}' in: {ran.out.trim()}")?
  }
  print "ok: status-mode"
  Ok()
}

var real_args: List[Str] = []
var tests_only = false
var index = 1
while index < args.len() {
  let word = args[index]
  if word == "--tests-only" {
    tests_only = true
    index += 1
    continue
  }
  if word == "--evidence" or word == "--corpus" {
    if index + 1 >= args.len() {
      eprint "test_qualify: --evidence and --corpus require PATH"
      exit 2
    }
    real_args += [word, args[index + 1]]
    index += 2
    continue
  }
  if word == "--status" or word == "--lint" or word == "--verify" {
    real_args += [word]
    index += 1
    continue
  }
  eprint f"test_qualify: unrecognized argument {word}"
  exit 2
}

let corpus = json.decode((source / "docs/xfx-xd-retirement-corpus.json").read_text()?)?.require(Corpus)?
synthetic_tests(corpus)?
verify_cases(corpus)?
lint_mode_case(corpus)?
status_mode_case(corpus)?
print "ok: qualify synthetic tests pass"
if tests_only {
  print "ok: skipped real evidence qualification (--tests-only)"
  exit 0
}
let ran = run_qualify(real_args)?
if ran.out != "" { io.write_stdout(ran.out)? }
if ran.err != "" { io.write_stderr(ran.err)? }
exit ran.code
