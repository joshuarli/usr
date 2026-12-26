##! Tests for tools/xfx-adoption/qualify.xsh: synthetic all-pass and failure fixtures, then real evidence.

error TestError = Failed(message: Str)

type Ran = {code: Int, out: Str, err: Str}
type Consumer = {id: Str, capability: Str, incumbent: Str, replacement: Str, required: Bool, check: Str, acceptance: Str}
type Gate = {id: Str, name: Str, required: Bool, acceptance: Str}
type Corpus = {schema: Int, gates: List[Gate], consumers: List[Consumer]}

const CITE = "`tools/xfx-adoption/README.md:1`"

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

proc run_qualify(extra: List[Str]) -> Result[Ran, Error] {
  let triple = host_triple()?
  var argv: List[Str] = ["sh", f"{source}/bootstrap/xsh-run", triple, f"{source}/bootstrap/xsh-runtime.lock",
                         f"{source}/tools/xfx-adoption/qualify.xsh", source.display()]
  argv += extra
  let ran = run.capture --text @argv
  let code = ran.status.exit_code()?
  Ok(Ran(code: code, out: ran.stdout, err: ran.stderr))
}

proc all_pass(corpus: Corpus) -> Str {
  var lines: List[Str] = [
    "# Synthetic qualification evidence",
    "",
    "| ID | Status | Evidence | Date | Notes |",
    "| --- | --- | --- | --- | --- |",
  ]
  for consumer in corpus.consumers {
    lines += [f"| {consumer.id} | pass | {CITE} | 2026-12-26 | synthetic pass |"]
  }
  for gate in corpus.gates {
    let status = if gate.id == "G8" { "deferred" } else { "pass" }
    let evidence = if gate.id == "G2" {
      f"live-check recorded 2026-12-26 at {CITE}"
    } else if gate.id == "G8" {
      f"performance deferred at {CITE}"
    } else if gate.id == "G6" or gate.id == "G7" {
      f"principal approval recorded at {CITE}"
    } else {
      CITE
    }
    lines += [f"| {gate.id} | {status} | {evidence} | 2026-12-26 | synthetic {gate.name} |"]
  }
  lines.join(separator: "\n") + "\n"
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
  let no_evidence = base.replace(f"| FX-01 | pass | {CITE} |", with: "| FX-01 | pass | - |")
  run_case("pass-without-evidence", no_evidence, 1, ["FX-01: pass requires evidence"])?
  let no_reference = base.replace(f"| FX-01 | pass | {CITE} |", with: "| FX-01 | pass | done |")
  run_case("pass-without-reference", no_reference, 1, ["FX-01: pass evidence requires a backticked path:line reference"], ["ok: 105 required items pass"])?
  let missing_gate = [line for line in base.split("\n") if !line.starts_with("| G9 |")].join(separator: "\n") + "\n"
  run_case("missing-gate", missing_gate, 1, ["missing gate row for G9"])?
  let owner = base.replace("| G6 | pass |", with: "| G6 | owner-decision |").replace("| G7 | pass |", with: "| G7 | owner-decision |")
  run_case("principal-decision", owner, 3, ["pending principal decision", "G6 principal-production-default", "G7 principal-retirement"])?
  let no_approval = base.replace(f"| G6 | pass | principal approval recorded at {CITE} |", with: f"| G6 | pass | {CITE} |")
  run_case("approval-reference", no_approval, 1, ["G6: pass requires a recorded approval reference"])?
  let g2 = base.replace(f"| G2 | pass | live-check recorded 2026-12-26 at {CITE} |", with: f"| G2 | pass | {CITE} |")
  run_case("g2-live-record", g2, 1, ["G2: pass requires a dated live-check record"])?
  let g8_pass = base.replace("| G8 | deferred |", with: "| G8 | pass |")
  run_case("g8-not-deferred", g8_pass, 1, ["G8 performance-deferred must be deferred"])?
  let missing_ref = base.replace(f"| FX-01 | pass | {CITE} |", with: "| FX-01 | pass | `tools/xfx-adoption/does-not-exist.xsh:1` |")
  run_case("missing-reference", missing_ref, 1, ["missing cited path"])?
  let out_of_bounds = base.replace(f"| FX-01 | pass | {CITE} |", with: "| FX-01 | pass | `harnesses.json:999999` |")
  run_case("out-of-bounds-reference", out_of_bounds, 1, ["outside 1.."])?
  let duplicate = base + f"| FX-01 | pass | {CITE} | 2026-12-26 | synthetic duplicate |\n"
  run_case("duplicate-row", duplicate, 1, ["duplicate evidence row for FX-01"])?
  let duplicate_gate = base + f"| G1 | pending | - | 2026-12-26 | synthetic duplicate |\n"
  run_case("duplicate-gate", duplicate_gate, 1, ["duplicate evidence row for G1"])?
  let unknown_gate = base + "| G10 | pending | - | 2026-12-26 | synthetic unknown gate |\n"
  run_case("unknown-gate-id", unknown_gate, 1, ["unknown gate id G10"])?
  let unknown_row = base + f"| ZZ-01 | pass | {CITE} | 2026-12-26 | synthetic unknown row |\n"
  run_case("unknown-row", unknown_row, 1, ["ZZ-01: unknown evidence row id"])?
  let pending_marker_date = base.replace("| FX-01 | pass |", with: "| FX-01 | pending |").replace(f"| FX-01 | pending | {CITE} | 2026-12-26 |", with: f"| FX-01 | pending | {CITE} | - |")
  run_case("pending-placeholder-date", pending_marker_date, 1, ["PENDING FX-01"], ["FX-01: invalid date"])?
  let pending_bad_date = base.replace("| FX-01 | pass |", with: "| FX-01 | pending |").replace(f"| FX-01 | pending | {CITE} | 2026-12-26 |", with: f"| FX-01 | pending | {CITE} | 2026-13-99 |")
  run_case("pending-invalid-date", pending_bad_date, 1, ["FX-01: invalid date 2026-13-99"])?
  stderr_prefix_case(corpus)?
  Ok()
}

proc status_mode_case(corpus: Corpus) -> Result[Unit, Error] {
  let file = temp / "evidence-status.md"
  file.write(all_pass(corpus))?
  let ran = run_qualify(["--status", "--evidence", file.display()])?
  expect("status-mode", ran.code == 0, f"expected exit 0, got {ran.code}; err={ran.err.trim()}")?
  for needle in ["counts by status:", "group FX: 23 total, 23 pass", "group SY: 6 total, 6 pass", "gate table:", "G1 corpus-complete: pass", "G8 performance-deferred: deferred"] {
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
  if word == "--status" {
    real_args += [word]
    index += 1
    continue
  }
  eprint f"test_qualify: unrecognized argument {word}"
  exit 2
}

let corpus = json.decode((source / "docs/xfx-xd-retirement-corpus.json").read_text()?)?.require(Corpus)?
synthetic_tests(corpus)?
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
